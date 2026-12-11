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
