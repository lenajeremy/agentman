package relay

import (
	"crypto/rand"
	"encoding/base64"
	"errors"
	"math/big"
	"sync"
	"time"
)

const (
	PairingCodeTTL        = 60 * time.Second
	pairingCodeDigits int = 10
	pairingTokenBytes int = 16
)

// IsPairingToken reports whether a submitted secret is a scanned token rather
// than a typed code. They are told apart by shape, not by a flag from the
// client, so a caller cannot claim the token path to dodge rate limiting.
func IsPairingToken(secret string) bool {
	if len(secret) != base64.RawURLEncoding.EncodedLen(pairingTokenBytes) {
		return false
	}
	_, err := base64.RawURLEncoding.DecodeString(secret)
	return err == nil
}

// ErrNoPeer is returned when a frame has nowhere to go.
var ErrNoPeer = errors.New("relay: peer not connected")

// ErrPairingCapacity protects the relay from an anonymous caller filling the
// in-memory pairing table faster than the one-minute expiry can drain it.
var ErrPairingCapacity = errors.New("relay: too many pending pairings")

const (
	maxLastSeenAccounts = 100_000
	lastSeenTTL         = 30 * 24 * time.Hour
)

// Conn is one live websocket participant. The hub only needs to be able to
// push bytes at it, which keeps the transport swappable and the tests free of
// real sockets.
type Conn interface {
	// Send queues one immutable frame for ordered delivery. It must be safe for
	// concurrent use and return without waiting for network I/O — a wedged
	// phone must never stall the daemon. The caller does not mutate frame after
	// passing it to Send.
	Send(frame []byte) error
	// Close terminates the connection.
	Close() error
}

// Hub is the relay's entire state: who is connected right now.
//
// Everything here is in memory and deliberately disposable. Restarting the
// relay drops connections, which every client already handles by reconnecting.
type Hub struct {
	mu sync.RWMutex
	// daemons holds at most one daemon per account — the newest connection
	// wins, so restarting the daemon cleanly replaces a stale socket.
	daemons map[AccountID]Conn
	// apps holds every connected device for an account, since a user may have
	// a phone and a tablet open at once.
	apps map[AccountID]map[string]Conn
	// pairings are the only time-limited state, expired lazily on access.
	pairings map[string]pairing
	// lastSeen lets an app be told how long the Mac has been gone, rather than
	// just "offline".
	lastSeen map[AccountID]time.Time
	// maxPairings is configurable in tests. Each pairing occupies two map
	// entries (typed code and scan token), but counts as one against this cap.
	maxPairings int
	// removed holds, for each account, the device tokens its daemon has
	// removed: the relay refuses them and drops any still connected. Only
	// the daemon says which, and it says the whole list each time it
	// connects, so losing this to a restart loses nothing.
	removed map[AccountID]removedTokens
}

// removedTokens is one account's removed device tokens.
type removedTokens struct {
	tokens  map[string]struct{}
	updated time.Time
}

// maxRemovedTokens bounds one account's list; a daemon sends its newest.
const maxRemovedTokens = 1024

// maxRemovedAccounts bounds how many accounts' lists are held; the longest
// unchanged of a daemon that is away goes first, and its daemon sends it
// again when it next connects. A variable for tests.
var maxRemovedAccounts = 100_000

type pairing struct {
	account AccountID
	expires time.Time
	// peer is the other key for this same pairing. A pairing is reachable by
	// two secrets — a long one for scanning and a short one for typing — and
	// redeeming either has to retire both, or the unused one would linger as a
	// second way in.
	peer string
}

// NewHub creates an empty hub.
func NewHub() *Hub {
	return &Hub{
		daemons:     map[AccountID]Conn{},
		apps:        map[AccountID]map[string]Conn{},
		pairings:    map[string]pairing{},
		lastSeen:    map[AccountID]time.Time{},
		maxPairings: 10_000,
		removed:     map[AccountID]removedTokens{},
	}
}

// AddDaemon registers a daemon connection, returning any previous one so the
// caller can close it.
func (h *Hub) AddDaemon(account AccountID, conn Conn) (replaced Conn) {
	h.mu.Lock()
	defer h.mu.Unlock()
	replaced = h.daemons[account]
	h.daemons[account] = conn
	return replaced
}

// RemoveDaemon deregisters a daemon, ignoring a connection that has already
// been replaced by a newer one.
func (h *Hub) RemoveDaemon(account AccountID, conn Conn) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if current, ok := h.daemons[account]; ok && current == conn {
		delete(h.daemons, account)
		h.recordLastSeenLocked(account, time.Now())
		return true
	}
	return false
}

// AddApp registers a device connection under a caller-supplied id.
func (h *Hub) AddApp(account AccountID, deviceID string, conn Conn) {
	h.AddAppGreeting(account, deviceID, conn, func(bool, time.Time) {})
}

// AddAppGreeting registers a device connection and, under the same lock, hands
// greet the daemon's current state for the hello it sends.
//
// Taking the state and queueing the hello as one step is what keeps them in
// order with daemon_online and daemon_offline. Registering, then reading the
// state, then sending, let a daemon connect in between: the new app was told
// "online" and then, by its own stale hello, "offline", which it believed.
// Here a status change either happens first, and the hello already says so,
// or after, and its notification is queued behind the hello. greet must only
// queue: it runs while the hub is locked.
func (h *Hub) AddAppGreeting(account AccountID, deviceID string, conn Conn, greet func(online bool, lastSeen time.Time)) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.apps[account] == nil {
		h.apps[account] = map[string]Conn{}
	}
	h.apps[account][deviceID] = conn
	_, online := h.daemons[account]
	lastSeen := time.Time{}
	if !online {
		lastSeen = h.lastSeen[account]
	}
	greet(online, lastSeen)
}

// AddAppUnlessRemoved is AddAppGreeting for a device token the account's
// daemon may have removed: checked under the same lock as the registering,
// so a removal can't land between the two. It reports whether the device was
// added.
func (h *Hub) AddAppUnlessRemoved(account AccountID, deviceID, token string, conn Conn, greet func(online bool, lastSeen time.Time)) bool {
	h.mu.Lock()
	defer h.mu.Unlock()
	if h.removedLocked(account, token) {
		return false
	}
	if h.apps[account] == nil {
		h.apps[account] = map[string]Conn{}
	}
	h.apps[account][deviceID] = conn
	_, online := h.daemons[account]
	lastSeen := time.Time{}
	if !online {
		lastSeen = h.lastSeen[account]
	}
	greet(online, lastSeen)
	return true
}

// Removed reports whether an account's daemon has removed a device token.
func (h *Hub) Removed(account AccountID, token string) bool {
	h.mu.RLock()
	defer h.mu.RUnlock()
	return h.removedLocked(account, token)
}

func (h *Hub) removedLocked(account AccountID, token string) bool {
	if token == "" {
		return false
	}
	_, removed := h.removed[account].tokens[token]
	return removed
}

// SetRemoved replaces an account's removed device tokens with the daemon's
// list, and takes off the hub, for the caller to close, every connection of
// a token in it.
func (h *Hub) SetRemoved(account AccountID, tokens []string) (dropped []Conn) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if len(tokens) > maxRemovedTokens {
		tokens = tokens[len(tokens)-maxRemovedTokens:]
	}
	if len(tokens) == 0 {
		delete(h.removed, account)
		return nil
	}
	set := removedTokens{tokens: make(map[string]struct{}, len(tokens)), updated: time.Now()}
	for _, token := range tokens {
		if token != "" {
			set.tokens[token] = struct{}{}
		}
	}
	if _, known := h.removed[account]; !known && len(h.removed) >= maxRemovedAccounts {
		// Forget the oldest list of an account whose daemon is away: it
		// sends the whole list first thing when it is back, and until then
		// there is nothing to reach. A live daemon's list is never
		// forgotten, or its removed devices would hear its broadcasts.
		oldest, at := AccountID(""), time.Time{}
		for other, list := range h.removed {
			if _, live := h.daemons[other]; live {
				continue
			}
			if oldest == "" || list.updated.Before(at) {
				oldest, at = other, list.updated
			}
		}
		if oldest != "" {
			delete(h.removed, oldest)
		}
	}
	h.removed[account] = set
	for deviceID, conn := range h.apps[account] {
		if _, removed := set.tokens[TokenOfConnection(deviceID)]; removed {
			delete(h.apps[account], deviceID)
			dropped = append(dropped, conn)
		}
	}
	if len(h.apps[account]) == 0 {
		delete(h.apps, account)
	}
	return dropped
}

// RemoveApp deregisters a device.
func (h *Hub) RemoveApp(account AccountID, deviceID string) {
	h.mu.Lock()
	defer h.mu.Unlock()
	if devices, ok := h.apps[account]; ok {
		delete(devices, deviceID)
		if len(devices) == 0 {
			delete(h.apps, account)
		}
	}
}

// DaemonOnline reports whether an account's daemon is connected, and when it
// was last seen if not.
func (h *Hub) DaemonOnline(account AccountID) (bool, time.Time) {
	h.mu.RLock()
	defer h.mu.RUnlock()
	if _, ok := h.daemons[account]; ok {
		return true, time.Time{}
	}
	return false, h.lastSeen[account]
}

// ToDaemon forwards a frame from a device to its daemon.
//
// Returns ErrNoPeer immediately when the Mac is offline rather than buffering.
func (h *Hub) ToDaemon(account AccountID, frame []byte) error {
	h.mu.RLock()
	conn, ok := h.daemons[account]
	h.mu.RUnlock()
	if !ok {
		return ErrNoPeer
	}
	if err := conn.Send(frame); err != nil {
		// Closing unblocks the daemon's reader loop, whose existing deferred
		// cleanup removes it and broadcasts the offline transition.
		_ = conn.Close()
		return err
	}
	return nil
}

// ToApps fans a frame out to every device on an account, returning how many
// accepted it into their ordered outbound queue. Conn.Send is nonblocking, so
// fanout never waits for network I/O and does not need a goroutine per device.
// A full or failed consumer is removed and closed immediately; its handler's
// existing deferred cleanup remains safe and idempotent.
func (h *Hub) ToApps(account AccountID, frame []byte) int {
	delivered, _ := h.ToAppsCounted(account, frame)
	return delivered
}

// ToAppsCounted is ToApps returning both accepted deliveries and drops caused
// by full/closed consumer queues.
func (h *Hub) ToAppsCounted(account AccountID, frame []byte) (delivered, dropped int) {
	type destination struct {
		deviceID string
		conn     Conn
	}
	h.mu.RLock()
	devices := make([]destination, 0, len(h.apps[account]))
	for deviceID, conn := range h.apps[account] {
		devices = append(devices, destination{deviceID: deviceID, conn: conn})
	}
	h.mu.RUnlock()

	for _, device := range devices {
		if err := device.conn.Send(frame); err == nil {
			delivered++
			continue
		}
		dropped++
		h.removeAppIfCurrent(account, device.deviceID, device.conn)
		_ = device.conn.Close()
	}
	return delivered, dropped
}

func (h *Hub) removeAppIfCurrent(account AccountID, deviceID string, conn Conn) {
	h.mu.Lock()
	defer h.mu.Unlock()
	devices := h.apps[account]
	if devices[deviceID] != conn {
		return
	}
	delete(devices, deviceID)
	if len(devices) == 0 {
		delete(h.apps, account)
	}
}

// PairingSecrets are the two ways to redeem one pairing.
type PairingSecrets struct {
	// Code is ten digits, meant to be read off a screen and typed.
	Code string
	// Token is long and random, meant to be scanned from a QR code. Because
	// nobody types it, it can carry enough entropy that guessing is not a
	// threat worth rate limiting — which is the whole reason it exists.
	Token string
}

// NewPairing issues a short-lived pairing reachable by either secret.
func (h *Hub) NewPairing(account AccountID) (PairingSecrets, error) {
	for range 16 {
		code, err := randomDigits(pairingCodeDigits)
		if err != nil {
			return PairingSecrets{}, err
		}
		token, err := randomToken(pairingTokenBytes)
		if err != nil {
			return PairingSecrets{}, err
		}

		h.mu.Lock()
		h.sweepPairingsLocked()
		if len(h.pairings)/2 >= h.maxPairings {
			h.mu.Unlock()
			return PairingSecrets{}, ErrPairingCapacity
		}
		if _, codeExists := h.pairings[code]; codeExists {
			h.mu.Unlock()
			continue
		}
		if _, tokenExists := h.pairings[token]; tokenExists {
			h.mu.Unlock()
			continue
		}

		expires := time.Now().Add(PairingCodeTTL)
		h.pairings[code] = pairing{account: account, expires: expires, peer: token}
		h.pairings[token] = pairing{account: account, expires: expires, peer: code}
		h.mu.Unlock()
		return PairingSecrets{Code: code, Token: token}, nil
	}
	return PairingSecrets{}, errors.New("relay: could not mint a unique pairing code")
}

// NewPairingCode issues a pairing and returns only its typed code.
func (h *Hub) NewPairingCode(account AccountID) (string, error) {
	secrets, err := h.NewPairing(account)
	return secrets.Code, err
}

// RedeemPairingCode exchanges a code for the account it authorizes.
//
// A code is single use and expires on its own. Brute force is bounded by rate
// limiting the caller (see limiter.go).
func (h *Hub) RedeemPairingCode(code string) (AccountID, bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.sweepPairingsLocked()

	entry, ok := h.pairings[code]
	if !ok {
		return "", false
	}
	delete(h.pairings, code)
	// Retire the sibling too: a pairing consumed by scanning must not still be
	// redeemable by typing, and vice versa.
	if entry.peer != "" {
		delete(h.pairings, entry.peer)
	}
	return entry.account, true
}

// RedeemPairingCodeIfOnline is RedeemPairingCode for a code whose daemon is
// connected now. One whose daemon is away is found but left as it is: the
// daemon must hear which device token the code went to (CtlPaired), or a
// phone that typed it could never seal with it, and pairing again would be
// the only way on.
func (h *Hub) RedeemPairingCodeIfOnline(code string) (account AccountID, found, online bool) {
	h.mu.Lock()
	defer h.mu.Unlock()
	h.sweepPairingsLocked()

	entry, ok := h.pairings[code]
	if !ok {
		return "", false, false
	}
	if _, live := h.daemons[entry.account]; !live {
		return entry.account, true, false
	}
	delete(h.pairings, code)
	if entry.peer != "" {
		delete(h.pairings, entry.peer)
	}
	return entry.account, true, true
}

// randomToken returns a URL-safe secret with n bytes of entropy.
func randomToken(n int) (string, error) {
	buf := make([]byte, n)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	return base64.RawURLEncoding.EncodeToString(buf), nil
}

func (h *Hub) sweepPairingsLocked() {
	now := time.Now()
	for code, entry := range h.pairings {
		if now.After(entry.expires) {
			delete(h.pairings, code)
		}
	}
}

func (h *Hub) recordLastSeenLocked(account AccountID, now time.Time) {
	if len(h.lastSeen) >= maxLastSeenAccounts {
		cutoff := now.Add(-lastSeenTTL)
		var oldestAccount AccountID
		var oldest time.Time
		for candidate, seen := range h.lastSeen {
			if seen.Before(cutoff) {
				delete(h.lastSeen, candidate)
				continue
			}
			if oldest.IsZero() || seen.Before(oldest) {
				oldestAccount, oldest = candidate, seen
			}
		}
		if len(h.lastSeen) >= maxLastSeenAccounts && oldestAccount != "" {
			delete(h.lastSeen, oldestAccount)
		}
	}
	h.lastSeen[account] = now
}

// ConnectionStats reports live aggregate connection and deduplicated device
// counts without exposing any account or device identifiers.
func (h *Hub) ConnectionStats() (daemons, appConns, uniqueAccounts, uniqueAppDevices int) {
	h.mu.RLock()
	defer h.mu.RUnlock()

	accounts := make(map[AccountID]struct{}, len(h.daemons)+len(h.apps))
	for account := range h.daemons {
		accounts[account] = struct{}{}
	}
	devices := map[string]struct{}{}
	for account, conns := range h.apps {
		if len(conns) == 0 {
			continue
		}
		accounts[account] = struct{}{}
		appConns += len(conns)
		for connName := range conns {
			devices[appDeviceKeyFromConnection(account, connName)] = struct{}{}
		}
	}
	return len(h.daemons), appConns, len(accounts), len(devices)
}

// TouchActive invokes fn for every currently connected daemon and app device
// so rolling 24h/7d active sets include long-lived open sockets.
func (h *Hub) TouchActive(fn func(account AccountID, deviceKey string)) {
	type entry struct {
		account AccountID
		device  string
	}
	h.mu.RLock()
	active := make([]entry, 0, len(h.daemons)+len(h.apps))
	for account := range h.daemons {
		active = append(active, entry{account: account, device: "d:" + string(account)})
	}
	for account, conns := range h.apps {
		for connName := range conns {
			active = append(active, entry{account: account, device: "a:" + appDeviceKeyFromConnection(account, connName)})
		}
	}
	h.mu.RUnlock()

	for _, e := range active {
		fn(e.account, e.device)
	}
}

// Stats reports connection counts. Deliberately the only introspection the
// relay offers: it can describe who is connected, never what they said.
func (h *Hub) Stats() (daemons, apps, pendingPairings int) {
	h.mu.RLock()
	defer h.mu.RUnlock()
	for _, devices := range h.apps {
		apps += len(devices)
	}
	// One pairing occupies two entries — the typed code and the scanned token
	// — so count only the codes, or /health reports double.
	for key := range h.pairings {
		if !IsPairingToken(key) {
			pendingPairings++
		}
	}
	return len(h.daemons), apps, pendingPairings
}

func randomDigits(n int) (string, error) {
	digits := make([]byte, n)
	for i := range digits {
		v, err := rand.Int(rand.Reader, big.NewInt(10))
		if err != nil {
			return "", err
		}
		digits[i] = byte('0' + v.Int64())
	}
	return string(digits), nil
}
