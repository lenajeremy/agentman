package lsp

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// Runs Kraken's own language server behind the real host for the Mac app's
// KrakenEditorTests, which open a real editor on it. AGENTMAN_LSP_HOLD is a
// file this writes the address and token to, and stays up for while it is
// there:
//
//	AGENTMAN_LSP_HOLD=/tmp/lsp go test ./internal/lsp -run TestHoldForTheMacEditor -count=1
func TestHoldForTheMacEditor(t *testing.T) {
	hold := os.Getenv("AGENTMAN_LSP_HOLD")
	if hold == "" {
		t.Skip("only for the Mac app's tests")
	}
	var server *Server
	for _, s := range catalog {
		if s.ID == "kraken" {
			server = s
		}
	}
	tools := &Tools{}
	tools.use(append(strings.Split(os.Getenv("PATH"), ":"), filepath.Join(os.Getenv("HOME"), ".cargo/bin")))
	host := NewHost(Options{Servers: []*Server{server}, Find: func(s *Server) string { return s.find(tools) }})
	defer host.Close()
	url, token, err := host.Endpoint()
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(hold, []byte(url+"\n"+token), 0o600); err != nil {
		t.Fatal(err)
	}
	for end := time.Now().Add(8 * time.Minute); time.Now().Before(end); time.Sleep(200 * time.Millisecond) {
		if _, err := os.Stat(hold); err != nil {
			return
		}
	}
}
