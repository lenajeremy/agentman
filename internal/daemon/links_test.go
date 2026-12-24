package daemon

import (
	"context"
	"path/filepath"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

func TestSessionLinksPersistAndAliasNativeID(t *testing.T) {
	path := filepath.Join(t.TempDir(), "links.json")
	links := loadSessionLinks(path)
	if err := links.set("codex:tmux-%42", "claude:parent-1", protocol.RelationSide); err != nil {
		t.Fatal(err)
	}

	// First discovery sees pane ID with resolved NativeID: applies lineage and
	// aliases Kind:NativeID automatically so ended copies remain linked.
	live := links.apply(protocol.Session{
		ID:       "codex:tmux-%42",
		Kind:     protocol.KindCodex,
		NativeID: "thread-abc",
	})
	if live.ParentSessionID != "claude:parent-1" || live.Relation != protocol.RelationSide {
		t.Fatalf("live session link = %q / %q", live.ParentSessionID, live.Relation)
	}

	// Reload from disk and verify ended session keyed by Kind:NativeID inherits the link.
	reloaded := loadSessionLinks(path)
	ended := reloaded.apply(protocol.Session{
		ID:       "codex:thread-abc",
		Kind:     protocol.KindCodex,
		NativeID: "thread-abc",
	})
	if ended.ParentSessionID != "claude:parent-1" || ended.Relation != protocol.RelationSide {
		t.Fatalf("ended aliased session link = %q / %q", ended.ParentSessionID, ended.Relation)
	}
}

func TestDaemonRefreshAppliesLinks(t *testing.T) {
	path := filepath.Join(t.TempDir(), "links.json")
	registry := source.NewRegistry()
	registry.Add(&bulkDiscoverySource{sessions: []protocol.Session{
		{ID: "claude:child", Kind: protocol.KindClaude, Name: "Side chat"},
	}})
	sink := &recordingSink{}
	d := New(registry, sink)
	d.SetLinksFile(path)
	if err := d.links.set("claude:child", "claude:parent", protocol.RelationFork); err != nil {
		t.Fatal(err)
	}
	d.refresh(context.Background(), true)
	sessions := d.Sessions()
	if len(sessions) != 1 || sessions[0].ParentSessionID != "claude:parent" || sessions[0].Relation != protocol.RelationFork {
		t.Fatalf("refreshed sessions = %+v", sessions)
	}
}

// handedToCodex is a Claude thread handed to Codex in a new pane, read once
// before Codex's first turn, when the pane's name stands in for the thread's
// ID, and once after it.
func handedToCodex(t *testing.T, path string) (links *sessionLinks, claude, codex protocol.Session) {
	t.Helper()
	links = loadSessionLinks(path)
	claude = protocol.Session{ID: "claude:main", Kind: protocol.KindClaude, NativeID: "main", State: protocol.StateIdle}
	codex = protocol.Session{ID: "codex:tmux-agentman-codex-1", Kind: protocol.KindCodex, NativeID: "agentman-codex-1", State: protocol.StateIdle}
	if _, err := links.recordHandoff(claude, "m1", codex.ID, protocol.KindCodex, "", "full", ""); err != nil {
		t.Fatal(err)
	}
	links.apply(codex)
	codex.NativeID = "thread-abc"
	if got := links.apply(codex); got.SupersededBy != "" {
		t.Fatalf("active session superseded by %q", got.SupersededBy)
	}
	return links, claude, codex
}

// A handed-off session whose window closed and which was resumed in another
// is still the thread's active one. It used to count as replaced by its own
// closed window, so every list left it out.
func TestHandedOffSessionResumedInAnotherPaneStaysActive(t *testing.T) {
	for _, restarted := range []bool{false, true} {
		path := filepath.Join(t.TempDir(), "links.json")
		links, claude, codex := handedToCodex(t, path)
		if restarted {
			links = loadSessionLinks(path)
		}

		// Its window closed: the session goes by its thread's ID, then by its
		// new window's once it is resumed.
		for _, id := range []string{"codex:thread-abc", "codex:tmux-agentman-codex-2"} {
			codex.ID = id
			got := links.apply(codex)
			if got.SupersededBy != "" || got.Relation != protocol.RelationHandoff || got.ParentSessionID != claude.ID {
				t.Fatalf("restarted=%v: %s = superseded by %q, %q of %q", restarted, id, got.SupersededBy, got.Relation, got.ParentSessionID)
			}
			if got := links.apply(claude); got.SupersededBy != id {
				t.Fatalf("restarted=%v: claude superseded by %q, want %q", restarted, got.SupersededBy, id)
			}
			// Its page still shows the conversation from before the handoff.
			if thread := links.handoffThreadFor(id); thread == nil || thread.ActiveSessionID != id || thread.Segments[1].SessionID != id {
				t.Fatalf("restarted=%v: thread of %s = %+v", restarted, id, thread)
			}
		}
	}
}

// Files written before kept the pane's name as the thread's ID.
func TestHandoffLearnsThreadIDOverSavedPaneName(t *testing.T) {
	path := filepath.Join(t.TempDir(), "links.json")
	links, _, codex := handedToCodex(t, path)
	for _, thread := range links.handoffs {
		thread.Segments[1].NativeKey = "codex:agentman-codex-1"
	}
	if err := links.saveLocked(); err != nil {
		t.Fatal(err)
	}

	links = loadSessionLinks(path)
	links.apply(codex)
	links = loadSessionLinks(path)
	codex.ID = "codex:tmux-agentman-codex-2"
	if got := links.apply(codex); got.SupersededBy != "" {
		t.Fatalf("resumed session superseded by %q", got.SupersededBy)
	}
	if thread := links.handoffThreadFor(codex.ID); thread == nil || thread.ActiveSessionID != codex.ID {
		t.Fatalf("thread of the resumed session = %+v", thread)
	}
}

// Another conversation started in the handed-off window (/new) belongs to no
// earlier part of the thread, so nothing replaced it.
func TestNewConversationInHandedOffPaneIsNotSuperseded(t *testing.T) {
	links, _, codex := handedToCodex(t, filepath.Join(t.TempDir(), "links.json"))
	codex.NativeID = "thread-new"
	links.apply(codex)
	codex.ID = "codex:tmux-agentman-codex-2"
	if got := links.apply(codex); got.SupersededBy != "" {
		t.Fatalf("new conversation superseded by %q", got.SupersededBy)
	}
}

// A past copy read from history never takes the thread from the live session.
func TestEndedCopyDoesNotTakeOverHandoff(t *testing.T) {
	links, claude, codex := handedToCodex(t, filepath.Join(t.TempDir(), "links.json"))
	ended := codex
	ended.ID, ended.State = "codex:thread-abc", protocol.StateEnded
	if got := links.apply(ended); got.SupersededBy != "" {
		t.Fatalf("ended copy superseded by %q", got.SupersededBy)
	}
	if got := links.apply(claude); got.SupersededBy != codex.ID {
		t.Fatalf("claude superseded by %q, want %q", got.SupersededBy, codex.ID)
	}
}

// Side chats opened before a thread changed agent stay with the thread: the
// session they were opened from is hidden once another has taken it over.
func TestSideChatsFollowTheirThreadToAnotherAgent(t *testing.T) {
	l := loadSessionLinks("")
	l.set("claude:side", "claude:s1", protocol.RelationSide)
	l.set("claude:fork", "claude:s1", protocol.RelationFork)
	side := protocol.Session{ID: "claude:side", Kind: protocol.KindClaude}
	if got := l.apply(side).ParentSessionID; got != "claude:s1" {
		t.Fatalf("before the switch: %q", got)
	}
	l.recordHandoff(protocol.Session{ID: "claude:s1", Kind: protocol.KindClaude}, "m1", "codex:s2", protocol.KindCodex, "", "full", "")
	if got := l.apply(side); got.ParentSessionID != "codex:s2" || got.Relation != protocol.RelationSide {
		t.Fatalf("after the switch: %q %q", got.ParentSessionID, got.Relation)
	}
	if got := l.apply(protocol.Session{ID: "claude:fork", Kind: protocol.KindClaude}).ParentSessionID; got != "claude:s1" {
		t.Fatalf("a fork keeps where it came from: %q", got)
	}
}
