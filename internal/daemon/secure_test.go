package daemon

import (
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
