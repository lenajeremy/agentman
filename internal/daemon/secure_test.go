package daemon

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/lenajeremy/agentman/internal/e2e"
	"github.com/lenajeremy/agentman/internal/protocol"
)

// A connection named without a token, as an old relay named them, gets
// nothing: a relay could name one that way to be sent everything unsealed.
func TestAConnectionWithoutATokenGetsNothing(t *testing.T) {
	dir := t.TempDir()
	secure, err := NewSecure(dir, NewDevices(filepath.Join(dir, "devices.json")))
	if err != nil {
		t.Fatal(err)
	}
	const oldStyle = "0123456789abcdef0123456789abcdef-p0123456789abcdef-1700000000000000000"
	if err := secure.Unsealed(oldStyle); err == nil {
		t.Fatal("an unsealed request without a token was taken")
	}
	if _, unsealed := secure.Audience(); unsealed {
		t.Fatal("it was made an audience for unsealed events")
	}
	key, _ := e2e.NewKey()
	open := &protocol.E2EOpen{Pub: e2e.Encode(key.PublicKey().Bytes()), Nonce: e2e.Encode(e2e.Random(16))}
	if _, err := secure.Open(oldStyle, open); err == nil {
		t.Fatal("a session without a token was opened")
	}
}

// A code's first session goes to the token the relay says redeemed it, and
// only that one.
func TestATypedCodeGoesToTheTokenThatRedeemedIt(t *testing.T) {
	dir := t.TempDir()
	devices := NewDevices(filepath.Join(dir, "devices.json"))
	secure, err := NewSecure(dir, devices)
	if err != nil {
		t.Fatal(err)
	}
	secure.NewPairing("0123456789", "qr-token", secure.now().Add(60e9))
	conn := func(token string) string {
		return "0123456789abcdef0123456789abcdef-p0123456789abcdef-" + token + "-1700000000000000000"
	}
	opener := func() *protocol.E2EOpen {
		key, _ := e2e.NewKey()
		return &protocol.E2EOpen{Pub: e2e.Encode(key.PublicKey().Bytes()), Nonce: e2e.Encode(e2e.Random(16))}
	}
	if _, err := secure.Open(conn("t0000000000000001"), opener()); err == nil {
		t.Fatal("a token no code went to opened a session")
	}
	secure.Redeemed("0123456789", "t0000000000000002")
	if _, err := secure.Open(conn("t0000000000000003"), opener()); err == nil {
		t.Fatal("another token took the redeemed code")
	}
	if _, err := secure.Open(conn("t0000000000000002"), opener()); err != nil {
		t.Fatalf("the token that redeemed the code was refused: %v", err)
	}
}

// A phone paired before sealing hears events unsealed only while it still
// may: once it seals, or is removed, it hears nothing unsealed, even if the
// relay never says it left.
func TestUnsealedEventsStopWhenThePhoneMayNoLongerHaveThem(t *testing.T) {
	for _, how := range []string{"seals", "is removed"} {
		t.Run(how, func(t *testing.T) {
			dir := t.TempDir()
			known := `[{"id":"acc-p01","name":"Old iPhone","firstSeen":1,"lastSeen":2}]`
			if err := os.WriteFile(filepath.Join(dir, "devices.json"), []byte(known), 0o600); err != nil {
				t.Fatal(err)
			}
			devices := NewDevices(filepath.Join(dir, "devices.json"))
			secure, err := NewSecure(dir, devices)
			if err != nil {
				t.Fatal(err)
			}
			conn := "acc-p01-t00000000000000a1-1"
			devices.Seen(conn)
			if err := secure.Unsealed(conn); err != nil {
				t.Fatalf("the old phone was refused: %v", err)
			}
			if _, unsealed := secure.Audience(); !unsealed {
				t.Fatal("the old phone isn't heard unsealed")
			}
			if how == "seals" {
				key, _ := e2e.NewKey()
				if _, err := secure.Open(conn, &protocol.E2EOpen{Pub: e2e.Encode(key.PublicKey().Bytes()), Nonce: e2e.Encode(e2e.Random(16))}); err != nil {
					t.Fatal(err)
				}
			} else if _, _, err := devices.Remove("acc-p01"); err != nil {
				t.Fatal(err)
			}
			if _, unsealed := secure.Audience(); unsealed {
				t.Fatalf("after it %s, events still go out unsealed", how)
			}
		})
	}
}
