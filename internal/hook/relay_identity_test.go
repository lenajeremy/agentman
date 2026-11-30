package hook

import (
	"encoding/json"
	"os"
	"path/filepath"
	"testing"
)

// A config from before the relay identity had a file of its own: the
// identity keeps its value, so every pairing carries on, and the hooks get a
// token of their own.
func TestEnsureRelayIdentitySeparatesTheTwo(t *testing.T) {
	home := t.TempDir()
	before, err := LoadConfig(home)
	if err != nil {
		t.Fatal(err)
	}
	if got, _ := RelayToken(home); got != before.Token {
		t.Fatalf("before the file, the identity is the hooks' token: %q", got)
	}
	cfg, relay, err := EnsureRelayIdentity(home)
	if err != nil {
		t.Fatal(err)
	}
	if relay != before.Token {
		t.Fatal("the relay identity changed, which would end every pairing")
	}
	if cfg.Token == relay || cfg.Token == "" {
		t.Fatal("the hooks kept the relay identity as their token")
	}
	if again, _ := LoadConfig(home); again.Token != cfg.Token {
		t.Fatal("the hooks' new token wasn't saved")
	}
	info, err := os.Stat(filepath.Join(home, ".agentman", "relay.json"))
	if err != nil || info.Mode().Perm() != 0o600 {
		t.Fatalf("relay.json: %v %v", info, err)
	}

	// Again: nothing changes.
	cfg2, relay2, err := EnsureRelayIdentity(home)
	if err != nil || relay2 != relay || cfg2.Token != cfg.Token {
		t.Fatalf("a second start changed something: %v", err)
	}
}

// A copy of am from before relay.json rewrites config.json as it knew it.
// The identity, apart in its own file, is untouched.
func TestAnOlderAmRewritingTheConfigKeepsTheIdentity(t *testing.T) {
	home := t.TempDir()
	if _, err := LoadConfig(home); err != nil {
		t.Fatal(err)
	}
	_, relay, err := EnsureRelayIdentity(home)
	if err != nil {
		t.Fatal(err)
	}
	old, _ := json.Marshal(map[string]any{"token": "an-older-am-wrote-this"})
	if err := os.WriteFile(filepath.Join(home, ".agentman", "config.json"), old, 0o600); err != nil {
		t.Fatal(err)
	}
	if got, _ := RelayToken(home); got != relay {
		t.Fatalf("the identity followed config.json to %q", got)
	}
	if _, after, _ := EnsureRelayIdentity(home); after != relay {
		t.Fatal("the next start moved the identity")
	}
}

// Stopped after relay.json was written but before the hooks' token was
// changed: the next start finishes.
func TestEnsureRelayIdentityFinishesAnInterruptedStart(t *testing.T) {
	home := t.TempDir()
	cfg, err := LoadConfig(home)
	if err != nil {
		t.Fatal(err)
	}
	if err := writeRelayIdentity(filepath.Join(home, ".agentman", "relay.json"), cfg.Token); err != nil {
		t.Fatal(err)
	}
	after, relay, err := EnsureRelayIdentity(home)
	if err != nil || relay != cfg.Token || after.Token == relay {
		t.Fatalf("relay %q hooks %q, %v", relay, after.Token, err)
	}
}

func TestNewRelayIdentity(t *testing.T) {
	home := t.TempDir()
	cfg, relay, err := EnsureRelayIdentity(home)
	if err != nil {
		t.Fatal(err)
	}
	fresh, err := NewRelayIdentity(home)
	if err != nil || fresh == relay || fresh == cfg.Token {
		t.Fatalf("new identity %q, %v", fresh, err)
	}
	if got, _ := RelayToken(home); got != fresh {
		t.Fatal("the new identity wasn't kept")
	}
	if after, _ := LoadConfig(home); after.Token != cfg.Token {
		t.Fatal("a new relay identity changed the hooks' token")
	}
	// An unreadable file is an error, not a quiet new identity.
	_ = os.WriteFile(filepath.Join(home, ".agentman", "relay.json"), []byte("{"), 0o600)
	if _, err := RelayToken(home); err == nil {
		t.Fatal("an unreadable relay.json was taken as nothing")
	}
}
