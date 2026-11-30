package daemon

import (
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/relay"
)

// A device is removed by its tokens. The relay names each connection
// account-p<pairing>-t<token>-<moment>: the pairing tells one phone from
// another for the Devices page, and the token is the credential that phone
// was given when it paired. Removing a device removes every token it has
// connected with, here and at the relay, which refuses them from then on.
// The pairing itself can't be what is removed: it comes from an id the
// phone chooses when it pairs, so another phone could take it, and the same
// phone paired again would stay locked out.
//
// A token connecting for the first time is a device that has just paired,
// and the user hears of it: on this Mac and on their other phones, so a
// device paired by someone else doesn't go unnoticed. When a daemon first
// keeps tokens at all, the devices it already knew are taken as they are,
// without an alarm each.

// tokenBook is the tokens each device has connected with and the removed
// ones, kept in device-tokens.json beside devices.json.
type tokenBook struct {
	path string
	// owner is each token's device.
	owner map[string]string
	// removed is each removed token, and when, in milliseconds.
	removed map[string]int64
	// known are the devices kept before tokens were: their first token is
	// taken without an alert, once.
	known map[string]bool
	// keys is each token's public key, once its device has opened a sealed
	// session: from then on it must seal everything.
	keys map[string]string
	// unsealed are the tokens of devices paired before sealing, which may
	// talk unsealed until they first open a session.
	unsealed map[string]bool
	// onPaired hears of a device that has just paired.
	onPaired func(protocol.Device)
	// pairedDelay lets the device name itself before the alert says who.
	pairedDelay time.Duration
}

type tokenBookOnDisk struct {
	Owner    map[string]string `json:"owner"`
	Removed  map[string]int64  `json:"removed,omitempty"`
	Keys     map[string]string `json:"keys,omitempty"`
	Unsealed map[string]bool   `json:"unsealed,omitempty"`
	// Sealing marks a file kept by a daemon that seals. In one from before,
	// every token is a device paired before sealing.
	Sealing bool `json:"sealing,omitempty"`
}

// maxRemovedKept bounds the removed list; the relay keeps as many. Past it
// a removal is refused rather than an older one forgotten, which would let
// that device back: Reset all pairings cuts every device off instead.
const maxRemovedKept = 1024

// removedKept is how long a removal is kept: as long as the removed token
// could still be good. Every token was issued before it was removed.
const removedKept = relay.DeviceTokenTTL + 24*time.Hour

// tokenOf is the token in a connection's name, or "" for one an older relay
// named.
func tokenOf(conn string) string {
	parts := strings.Split(conn, "-")
	if len(parts) >= 4 && len(parts[2]) == 17 && parts[2][0] == 't' {
		return parts[2]
	}
	return ""
}

// loadTokens reads the tokens kept beside the devices. Without the file,
// every device already kept counts as known.
func (d *Devices) loadTokens() {
	d.mu.Lock()
	defer d.mu.Unlock()
	book := &d.tokens
	book.owner, book.removed, book.known = map[string]string{}, map[string]int64{}, map[string]bool{}
	book.keys, book.unsealed = map[string]string{}, map[string]bool{}
	book.pairedDelay = 2 * time.Second
	if d.path != "" {
		book.path = filepath.Join(filepath.Dir(d.path), "device-tokens.json")
	}
	if book.path != "" {
		if data, err := os.ReadFile(book.path); err == nil {
			var kept tokenBookOnDisk
			if json.Unmarshal(data, &kept) == nil {
				for token, owner := range kept.Owner {
					book.owner[token] = owner
				}
				for token, at := range kept.Removed {
					book.removed[token] = at
				}
				for token, key := range kept.Keys {
					book.keys[token] = key
				}
				for token := range kept.Unsealed {
					book.unsealed[token] = true
				}
				if !kept.Sealing {
					for token := range kept.Owner {
						if book.keys[token] == "" {
							book.unsealed[token] = true
						}
					}
				}
				return
			}
		}
	}
	for id := range d.list {
		book.known[id] = true
	}
}

// noteTokenLocked records the token a connection carries for device id,
// and reports it when it is new: a device that has just paired. d.mu is
// held.
func (d *Devices) noteTokenLocked(conn, id string) string {
	token := tokenOf(conn)
	book := &d.tokens
	if token == "" || book.owner == nil {
		return ""
	}
	if _, seen := book.owner[token]; seen {
		return ""
	}
	book.owner[token] = id
	if book.known[id] {
		// Paired before tokens were kept, and so before sealing: this is the
		// token it had, which may talk unsealed until it seals.
		delete(book.known, id)
		book.unsealed[token] = true
		d.saveTokensLocked()
		return ""
	}
	d.saveTokensLocked()
	return token
}

// announcePaired tells of a device that has just paired, once it has had a
// moment to say its name.
func (d *Devices) announcePaired(id string) {
	d.mu.Lock()
	onPaired, delay := d.tokens.onPaired, d.tokens.pairedDelay
	d.mu.Unlock()
	if onPaired == nil {
		return
	}
	time.AfterFunc(delay, func() {
		d.mu.Lock()
		device, ok := d.list[id]
		var copied protocol.Device
		if ok {
			copied = *device
		}
		d.mu.Unlock()
		if ok {
			onPaired(copied)
		}
	})
}

// OnPaired is told of each device that has just paired.
func (d *Devices) OnPaired(f func(protocol.Device)) {
	d.mu.Lock()
	d.tokens.onPaired = f
	d.mu.Unlock()
}

// Refused reports whether a connection carries a removed token.
func (d *Devices) Refused(conn string) bool {
	token := tokenOf(conn)
	if token == "" {
		return false
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	_, removed := d.tokens.removed[token]
	return removed
}

// ErrUnknownDevice is a device not on the list.
var ErrUnknownDevice = errors.New("that device isn't on this Mac's list")

// ErrNoTokens is a device with no token known to remove: kept before
// tokens were, and not connected since.
var ErrNoTokens = errors.New("that device hasn't connected since this Mac began keeping track of what to remove; use Reset all pairings to cut it off")

// ErrTooManyRemoved is a removal past maxRemovedKept.
var ErrTooManyRemoved = errors.New("this Mac has removed too many devices to keep track of another; use Reset all pairings to cut every device off instead")

// Remove takes a device off the list and removes every token it has
// connected with. It returns the tokens removed, for its push
// registrations, and the whole removed list, for the relay. Nothing
// changes unless the removal is saved: one only in memory would be undone
// by a restart, letting the device back.
func (d *Devices) Remove(id string) (tokens, all []string, err error) {
	d.mu.Lock()
	if _, listed := d.list[id]; !listed {
		d.mu.Unlock()
		return nil, nil, ErrUnknownDevice
	}
	book := &d.tokens
	now := d.now().UnixMilli()
	removed, keys, unsealed := maps.Clone(book.removed), maps.Clone(book.keys), maps.Clone(book.unsealed)
	for token, owner := range book.owner {
		if owner == id {
			tokens = append(tokens, token)
			removed[token] = now
			delete(keys, token)
			delete(unsealed, token)
		}
	}
	if len(tokens) == 0 {
		d.mu.Unlock()
		return nil, nil, ErrNoTokens
	}
	for token, at := range removed {
		if now-at > removedKept.Milliseconds() {
			delete(removed, token)
		}
	}
	if len(removed) > maxRemovedKept {
		d.mu.Unlock()
		return nil, nil, ErrTooManyRemoved
	}
	if err := d.writeTokensLocked(tokenBookOnDisk{Owner: book.owner, Removed: removed, Keys: keys, Unsealed: unsealed}); err != nil {
		d.mu.Unlock()
		return nil, nil, fmt.Errorf("couldn't save the removal: %w", err)
	}
	book.removed, book.keys, book.unsealed = removed, keys, unsealed
	delete(d.list, id)
	delete(book.known, id)
	for conn, device := range d.open {
		if device == id {
			delete(d.open, conn)
		}
	}
	all = d.removedLocked()
	list := d.listLocked()
	onChange := d.onChange
	d.mu.Unlock()

	d.save(list)
	if onChange != nil {
		onChange(d.List())
	}
	sort.Strings(tokens)
	return tokens, all, nil
}

// AllTokens is every token known, removed or not.
func (d *Devices) AllTokens() []string {
	d.mu.Lock()
	defer d.mu.Unlock()
	out := make([]string, 0, len(d.tokens.owner)+len(d.tokens.removed))
	seen := map[string]bool{}
	for token := range d.tokens.owner {
		seen[token] = true
		out = append(out, token)
	}
	for token := range d.tokens.removed {
		if !seen[token] {
			out = append(out, token)
		}
	}
	sort.Strings(out)
	return out
}

// RemovedTokens is every removed token, for the relay.
func (d *Devices) RemovedTokens() []string {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.removedLocked()
}

func (d *Devices) removedLocked() []string {
	out := make([]string, 0, len(d.tokens.removed))
	for token := range d.tokens.removed {
		out = append(out, token)
	}
	sort.Strings(out)
	return out
}

// ForgetAll forgets every token and device, for when the Mac has taken a new
// relay identity and every pairing has ended with the old one.
func (d *Devices) ForgetAll() {
	d.mu.Lock()
	d.list = map[string]*protocol.Device{}
	d.open = map[string]string{}
	d.tokens.owner, d.tokens.removed, d.tokens.known = map[string]string{}, map[string]int64{}, map[string]bool{}
	d.tokens.keys, d.tokens.unsealed = map[string]string{}, map[string]bool{}
	d.saveTokensLocked()
	onChange := d.onChange
	d.mu.Unlock()
	d.save(nil)
	if onChange != nil {
		onChange(d.List())
	}
}

// saveTokensLocked writes the tokens, readable by the user only. d.mu is
// held.
func (d *Devices) saveTokensLocked() {
	book := &d.tokens
	_ = d.writeTokensLocked(tokenBookOnDisk{Owner: book.owner, Removed: book.removed, Keys: book.keys, Unsealed: book.unsealed})
}

// writeTokensLocked writes the tokens as given. d.mu is held.
func (d *Devices) writeTokensLocked(kept tokenBookOnDisk) error {
	book := &d.tokens
	if book.path == "" {
		return nil
	}
	kept.Sealing = true
	data, err := json.MarshalIndent(kept, "", "  ")
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(book.path), 0o700); err != nil {
		return err
	}
	temp := book.path + ".tmp"
	if err := os.WriteFile(temp, data, 0o600); err != nil {
		return err
	}
	return os.Rename(temp, book.path)
}

// TokenKey is the public key a token's device sealed with, if it has.
func (d *Devices) TokenKey(token string) string {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.tokens.keys[token]
}

// BindKey keeps the public key a token's device has opened a sealed
// session with: from now on it must seal everything.
func (d *Devices) BindKey(token, key string) {
	d.mu.Lock()
	if d.tokens.keys == nil {
		d.mu.Unlock()
		return
	}
	d.tokens.keys[token] = key
	delete(d.tokens.unsealed, token)
	d.saveTokensLocked()
	onChange := d.onChange
	d.mu.Unlock()
	if onChange != nil {
		onChange(d.List())
	}
}

// MayTalkUnsealed reports whether a token's device was paired before
// sealing and hasn't sealed since.
func (d *Devices) MayTalkUnsealed(token string) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.tokens.unsealed[token] && d.tokens.keys[token] == ""
}
