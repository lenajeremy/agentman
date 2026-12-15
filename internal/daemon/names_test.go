package daemon

import (
	"context"
	"path/filepath"
	"strings"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

func namedDaemon(t *testing.T, path string) (*Daemon, *recordingSink) {
	t.Helper()
	registry := source.NewRegistry()
	registry.Add(&bulkDiscoverySource{sessions: []protocol.Session{{ID: "opencode:s1", Kind: protocol.KindOpenCode, Name: "Awaiting next instruction"}}})
	sink := &recordingSink{}
	agent := New(registry, sink)
	agent.SetNamesFile(path)
	agent.refresh(context.Background(), true)
	return agent, sink
}

// A rename shows at once, keeps the agent's own name and ID, and lasts
// through the next sweep and a restart.
func TestARenameShowsEverywhereAndLasts(t *testing.T) {
	path := filepath.Join(t.TempDir(), "names.json")
	agent, _ := namedDaemon(t, path)

	reply := agent.Handle(context.Background(), protocol.Request{Type: protocol.ReqRenameSession, SessionID: "opencode:s1", Text: "  Hacking   course\n"})
	if reply.Type != protocol.EvtSessionUpdate || reply.Session.Name != "Hacking course" ||
		reply.Session.OriginalName != "Awaiting next instruction" || reply.Session.ID != "opencode:s1" {
		t.Fatalf("reply = %+v", reply.Session)
	}
	agent.refresh(context.Background(), false)
	if got := agent.Sessions()[0]; got.Name != "Hacking course" {
		t.Fatalf("after a sweep: %+v", got)
	}

	restarted, _ := namedDaemon(t, path)
	if got := restarted.Sessions()[0]; got.Name != "Hacking course" || got.ID != "opencode:s1" {
		t.Fatalf("after a restart: %+v", got)
	}

	// An empty name, or the agent's own, gives the session its name back.
	reset := restarted.Handle(context.Background(), protocol.Request{Type: protocol.ReqRenameSession, SessionID: "opencode:s1", Text: ""})
	if reset.Session.Name != "Awaiting next instruction" || reset.Session.OriginalName != "" {
		t.Fatalf("reset = %+v", reset.Session)
	}
	restarted.Handle(context.Background(), protocol.Request{Type: protocol.ReqRenameSession, SessionID: "opencode:s1", Text: "Course"})
	own := restarted.Handle(context.Background(), protocol.Request{Type: protocol.ReqRenameSession, SessionID: "opencode:s1", Text: "Awaiting next instruction"})
	if own.Session.Name != "Awaiting next instruction" || own.Session.OriginalName != "" {
		t.Fatalf("renamed to its own name = %+v", own.Session)
	}
}

// Every app hears a rename when it happens, not at the next sweep.
func TestARenameReachesEveryApp(t *testing.T) {
	agent, sink := namedDaemon(t, filepath.Join(t.TempDir(), "names.json"))
	agent.Handle(context.Background(), protocol.Request{Type: protocol.ReqRenameSession, SessionID: "opencode:s1", Text: "Course"})
	var heard bool
	sink.mu.Lock()
	events := append([]protocol.Event(nil), sink.events...)
	sink.mu.Unlock()
	for _, event := range events {
		heard = heard || (event.Type == protocol.EvtSessionUpdate && event.Session != nil && event.Session.Name == "Course")
	}
	if !heard {
		t.Fatal("the rename wasn't sent to the apps")
	}
}

func TestBadNamesAreRefused(t *testing.T) {
	agent, _ := namedDaemon(t, "")
	for _, bad := range []protocol.Request{
		{Type: protocol.ReqRenameSession, SessionID: "opencode:s1", Text: "bell\x07"},
		{Type: protocol.ReqRenameSession, SessionID: "opencode:s1", Text: strings.Repeat("x", 81)},
		{Type: protocol.ReqRenameSession, SessionID: "opencode:gone", Text: "Ghost"},
		{Type: protocol.ReqRenameSession, Text: "No session"},
	} {
		if event := agent.Handle(context.Background(), bad); event.Type != protocol.EvtError {
			t.Errorf("%+v was accepted: %+v", bad, event)
		}
	}
}

// A custom name on a pane-keyed Codex session (named before or after its first
// turn) follows the conversation when its window closes and it is resumed in a
// new tmux window, across restarts, renames, and resets.
func TestCustomNameSurvivesResumeInNewWindow(t *testing.T) {
	path := filepath.Join(t.TempDir(), "names.json")
	src := &bulkDiscoverySource{sessions: []protocol.Session{{
		ID:       "codex:tmux-agentman-codex-111",
		Kind:     protocol.KindCodex,
		NativeID: "agentman-codex-111", // before first turn: only the tmux name
		Name:     "finance-tracker",
	}}}
	registry := source.NewRegistry()
	registry.Add(src)
	agent := New(registry, &recordingSink{})
	agent.SetNamesFile(path)
	agent.refresh(context.Background(), true)

	// Rename before the first turn: saved under the tmux session ID only, never
	// under the transient tmux name as a conversation key.
	reply := agent.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqRenameSession,
		SessionID: "codex:tmux-agentman-codex-111",
		Text:      "Maeve Codex",
	})
	if reply.Type != protocol.EvtSessionUpdate || reply.Session.Name != "Maeve Codex" {
		t.Fatalf("initial rename = %+v", reply)
	}
	loaded := loadSessionNames(path)
	if _, hasPaneKey := loaded.names["codex:agentman-codex-111"]; hasPaneKey {
		t.Fatalf("saved transient tmux name as conversation key: %+v", loaded.names)
	}

	// First turn resolves the real conversation ID; the next sweep mirrors the
	// name onto codex:<conversationID>.
	const convID = "01a27630-9b6d-76f3-965c-320a4df378b7"
	src.sessions = []protocol.Session{{
		ID:       "codex:tmux-agentman-codex-111",
		Kind:     protocol.KindCodex,
		NativeID: convID,
		Name:     "finance-tracker",
	}}
	agent.refresh(context.Background(), false)
	if got := agent.Sessions()[0]; got.Name != "Maeve Codex" || got.OriginalName != "finance-tracker" {
		t.Fatalf("after native ID resolved = %+v", got)
	}

	// Window closes and the conversation is resumed in a brand new tmux window,
	// even after a daemon restart.
	resumedSrc := &bulkDiscoverySource{sessions: []protocol.Session{
		{
			ID:       "codex:tmux-agentman-codex-222",
			Kind:     protocol.KindCodex,
			NativeID: convID,
			Name:     "finance-tracker",
		},
		{
			ID:       "codex:" + convID,
			Kind:     protocol.KindCodex,
			NativeID: convID,
			State:    protocol.StateEnded,
			Name:     "finance-tracker",
		},
	}}
	reg2 := source.NewRegistry()
	reg2.Add(resumedSrc)
	restarted := New(reg2, &recordingSink{})
	restarted.SetNamesFile(path)
	restarted.refresh(context.Background(), true)

	for _, s := range restarted.Sessions() {
		if s.Name != "Maeve Codex" || s.OriginalName != "finance-tracker" {
			t.Errorf("after resume/restart %s = %+v, want Maeve Codex", s.ID, s)
		}
	}

	// Renaming in the new window updates the conversation key so a subsequent
	// resume in window 3 gets the updated name.
	renamed := restarted.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqRenameSession,
		SessionID: "codex:tmux-agentman-codex-222",
		Text:      "Maeve v2",
	})
	if renamed.Type != protocol.EvtSessionUpdate || renamed.Session.Name != "Maeve v2" {
		t.Fatalf("rename after resume = %+v", renamed)
	}
	resumedSrc.sessions = []protocol.Session{{
		ID:       "codex:tmux-agentman-codex-333",
		Kind:     protocol.KindCodex,
		NativeID: convID,
		Name:     "finance-tracker",
	}}
	restarted.refresh(context.Background(), true)
	if got := restarted.Sessions()[0]; got.Name != "Maeve v2" {
		t.Fatalf("after second resume = %+v, want Maeve v2", got)
	}

	// Clearing the name in the resumed window removes both keys so the old name
	// does not come back on the next sweep.
	cleared := restarted.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqRenameSession,
		SessionID: "codex:tmux-agentman-codex-333",
		Text:      "",
	})
	if cleared.Type != protocol.EvtSessionUpdate || cleared.Session.Name != "finance-tracker" || cleared.Session.OriginalName != "" {
		t.Fatalf("cleared = %+v", cleared.Session)
	}
	restarted.refresh(context.Background(), true)
	if got := restarted.Sessions()[0]; got.Name != "finance-tracker" || got.OriginalName != "" {
		t.Fatalf("after sweep following clear = %+v", got)
	}
}
