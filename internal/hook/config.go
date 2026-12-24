package hook

import (
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"github.com/lenajeremy/agentman/internal/push"
	"github.com/lenajeremy/agentman/internal/speech"
	"github.com/lenajeremy/agentman/internal/update"
)

// DefaultPort is where the daemon listens for hook deliveries. It binds
// loopback only — these events never leave the machine.
const DefaultPort = 8787

// DefaultAddr is the loopback listen address.
var DefaultAddr = fmt.Sprintf("127.0.0.1:%d", DefaultPort)

// Config is the daemon's local state, kept in ~/.agentman/config.json.
type Config struct {
	// Token authenticates hook deliveries. Binding to loopback keeps other
	// machines out, but any local process can still reach the port, and a
	// forged "turn complete" would ring the user's phone with a lie. The
	// token is cheap and closes that gap.
	Token string `json:"token"`
	// HookAddr is the loopback listener selected by `am serve -addr`. Hooks are
	// separate processes, so persisting it is what makes a custom port usable.
	HookAddr string `json:"hookAddr,omitempty"`
	// Speech reads finished turns out loud. Off unless asked for: audio that
	// starts on its own is a bad surprise, particularly in an office.
	Speech speech.Config `json:"speech,omitempty"`
	// Push reaches the phone once iOS has suspended the app and the websocket
	// is gone. The daemon posts straight to Expo, so the relay stays out of it.
	Push push.Config `json:"push,omitempty"`
	// Updates is whether the daemon asks GitHub for newer releases, so the
	// phone can say when this Mac is behind. On unless switched off.
	Updates update.Config `json:"updates,omitempty"`
	// NoAgentTools records that the user took Agentman's tools out of their
	// agents (am mcp uninstall), so am serve doesn't put them back.
	NoAgentTools bool `json:"noAgentTools,omitempty"`
	// LSP shapes the language servers am runs for the editor in Agentman
	// for Mac.
	LSP LSPConfig `json:"lsp,omitzero"`
	// Relay is the relay chosen in Agentman for Mac (Settings › Your phone),
	// used when neither -relay nor AGENTMAN_RELAY says otherwise. Empty is
	// Agentman's own.
	Relay string `json:"relay,omitempty"`
}

// LSPConfig shapes the editor's language servers (internal/lsp).
type LSPConfig struct {
	// NoDownloads keeps am from downloading servers; only the Mac's own
	// run.
	NoDownloads bool `json:"noDownloads,omitempty"`
	// IdleMinutes is how long a server nobody uses keeps running; 10 when 0.
	IdleMinutes int `json:"idleMinutes,omitempty"`
	// MaxServers is how many run at once before idle ones make room; 6
	// when 0.
	MaxServers int `json:"maxServers,omitempty"`
	// Servers give a server a program of the user's own, or turn it off,
	// by its id: gopls, typescript, pyright, rust-analyzer, sourcekit-lsp,
	// clangd, kraken.
	Servers map[string]LSPServer `json:"servers,omitempty"`
}

// LSPServer is the user's say over one language server.
type LSPServer struct {
	Path     string `json:"path,omitempty"`
	Disabled bool   `json:"disabled,omitempty"`
}

// ListenAddr returns the configured safe loopback listener or the default.
func (c Config) ListenAddr() string {
	if ValidateAddr(c.HookAddr) == nil {
		return c.HookAddr
	}
	return DefaultAddr
}

// ConfigDir returns ~/.agentman, creating it if needed.
func ConfigDir(home string) (string, error) {
	if home == "" {
		var err error
		home, err = os.UserHomeDir()
		if err != nil {
			return "", err
		}
	}
	dir := filepath.Join(home, ".agentman")
	// 0700: the directory holds the hook token.
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return "", err
	}
	if err := os.Chmod(dir, 0o700); err != nil {
		return "", err
	}
	return dir, nil
}

// LoadConfig reads the local config, creating one with a fresh token on first
// use so neither install nor serve has to be run in a particular order.
func LoadConfig(home string) (Config, error) {
	dir, err := ConfigDir(home)
	if err != nil {
		return Config{}, err
	}
	path := filepath.Join(dir, "config.json")

	raw, err := os.ReadFile(path)
	switch {
	case err == nil:
		var cfg Config
		if err := json.Unmarshal(raw, &cfg); err != nil {
			return Config{}, fmt.Errorf(
				"hook: invalid config %q: malformed JSON: %w; restore this file, or remove it and pair devices again to create a new identity",
				path, err,
			)
		}
		if strings.TrimSpace(cfg.Token) == "" {
			return Config{}, fmt.Errorf(
				"hook: invalid config %q: authentication token is missing; restore this file, or remove it and pair devices again to create a new identity",
				path,
			)
		}
		// Repair permissive modes left by older releases or manual copies only
		// after the contents have been validated. Invalid files must remain
		// untouched so their previous identity can still be recovered.
		if err := os.Chmod(path, 0o600); err != nil {
			return Config{}, err
		}
		return cfg, nil
	case !os.IsNotExist(err):
		return Config{}, err
	}

	token, err := newToken()
	if err != nil {
		return Config{}, err
	}
	cfg := Config{Token: token}
	body, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return Config{}, err
	}
	if err := writeFileAtomic(path, body, 0o600); err != nil {
		return Config{}, err
	}
	return cfg, nil
}

// SaveConfig atomically persists daemon configuration with private modes.
func SaveConfig(home string, cfg Config) error {
	if cfg.Token == "" {
		return fmt.Errorf("hook: refusing to save an empty authentication token")
	}
	if cfg.HookAddr != "" {
		if err := ValidateAddr(cfg.HookAddr); err != nil {
			return err
		}
	}
	dir, err := ConfigDir(home)
	if err != nil {
		return err
	}
	body, err := json.MarshalIndent(cfg, "", "  ")
	if err != nil {
		return err
	}
	return writeFileAtomic(filepath.Join(dir, "config.json"), body, 0o600)
}

// The relay identity: the token this Mac is known by on the relay, which
// the relay derives the account from. Every paired device belongs to that
// account, and the token can ask for pairing codes. It was once the hooks'
// token itself, so the hooks' token could pair a phone. It lives in
// relay.json, apart from config.json, so a copy of am from before it, which
// rewrites config.json without it, can never take it away and with it
// every pairing.

// relayIdentityFile holds the relay identity, readable by the user only.
const relayIdentityFile = "relay.json"

type relayIdentity struct {
	Token string `json:"token"`
}

// RelayToken is this Mac's relay identity: relay.json's, or, before there
// was one, the hooks' token, which was that identity then.
func RelayToken(home string) (string, error) {
	dir, err := ConfigDir(home)
	if err != nil {
		return "", err
	}
	data, err := os.ReadFile(filepath.Join(dir, relayIdentityFile))
	if err == nil {
		var identity relayIdentity
		if json.Unmarshal(data, &identity) == nil && strings.TrimSpace(identity.Token) != "" {
			return identity.Token, nil
		}
		return "", fmt.Errorf("hook: %s is unreadable; restore it, or Reset all pairings for a new identity", filepath.Join(dir, relayIdentityFile))
	}
	if !os.IsNotExist(err) {
		return "", err
	}
	cfg, err := LoadConfig(home)
	if err != nil {
		return "", err
	}
	return cfg.Token, nil
}

// EnsureRelayIdentity separates the relay identity from the hooks' token in
// a config from before they were two. The identity keeps its value, so the
// account and every device paired with it carry on; the hooks get a token
// of their own. Only am serve calls it, as it starts: it reads the hooks'
// token once, and every hook reads the file afresh each time it runs. Each
// step can be repeated: stopped between the two, the next start finishes.
func EnsureRelayIdentity(home string) (Config, string, error) {
	relay, err := RelayToken(home)
	if err != nil {
		return Config{}, "", err
	}
	dir, err := ConfigDir(home)
	if err != nil {
		return Config{}, "", err
	}
	path := filepath.Join(dir, relayIdentityFile)
	if _, err := os.Stat(path); os.IsNotExist(err) {
		if err := writeRelayIdentity(path, relay); err != nil {
			return Config{}, "", err
		}
	}
	cfg, err := LoadConfig(home)
	if err != nil {
		return Config{}, "", err
	}
	if cfg.Token == relay {
		hooks, err := newToken()
		if err != nil {
			return Config{}, "", err
		}
		cfg.Token = hooks
		if err := SaveConfig(home, cfg); err != nil {
			return Config{}, "", err
		}
	}
	return cfg, relay, nil
}

// NewRelayIdentity gives this Mac a new identity on the relay, and so a new
// account: every device paired with the old one has nothing to reach. The
// hooks' token is left as it is.
func NewRelayIdentity(home string) (string, error) {
	dir, err := ConfigDir(home)
	if err != nil {
		return "", err
	}
	token, err := newToken()
	if err != nil {
		return "", err
	}
	if err := writeRelayIdentity(filepath.Join(dir, relayIdentityFile), token); err != nil {
		return "", err
	}
	return token, nil
}

func writeRelayIdentity(path, token string) error {
	body, err := json.MarshalIndent(relayIdentity{Token: token}, "", "  ")
	if err != nil {
		return err
	}
	return writeFileAtomic(path, body, 0o600)
}

func newToken() (string, error) {
	buf := make([]byte, 24)
	if _, err := rand.Read(buf); err != nil {
		return "", err
	}
	return hex.EncodeToString(buf), nil
}

// writeFileAtomic writes via a temporary file in the same directory and
// renames it into place.
//
// This matters most for ~/.claude/settings.json: a crash or a full disk
// midway through a naive write would leave the user's real Claude Code config
// truncated. A rename is atomic, so the file is either the old one or the new
// one and never a broken half.
func writeFileAtomic(path string, data []byte, perm os.FileMode) error {
	dir := filepath.Dir(path)
	tmp, err := os.CreateTemp(dir, filepath.Base(path)+".tmp-*")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	defer os.Remove(tmpName) // no-op once the rename succeeds

	if _, err := tmp.Write(data); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Chmod(perm); err != nil {
		tmp.Close()
		return err
	}
	// Flush to disk before the rename so a power loss cannot leave an empty
	// file where a valid config used to be.
	if err := tmp.Sync(); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmpName, path)
}
