package daemon

import (
	"context"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

func TestParseAndRankPRs(t *testing.T) {
	raw := `[
		{"number": 228, "title": "Site: Download for Mac gets Agentman 0.53.0", "state": "MERGED", "headRefName": "site/mac-0.53.0", "url": "https://github.com/lenajeremy/agentman/pull/228", "isDraft": false, "author": {"login": "lenajeremy"}},
		{"number": 225, "title": "Fix LSP race condition", "state": "OPEN", "headRefName": "fix/lsp-race", "url": "https://github.com/lenajeremy/agentman/pull/225", "isDraft": true, "author": {"login": "lenajeremy"}},
		{"number": 22, "title": "Initial terminal panel", "state": "CLOSED", "headRefName": "feat/term", "url": "https://github.com/lenajeremy/agentman/pull/22", "isDraft": false, "author": {"login": "alice"}}
	]`
	prs := parseGitHubPRs(raw)
	if len(prs) != 3 || prs[0].Number != 228 || !prs[1].Draft || prs[2].Author != "alice" {
		t.Fatalf("parsed prs = %+v", prs)
	}

	// Exact number ranks first over prefix matches (#22 before #225/#228).
	byNum := rankPRs("22", prs, 10)
	if len(byNum) < 3 || byNum[0].Number != 22 {
		t.Fatalf("rank by number = %+v", byNum)
	}

	// Title/branch fuzzy match.
	byText := rankPRs("lsp", prs, 10)
	if len(byText) != 1 || byText[0].Number != 225 {
		t.Fatalf("rank by text = %+v", byText)
	}
}

func TestDaemonListPRsCachesPerRepo(t *testing.T) {
	orig := prFetcher
	defer func() { prFetcher = orig }()

	calls := 0
	prFetcher = func(_ context.Context, _ string) []protocol.PullRequest {
		calls++
		return []protocol.PullRequest{
			{Number: 101, Title: "Add side chats", State: "OPEN", Branch: "feat/side-chats", URL: "https://github.com/o/r/pull/101"},
			{Number: 99, Title: "Fix scroll lag", State: "MERGED", Branch: "fix/scroll", URL: "https://github.com/o/r/pull/99"},
		}
	}

	dir := t.TempDir()
	reg := source.NewRegistry()
	reg.Add(&bulkDiscoverySource{sessions: []protocol.Session{{ID: "claude:s1", Kind: protocol.KindClaude, Cwd: dir}}})
	d := New(reg, &recordingSink{})
	d.refresh(context.Background(), true)

	ev1 := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqListPRs, SessionID: "claude:s1", Text: "#side"})
	if ev1.Type != protocol.EvtPRs || len(ev1.PRs) != 1 || ev1.PRs[0].Number != 101 {
		t.Fatalf("ev1 = %+v", ev1)
	}
	ev2 := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqListPRs, SessionID: "claude:s1", Text: "99"})
	if ev2.Type != protocol.EvtPRs || len(ev2.PRs) != 1 || ev2.PRs[0].Number != 99 {
		t.Fatalf("ev2 = %+v", ev2)
	}
	if calls != 1 {
		t.Fatalf("expected 1 cached gh fetch, got %d", calls)
	}

	// Historical/ended session remembered from folder listing also resolves PRs.
	d.folders.remember([]protocol.Session{{ID: "claude:ended-1", Kind: protocol.KindClaude, Cwd: dir}})
	evEnded := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqListPRs, SessionID: "claude:ended-1", Text: "side"})
	if evEnded.Type != protocol.EvtPRs || len(evEnded.PRs) != 1 || evEnded.PRs[0].Number != 101 {
		t.Fatalf("ended session PR lookup = %+v", evEnded)
	}

	// Unknown session returns an error cleanly.
	evMissing := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqListPRs, SessionID: "claude:does-not-exist", Text: ""})
	if evMissing.Type != protocol.EvtError {
		t.Fatalf("expected error for unknown session, got %+v", evMissing)
	}
}
