package daemon

import (
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"errors"
	"fmt"
	"github.com/lenajeremy/agentman/internal/protocol"
)

const (
	tokA = "t000000000000000a"
	tokB = "t000000000000000b"
	tokC = "t000000000000000c"
)

func conn(pairing, token string, n int) string {
	return "acc-" + pairing + "-" + token + "-" + string(rune('0'+n))
}

type pairedLog struct {
	mu  sync.Mutex
	ids []string
}

func (p *pairedLog) add(device protocol.Device) {
	p.mu.Lock()
	p.ids = append(p.ids, device.ID)
	p.mu.Unlock()
}

func (p *pairedLog) count() int {
	p.mu.Lock()
	defer p.mu.Unlock()
	return len(p.ids)
}

func newTokenDevices(t *testing.T, path string) (*Devices, *pairedLog) {
	t.Helper()
	d := NewDevices(path)
	d.tokens.pairedDelay = 0
	log := &pairedLog{}
	d.OnPaired(log.add)
	return d, log
}

func waitPaired(t *testing.T, log *pairedLog, want int) {
	t.Helper()
	deadline := time.Now().Add(2 * time.Second)
	for log.count() < want {
		if time.Now().After(deadline) {
			t.Fatalf("heard of %d pairings, want %d", log.count(), want)
		}
		time.Sleep(5 * time.Millisecond)
	}
	time.Sleep(20 * time.Millisecond)
	if got := log.count(); got != want {
		t.Fatalf("heard of %d pairings, want %d", got, want)
	}
}

// A token seen for the first time is a pairing, heard of once; the same
// token again is not.
func TestANewTokenIsAPairing(t *testing.T) {
	d, log := newTokenDevices(t, filepath.Join(t.TempDir(), "devices.json"))
	d.Seen(conn("p01", tokA, 1))
	d.Seen(conn("p01", tokA, 2))
	waitPaired(t, log, 1)
	// The same phone paired again has a new token: heard of again.
	d.Seen(conn("p01", tokB, 3))
	waitPaired(t, log, 2)
}

// The devices a daemon kept before it kept tokens are taken as they come
// back, without an alarm each; a device new since is still heard of.
func TestDevicesKeptBeforeTokensAreAdoptedQuietly(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "devices.json")
	old, _ := json.Marshal([]protocol.Device{{ID: "acc-p01", FirstSeen: 1}})
	if err := os.WriteFile(path, old, 0o600); err != nil {
		t.Fatal(err)
	}
	d, log := newTokenDevices(t, path)
	d.Seen(conn("p01", tokA, 1))
	d.Seen(conn("p02", tokB, 1))
	waitPaired(t, log, 1)
	if log.ids[0] != "acc-p02" {
		t.Fatalf("alerted for %v, want only the new device", log.ids)
	}
	// Adopted once: a second token on the old device is a pairing.
	d.Seen(conn("p01", tokC, 2))
	waitPaired(t, log, 2)
}

// Removing a device removes every token it used, refuses them, and is kept
// across a restart; the device paired again comes back.
func TestRemovingADevice(t *testing.T) {
	path := filepath.Join(t.TempDir(), "devices.json")
	d, _ := newTokenDevices(t, path)
	d.Seen(conn("p01", tokA, 1))
	d.Seen(conn("p01", tokB, 2))
	d.Seen(conn("p02", tokC, 1))
	removed, all, err := d.Remove("acc-p01")
	if err != nil || len(removed) != 2 || len(all) != 2 {
		t.Fatalf("removed %v, all %v, %v", removed, all, err)
	}
	if !d.Refused(conn("p01", tokA, 9)) || !d.Refused(conn("p01", tokB, 9)) || d.Refused(conn("p02", tokC, 9)) {
		t.Fatal("refused the wrong tokens")
	}
	for _, device := range d.List() {
		if device.ID == "acc-p01" {
			t.Fatal("the removed device is still listed")
		}
	}
	if _, _, err := d.Remove("acc-p01"); err != ErrUnknownDevice {
		t.Fatalf("removing it again: %v", err)
	}

	again, log := newTokenDevices(t, path)
	if !again.Refused(conn("p01", tokA, 1)) || len(again.RemovedTokens()) != 2 {
		t.Fatal("a restart forgot the removal")
	}
	// The other device's token was kept: coming back isn't a pairing.
	again.Seen(conn("p02", tokC, 2))
	time.Sleep(30 * time.Millisecond)
	if log.count() != 0 {
		t.Fatal("a restart took a known token for a new pairing")
	}
}

// A device with no token kept can't be removed one by one: Reset all
// pairings is the way.
func TestADeviceWithNoTokenCantBeRemoved(t *testing.T) {
	path := filepath.Join(t.TempDir(), "devices.json")
	old, _ := json.Marshal([]protocol.Device{{ID: "acc-p09", FirstSeen: 1}})
	_ = os.WriteFile(path, old, 0o600)
	d, _ := newTokenDevices(t, path)
	if _, _, err := d.Remove("acc-p09"); err != ErrNoTokens {
		t.Fatalf("got %v, want ErrNoTokens", err)
	}
}

func TestForgetAll(t *testing.T) {
	path := filepath.Join(t.TempDir(), "devices.json")
	d, _ := newTokenDevices(t, path)
	d.Seen(conn("p01", tokA, 1))
	_, _, _ = d.Remove("acc-p01")
	d.Seen(conn("p02", tokB, 1))
	d.ForgetAll()
	if len(d.List()) != 0 || len(d.RemovedTokens()) != 0 {
		t.Fatal("forgot nothing")
	}
	again, _ := newTokenDevices(t, path)
	if len(again.List()) != 0 || len(again.RemovedTokens()) != 0 {
		t.Fatal("a restart brought them back")
	}
}

func TestTokenOf(t *testing.T) {
	for name, want := range map[string]string{
		conn("p0123456789abcdef", "t0123456789abcdef", 1): "t0123456789abcdef",
		"acc-p0123456789abcdef-1700000000":                "",
		"local:1":                                         "",
	} {
		if got := tokenOf(name); got != want {
			t.Errorf("%q: %q, want %q", name, got, want)
		}
	}
}

// A removal that can't be saved changes nothing: one kept only in memory
// would be undone by a restart, letting the device back.
func TestARemovalThatCantBeSavedChangesNothing(t *testing.T) {
	dir := t.TempDir()
	d, _ := newTokenDevices(t, filepath.Join(dir, "devices.json"))
	d.Seen(conn("p01", tokA, 1))
	if err := os.Chmod(dir, 0o500); err != nil {
		t.Fatal(err)
	}
	defer os.Chmod(dir, 0o700)
	if _, _, err := d.Remove("acc-p01"); err == nil {
		t.Fatal("a removal that wasn't saved said it was done")
	}
	if d.Refused(conn("p01", tokA, 2)) || len(d.List()) != 1 {
		t.Fatal("an unsaved removal took effect anyway")
	}
}

// Past the cap, a removal is refused rather than an older one forgotten:
// forgetting it would let that device back. One whose token has expired
// is let go.
func TestRemovalsPastTheCapAreRefused(t *testing.T) {
	d, _ := newTokenDevices(t, filepath.Join(t.TempDir(), "devices.json"))
	now := d.now().UnixMilli()
	d.mu.Lock()
	for i := range maxRemovedKept {
		d.tokens.removed[fmt.Sprintf("tf%015x", i)] = now
	}
	d.tokens.removed["texpired000000000"] = now - (removedKept + time.Hour).Milliseconds()
	d.mu.Unlock()
	d.Seen(conn("p01", tokA, 1))
	if _, _, err := d.Remove("acc-p01"); !errors.Is(err, ErrTooManyRemoved) {
		t.Fatalf("past the cap: %v", err)
	}
	if !d.Refused(conn("p99", "tf000000000000000", 1)) {
		t.Fatal("an earlier removal was forgotten")
	}
}
