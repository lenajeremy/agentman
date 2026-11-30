package daemon

import (
	"crypto/ecdh"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/e2e"
	"github.com/lenajeremy/agentman/internal/protocol"
)

// Secure is this Mac's side of sealing (package e2e): its key, the sessions
// its phones have opened, and the group key it seals events with.
//
// Who may open a session, for a device token with no key yet:
//   - a phone that scanned this Mac's QR code, with proof of the secret in
//     it, which the relay never sees;
//   - a phone paired before sealing, once, trusting the relay as it always
//     had;
//   - a phone that has just paired with a typed code: the token the relay
//     says it gave for that code (protocol.CtlPaired), once. It trusts the
//     relay this once, which sees the code it typed; a token minted with
//     the relay's secret alone redeemed no code, and gets nothing.
//
// A token with a key must open with that key, and seal everything. A token
// of a device paired before sealing may talk unsealed until it seals; any
// other must seal. A connection without a token in its name, as an old
// relay named them, gets nothing: a relay can name a connection any way it
// likes, and one that could pass as old would be sent everything unsealed.
type Secure struct {
	mu      sync.Mutex
	path    string
	mac     *ecdh.PrivateKey
	devices *Devices
	// epoch names the group key, which is new for each run of the daemon
	// and whenever a device is removed.
	epoch string
	group []byte
	seq   uint64
	// sessions by id, and each connection's.
	sessions map[string]*secureSession
	conns    map[string]*secureConn
	pending  []*pendingPairing
	now      func() time.Time
}

type secureSession struct {
	id, conn, token string
	key             []byte
	last            uint64
}

type secureConn struct {
	sessions []string
	// unsealed is a connection that has talked unsealed: while one is
	// connected, events go to it unsealed too.
	unsealed bool
}

// pendingPairing is a code this Mac has made: the digits and the QR token
// the relay gave for it, the QR code's secret, the device token the relay
// says redeemed it, and whether a phone has opened a session with it.
type pendingPairing struct {
	code, qr   string
	secret     []byte
	expires    time.Time
	redeemedBy string
	used       bool
}

const (
	// pairingGrace is how long after its code expires a phone that paired
	// with it may still open its first session.
	pairingGrace = 2 * time.Minute
	// maxPendingPairings bounds the codes remembered.
	maxPendingPairings = 8
	// maxSessionsPerConn bounds the sessions one connection may hold.
	maxSessionsPerConn = 2
)

var (
	// ErrNoSession is a sealed request in a session this Mac doesn't have:
	// the daemon restarted, or the session belongs to another connection.
	ErrNoSession = errors.New("e2e: no such session; open one again")
	// ErrReplayed is a sealed request numbered no higher than one taken.
	ErrReplayed = errors.New("e2e: request replayed")
	// ErrMustSeal is an unsealed request from a device that seals.
	ErrMustSeal = errors.New("this device seals what it sends; an unsealed request from it was refused")
	// ErrUpdatePhone is an unsealed request from a device paired since
	// sealing, which an app that can't seal can't be.
	ErrUpdatePhone = errors.New("update Agentman on this phone to connect to this Mac")
	// ErrPairAgain is a session refused: no way to trust the key offered.
	ErrPairAgain = errors.New("this Mac can't confirm this phone; pair it again")
	// ErrKeyChanged is a session offered with another key than the one
	// this device sealed with before.
	ErrKeyChanged = errors.New("this phone's key isn't the one this Mac knows; pair it again")
	// ErrRelayTooOld is a connection a relay named without its token: an
	// old relay, or one passing as old.
	ErrRelayTooOld = errors.New("this Mac's relay is too old to reach it from a phone; update the relay")
)

type secureKeyFile struct {
	Key string `json:"key"`
}

// NewSecure loads this Mac's key from dir/e2e.json, or makes one.
func NewSecure(dir string, devices *Devices) (*Secure, error) {
	s := &Secure{
		path: filepath.Join(dir, "e2e.json"), devices: devices,
		sessions: map[string]*secureSession{}, conns: map[string]*secureConn{}, now: time.Now,
	}
	if data, err := os.ReadFile(s.path); err == nil {
		var kept secureKeyFile
		if err := json.Unmarshal(data, &kept); err != nil {
			return nil, err
		}
		key, err := e2e.ParsePrivate(kept.Key)
		if err != nil {
			return nil, err
		}
		s.mac = key
	} else if !os.IsNotExist(err) {
		return nil, err
	} else if err := s.newKeyLocked(); err != nil {
		return nil, err
	}
	s.rotateLocked()
	return s, nil
}

func (s *Secure) newKeyLocked() error {
	key, err := e2e.NewKey()
	if err != nil {
		return err
	}
	data, err := json.Marshal(secureKeyFile{Key: e2e.Encode(key.Bytes())})
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(s.path), 0o700); err != nil {
		return err
	}
	temp := s.path + ".tmp"
	if err := os.WriteFile(temp, data, 0o600); err != nil {
		return err
	}
	if err := os.Rename(temp, s.path); err != nil {
		return err
	}
	s.mac = key
	return nil
}

// PublicKey is this Mac's public key, for a QR code.
func (s *Secure) PublicKey() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return e2e.Encode(s.mac.PublicKey().Bytes())
}

// NewPairing remembers a code the relay gave, its digits and QR token, good
// until expires, and returns this Mac's public key and the secret for its
// QR code.
func (s *Secure) NewPairing(code, qr string, expires time.Time) (macKey, secret string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	now := s.now()
	kept := s.pending[:0]
	for _, p := range s.pending {
		if !p.used && now.Before(p.expires.Add(pairingGrace)) {
			kept = append(kept, p)
		}
	}
	s.pending = kept
	raw := e2e.Random(16)
	s.pending = append(s.pending, &pendingPairing{code: code, qr: qr, secret: raw, expires: expires})
	if len(s.pending) > maxPendingPairings {
		s.pending = s.pending[len(s.pending)-maxPendingPairings:]
	}
	return e2e.Encode(s.mac.PublicKey().Bytes()), e2e.Encode(raw)
}

// Redeemed hears from the relay that code, the digits or the QR token of a
// code this Mac made, went to device token tokenID.
func (s *Secure) Redeemed(code, tokenID string) {
	if code == "" || tokenID == "" {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, p := range s.pending {
		if p.redeemedBy == "" && (p.code == code || p.qr == code) {
			p.redeemedBy = tokenID
			return
		}
	}
}

// Open answers a phone's request for a session on connection conn.
func (s *Secure) Open(conn string, open *protocol.E2EOpen) (protocol.Event, error) {
	token := tokenOf(conn)
	if token == "" {
		return protocol.Event{}, ErrRelayTooOld
	}
	if open == nil {
		return protocol.Event{}, ErrPairAgain
	}
	phone, err := e2e.ParsePublic(open.Pub)
	if err != nil {
		return protocol.Event{}, ErrPairAgain
	}
	if nonce, err := e2e.Decode(open.Nonce); err != nil || len(nonce) < 16 || len(nonce) > 64 {
		return protocol.Event{}, ErrPairAgain
	}

	s.mu.Lock()
	defer s.mu.Unlock()
	macPub, phonePub := s.mac.PublicKey().Bytes(), phone.Bytes()
	switch known := s.devices.TokenKey(token); {
	case known == open.Pub:
	case known != "":
		return protocol.Event{}, ErrKeyChanged
	default:
		if !s.mayBindLocked(token, open.Proof, phonePub, macPub) {
			return protocol.Event{}, ErrPairAgain
		}
		s.devices.BindKey(token, open.Pub)
	}

	deviceKey, err := e2e.DeviceKey(s.mac, phone, macPub, phonePub)
	if err != nil {
		return protocol.Event{}, ErrPairAgain
	}
	id := e2e.Random(16)
	requestKey, err := e2e.RequestKey(deviceKey, id)
	if err != nil {
		return protocol.Event{}, err
	}
	session := &secureSession{id: e2e.Encode(id), conn: conn, token: token, key: requestKey}
	state := s.connLocked(conn)
	state.unsealed = false
	state.sessions = append(state.sessions, session.id)
	s.sessions[session.id] = session
	for len(state.sessions) > maxSessionsPerConn {
		delete(s.sessions, state.sessions[0])
		state.sessions = state.sessions[1:]
	}

	grant, err := json.Marshal(protocol.SessionGrant{
		Nonce: open.Nonce, Session: session.id, Epoch: s.epoch, Group: e2e.Encode(s.group), Seq: s.seq,
	})
	if err != nil {
		return protocol.Event{}, err
	}
	box, err := e2e.Seal(deviceKey, grant, e2e.SessionAAD(phonePub))
	if err != nil {
		return protocol.Event{}, err
	}
	return protocol.Event{Type: protocol.EvtE2ESession, E2E: &protocol.E2ESession{
		Mac: e2e.Encode(macPub), Box: box,
	}}, nil
}

// mayBindLocked decides whether a token with no key may take the one
// offered; see Secure. s.mu is held.
func (s *Secure) mayBindLocked(token, proof string, phonePub, macPub []byte) bool {
	now := s.now()
	live := func(p *pendingPairing) bool { return !p.used && now.Before(p.expires.Add(pairingGrace)) }
	if proof != "" {
		raw, err := e2e.Decode(proof)
		if err != nil {
			return false
		}
		for _, p := range s.pending {
			if live(p) && e2e.ProofMatches(p.secret, phonePub, macPub, raw) {
				p.used = true
				return true
			}
		}
		return false
	}
	if s.devices.MayTalkUnsealed(token) {
		return true
	}
	for _, p := range s.pending {
		if live(p) && p.redeemedBy == token {
			p.used = true
			return true
		}
	}
	return false
}

func (s *Secure) connLocked(conn string) *secureConn {
	state := s.conns[conn]
	if state == nil {
		state = &secureConn{}
		s.conns[conn] = state
	}
	return state
}

// Unseal opens a sealed request that arrived on connection conn.
func (s *Secure) Unseal(conn string, envelope protocol.Envelope) (protocol.Request, error) {
	if envelope.Sealed == nil {
		return protocol.Request{}, ErrNoSession
	}
	s.mu.Lock()
	session := s.sessions[envelope.Sealed.K]
	if session == nil || session.conn != conn {
		s.mu.Unlock()
		return protocol.Request{}, ErrNoSession
	}
	key := session.key
	s.mu.Unlock()

	plain, err := e2e.Open(key, envelope.Sealed.B, e2e.RequestAAD(envelope.ID))
	if err != nil {
		return protocol.Request{}, err
	}
	var body protocol.SealedBody
	if err := json.Unmarshal(plain, &body); err != nil {
		return protocol.Request{}, err
	}
	s.mu.Lock()
	if body.Seq <= session.last {
		s.mu.Unlock()
		return protocol.Request{}, ErrReplayed
	}
	session.last = body.Seq
	s.mu.Unlock()

	var req protocol.Request
	if err := json.Unmarshal(body.Payload, &req); err != nil {
		return protocol.Request{}, err
	}
	if req.Type == protocol.ReqE2EOpen {
		return protocol.Request{}, ErrNoSession
	}
	return req, nil
}

// Unsealed decides an unsealed request, other than e2e_open, on connection
// conn: nil to take it.
func (s *Secure) Unsealed(conn string) error {
	token := tokenOf(conn)
	if token == "" {
		return ErrRelayTooOld
	}
	if s.devices.TokenKey(token) != "" {
		return ErrMustSeal
	}
	if !s.devices.MayTalkUnsealed(token) {
		return ErrUpdatePhone
	}
	s.mu.Lock()
	s.connLocked(conn).unsealed = true
	s.mu.Unlock()
	return nil
}

// Audience says how events must go out: sealed, for the phones with a
// session; unsealed, for those connected that talk unsealed and still may.
// That is asked of the device each time, not remembered of the connection:
// one that has sealed since, or been removed, hears nothing unsealed, even
// if the relay never says it left.
func (s *Secure) Audience() (sealed, unsealed bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for conn, state := range s.conns {
		sealed = sealed || len(state.sessions) > 0
		if state.unsealed && !unsealed {
			token := tokenOf(conn)
			unsealed = token != "" && s.devices.MayTalkUnsealed(token) && !s.devices.Refused(conn)
		}
	}
	return sealed, unsealed
}

// SealEvent seals an event's payload with the group key, for the frame id
// that answers replyTo.
func (s *Secure) SealEvent(id, replyTo string, payload json.RawMessage) (*protocol.Sealed, error) {
	s.mu.Lock()
	s.seq++
	body, err := json.Marshal(protocol.SealedBody{Seq: s.seq, Payload: payload})
	group, epoch := s.group, s.epoch
	s.mu.Unlock()
	if err != nil {
		return nil, err
	}
	box, err := e2e.Seal(group, body, e2e.EventAAD(id, replyTo))
	if err != nil {
		return nil, err
	}
	return &protocol.Sealed{K: epoch, B: box}, nil
}

// Left forgets a connection that has gone.
func (s *Secure) Left(conn string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.dropLocked(conn)
}

func (s *Secure) dropLocked(conn string) {
	if state := s.conns[conn]; state != nil {
		for _, id := range state.sessions {
			delete(s.sessions, id)
		}
	}
	delete(s.conns, conn)
}

// Disconnected forgets every connection: the relay's has gone.
func (s *Secure) Disconnected() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.sessions = map[string]*secureSession{}
	s.conns = map[string]*secureConn{}
}

// Rotate replaces the group key and ends every session, for after a device
// is removed: what is sent from now on, it can't read. The phones that
// remain are to be told to open sessions again (EvtE2EReopen).
func (s *Secure) Rotate() {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.rotateLocked()
}

func (s *Secure) rotateLocked() {
	s.epoch = e2e.Encode(e2e.Random(8))
	s.group = e2e.Random(e2e.KeySize)
	s.seq = 0
	s.sessions = map[string]*secureSession{}
	for _, state := range s.conns {
		state.sessions = nil
	}
}

// NewIdentity gives this Mac a new key, for after every pairing is reset:
// a QR code made before shows a key no phone can open a session with.
func (s *Secure) NewIdentity() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if err := s.newKeyLocked(); err != nil {
		return err
	}
	s.pending = nil
	s.rotateLocked()
	return nil
}
