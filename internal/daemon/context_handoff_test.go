package daemon

import (
	"context"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

type handoffTestSource struct {
	kind     protocol.Kind
	sessions []protocol.Session
	messages map[string][]protocol.Message
	launched []struct{ cwd, prompt string }
	nextID   string
}

func (s *handoffTestSource) Kind() protocol.Kind { return s.kind }
func (s *handoffTestSource) Discover(context.Context) ([]protocol.Session, error) {
	return s.sessions, nil
}
func (s *handoffTestSource) Page(_ context.Context, id, _ string, _ int) (protocol.Page, error) {
	return protocol.NewPage(id, s.messages[id], "", false), nil
}
func (s *handoffTestSource) Follow(ctx context.Context, _ string, _ chan<- []protocol.Message) error {
	<-ctx.Done()
	return ctx.Err()
}
func (s *handoffTestSource) Launch(_ context.Context, cwd, prompt string) (string, error) {
	s.launched = append(s.launched, struct{ cwd, prompt string }{cwd: cwd, prompt: prompt})
	return s.nextID, nil
}

func TestSanitizeHandoffTextStripsControlAndBidi(t *testing.T) {
	raw := "Hello\x1b[31m world\u202Eevil\u2066\r\nNext\tline\x00"
	clean := sanitizeHandoffText(raw)
	if containsTerminalControl(clean) {
		t.Fatalf("sanitized text still contains control chars: %q", clean)
	}
	if !strings.Contains(clean, "Hello[31m worldevil\nNext\tline") {
		t.Fatalf("unexpected sanitized output: %q", clean)
	}
}

func TestRelatedSessionsSideForkAndSwitchAgent(t *testing.T) {
	dir := t.TempDir()
	claudeSrc := &handoffTestSource{
		kind: protocol.KindClaude,
		sessions: []protocol.Session{{
			ID:   "claude:parent-1",
			Kind: protocol.KindClaude,
			Name: "Auth refactor",
			Cwd:  dir,
		}},
		messages: map[string][]protocol.Message{
			"claude:parent-1": {
				{ID: "m1", Role: protocol.RoleUser, Text: "Refactor OAuth token refresh"},
				{ID: "m2", Role: protocol.RoleAssistant, Text: "I updated token.go to handle 401 retries."},
				{ID: "m3", Role: protocol.RoleAssistant, Tool: &protocol.Tool{Name: "Edit", Summary: "token.go", Status: protocol.ToolOK}},
				{ID: "m4", Role: protocol.RoleAssistant, IsSidechain: true, Text: "subagent noise"},
				{ID: "m5", Role: protocol.RoleUser, Text: "Also check PKCE flow\u202E"},
			},
		},
	}
	cursorSrc := &handoffTestSource{
		kind:   protocol.KindCursorCLI,
		nextID: "cursor-cli:acp:child-1",
	}

	reg := source.NewRegistry()
	reg.Add(claudeSrc)
	reg.Add(cursorSrc)
	sink := &recordingSink{}
	d := New(reg, sink)
	d.SetNamesFile(filepath.Join(t.TempDir(), "names.json"))
	d.SetLinksFile(filepath.Join(t.TempDir(), "links.json"))
	d.refresh(context.Background(), true)

	// 1. Cross-provider handoff: Claude -> Cursor CLI
	handoffReply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqSwitchAgent,
		SessionID: "claude:parent-1",
		Kind:      protocol.KindCursorCLI,
		Text:      "Finish adding unit tests for PKCE",
		ClientID:  "handoff-1",
	})
	if handoffReply.Type != protocol.EvtSessionStarted || handoffReply.SessionID != "cursor-cli:acp:child-1" {
		t.Fatalf("handoff reply = %+v", handoffReply)
	}
	if len(cursorSrc.launched) != 1 || cursorSrc.launched[0].cwd != dir {
		t.Fatalf("cursor launch = %+v", cursorSrc.launched)
	}
	prompt := cursorSrc.launched[0].prompt
	if containsTerminalControl(prompt) {
		t.Fatalf("handoff prompt contains control chars")
	}
	for _, want := range []string{"handed off from claude", "Refactor OAuth token refresh", "token.go", "Finish adding unit tests for PKCE"} {
		if !strings.Contains(prompt, want) {
			t.Fatalf("handoff prompt missing %q:\n%s", want, prompt)
		}
	}
	if strings.Contains(prompt, "subagent noise") {
		t.Fatalf("handoff prompt leaked sidechain message")
	}
	linked := d.links.apply(protocol.Session{ID: "cursor-cli:acp:child-1", Kind: protocol.KindCursorCLI})
	if linked.ParentSessionID != "claude:parent-1" || linked.Relation != protocol.RelationHandoff {
		t.Fatalf("handoff link = %+v", linked)
	}

	// Idempotent retry on same ClientID must not launch again.
	retry := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqSwitchAgent,
		SessionID: "claude:parent-1",
		Kind:      protocol.KindCursorCLI,
		Text:      "Finish adding unit tests for PKCE",
		ClientID:  "handoff-1",
	})
	if retry.SessionID != "cursor-cli:acp:child-1" || len(cursorSrc.launched) != 1 {
		t.Fatalf("handoff retry was not idempotent: %+v, calls=%d", retry, len(cursorSrc.launched))
	}

	// 2. Side chat (/btw) targeted at cursor-cli
	cursorSrc.nextID = "cursor-cli:acp:side-1"
	sideReply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqStartSideChat,
		SessionID: "claude:parent-1",
		Kind:      protocol.KindCursorCLI,
		Text:      "Does PKCE need S256?",
		ClientID:  "side-1",
	})
	if sideReply.Type != protocol.EvtSessionStarted || sideReply.SessionID != "cursor-cli:acp:side-1" {
		t.Fatalf("side reply = %+v", sideReply)
	}
	sidePrompt := cursorSrc.launched[1].prompt
	if !strings.Contains(sidePrompt, "isolated side chat (/btw)") || !strings.Contains(sidePrompt, "Does PKCE need S256?") {
		t.Fatalf("side prompt unexpected:\n%s", sidePrompt)
	}
	sideLink := d.links.apply(protocol.Session{ID: "cursor-cli:acp:side-1", Kind: protocol.KindCursorCLI})
	if sideLink.ParentSessionID != "claude:parent-1" || sideLink.Relation != protocol.RelationSide {
		t.Fatalf("side link = %+v", sideLink)
	}

	// 3. Fork session
	cursorSrc.nextID = "cursor-cli:acp:fork-1"
	forkReply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqForkSession,
		SessionID: "claude:parent-1",
		Kind:      protocol.KindCursorCLI,
		ClientID:  "fork-1",
	})
	if forkReply.Type != protocol.EvtSessionStarted || forkReply.SessionID != "cursor-cli:acp:fork-1" {
		t.Fatalf("fork reply = %+v", forkReply)
	}
	forkLink := d.links.apply(protocol.Session{ID: "cursor-cli:acp:fork-1", Kind: protocol.KindCursorCLI})
	if forkLink.ParentSessionID != "claude:parent-1" || forkLink.Relation != protocol.RelationFork {
		t.Fatalf("fork link = %+v", forkLink)
	}

	// 4. SwitchAgent rejects missing target Kind
	bad := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqSwitchAgent,
		SessionID: "claude:parent-1",
		ClientID:  "bad-1",
	})
	if bad.Type != protocol.EvtError {
		t.Fatalf("expected error without target Kind, got %+v", bad)
	}

	// 5. Historical (ended) parent session remembered via folder listing still supports side chat.
	d.folders.remember([]protocol.Session{{ID: "claude:ended-parent", Kind: protocol.KindClaude, Name: "Archived work", Cwd: dir}})
	cursorSrc.nextID = "cursor-cli:acp:side-ended"
	endedSide := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqStartSideChat,
		SessionID: "claude:ended-parent",
		Kind:      protocol.KindCursorCLI,
		Text:      "What did we decide?",
		ClientID:  "side-ended-1",
	})
	if endedSide.Type != protocol.EvtSessionStarted || endedSide.SessionID != "cursor-cli:acp:side-ended" {
		t.Fatalf("ended parent side chat = %+v", endedSide)
	}

	// 6. Missing parent folder on disk returns a clear error instead of launching.
	goneDir := filepath.Join(t.TempDir(), "removed")
	d.folders.remember([]protocol.Session{{ID: "claude:gone-dir", Kind: protocol.KindClaude, Name: "Deleted", Cwd: goneDir}})
	goneReply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqForkSession,
		SessionID: "claude:gone-dir",
		Kind:      protocol.KindCursorCLI,
		ClientID:  "fork-gone-1",
	})
	if goneReply.Type != protocol.EvtError || !strings.Contains(goneReply.Error, "no longer on disk") {
		t.Fatalf("expected missing folder error, got %+v", goneReply)
	}

	// 7. Concurrent sweep race patch: if d.sessions already contains child ID when links.set runs,
	// startRelatedSession patches ParentSessionID/Relation/Name and emits EvtSessionUpdate.
	cursorSrc.nextID = "cursor-cli:acp:raced-side"
	d.mu.Lock()
	d.sessions["cursor-cli:acp:raced-side"] = protocol.Session{ID: "cursor-cli:acp:raced-side", Kind: protocol.KindCursorCLI, Name: "raw"}
	d.mu.Unlock()
	racedReply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqStartSideChat,
		SessionID: "claude:parent-1",
		Kind:      protocol.KindCursorCLI,
		Text:      "Check race patch",
		ClientID:  "side-raced-1",
	})
	if racedReply.Type != protocol.EvtSessionStarted {
		t.Fatalf("raced side chat = %+v", racedReply)
	}
	d.mu.Lock()
	patched := d.sessions["cursor-cli:acp:raced-side"]
	d.mu.Unlock()
	if patched.ParentSessionID != "claude:parent-1" || patched.Relation != protocol.RelationSide || patched.Name != "Check race patch" {
		t.Fatalf("expected patched live session, got %+v", patched)
	}

	// Ensure dir still exists (sanity)
	if _, err := os.Stat(dir); err != nil {
		t.Fatal(err)
	}
}
