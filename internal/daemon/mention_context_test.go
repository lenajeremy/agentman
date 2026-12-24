package daemon

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

type mentionTestSource struct {
	kind     protocol.Kind
	sessions []protocol.Session
	messages map[string][]protocol.Message
	injected []struct{ id, text string }
	launched []struct{ cwd, prompt string }
	nextID   string
	// pages is the session each page read was of, in turn.
	pages []string
}

func (s *mentionTestSource) Kind() protocol.Kind { return s.kind }
func (s *mentionTestSource) Discover(context.Context) ([]protocol.Session, error) {
	return s.sessions, nil
}

// Page reads back from the end, a page at a time, as the real adapters do.
func (s *mentionTestSource) Page(_ context.Context, id, before string, limit int) (protocol.Page, error) {
	s.pages = append(s.pages, id)
	all := s.messages[id]
	end := len(all)
	if before != "" {
		at, _ := strconv.Atoi(before)
		end = min(at, end)
	}
	start := max(0, end-limit)
	page := append([]protocol.Message(nil), all[start:end]...)
	if start == 0 {
		return protocol.NewPage(id, page, "", false), nil
	}
	return protocol.NewPage(id, page, strconv.Itoa(start), true), nil
}
func (s *mentionTestSource) Follow(ctx context.Context, _ string, _ chan<- []protocol.Message) error {
	<-ctx.Done()
	return ctx.Err()
}
func (s *mentionTestSource) Inject(_ context.Context, id, text string) (protocol.InjectMode, error) {
	s.injected = append(s.injected, struct{ id, text string }{id: id, text: text})
	return protocol.InjectAPI, nil
}
func (s *mentionTestSource) Launch(_ context.Context, cwd, prompt string, _ []string) (string, error) {
	s.launched = append(s.launched, struct{ cwd, prompt string }{cwd: cwd, prompt: prompt})
	return s.nextID, nil
}

func initTempGitRepo(t *testing.T, dir string) {
	t.Helper()
	run := func(args ...string) {
		t.Helper()
		cmd := exec.Command("git", args...)
		cmd.Dir = dir
		cmd.Env = append(os.Environ(),
			"GIT_AUTHOR_NAME=Test",
			"GIT_AUTHOR_EMAIL=test@example.com",
			"GIT_COMMITTER_NAME=Test",
			"GIT_COMMITTER_EMAIL=test@example.com",
		)
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v failed: %v\n%s", args, err, string(out))
		}
	}
	run("init", "-b", "feat/mentions")
	if err := os.WriteFile(filepath.Join(dir, "README.md"), []byte("# Demo\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	run("add", "README.md")
	run("commit", "-m", "initial commit")
	// Add a dirty tracked change, an untracked file, a subdir, and a skipped node_modules dir.
	if err := os.WriteFile(filepath.Join(dir, "README.md"), []byte("# Demo updated\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "main.go"), []byte("package main\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(dir, "cmd", "app"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(filepath.Join(dir, "node_modules", "pkg"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, ".env"), []byte("SECRET=1\n"), 0o600); err != nil {
		t.Fatal(err)
	}
}

func TestValidateMentionRefs(t *testing.T) {
	valid := []protocol.MentionRef{
		{Kind: protocol.MentionThread, ID: "claude:abc", Name: "Auth"},
		{Kind: protocol.MentionProject, Name: "Repo", Path: "/Users/test/repo"},
		{Kind: protocol.MentionPR, Number: 42, Name: "Fix"},
	}
	if err := validateMentionRefs(valid); err != nil {
		t.Fatalf("expected valid refs, got %v", err)
	}

	cases := []struct {
		name string
		refs []protocol.MentionRef
	}{
		{"unknown kind", []protocol.MentionRef{{Kind: "issue", Number: 1}}},
		{"missing thread id", []protocol.MentionRef{{Kind: protocol.MentionThread}}},
		{"missing project path", []protocol.MentionRef{{Kind: protocol.MentionProject}}},
		{"bad pr number", []protocol.MentionRef{{Kind: protocol.MentionPR, Number: 0}}},
		{"control char", []protocol.MentionRef{{Kind: protocol.MentionThread, ID: "claude:1", Name: "bad\x1b[31m"}}},
		{"bidi char", []protocol.MentionRef{{Kind: protocol.MentionProject, Path: "/tmp/a\u202Eb"}}},
		{"too many", make([]protocol.MentionRef, maxMentionRefs+1)},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			if err := validateMentionRefs(tc.refs); err == nil {
				t.Fatalf("expected validation error for %s", tc.name)
			}
		})
	}
}

func TestStripReferencedContext(t *testing.T) {
	wrapped := "Check this thread\n\n" + referencedContextOpen + "\n" + referencedContextHeader +
		"\n<thread id=\"claude:1\" name=\"One\">\nUser: hi\n</thread>\n" + referencedContextClose
	if got := stripReferencedContext(wrapped); got != "Check this thread" {
		t.Fatalf("stripReferencedContext = %q", got)
	}

	casual := "How does " + referencedContextOpen + " work in Agentman?"
	if got := stripReferencedContext(casual); got != casual {
		t.Fatalf("casual mention should stay untouched, got %q", got)
	}
}

func TestMentionContextExpansionSendAndStart(t *testing.T) {
	fakeHome := t.TempDir()
	projDir := filepath.Join(fakeHome, "demo-app")
	if err := os.MkdirAll(projDir, 0o755); err != nil {
		t.Fatal(err)
	}
	initTempGitRepo(t, projDir)

	// Hidden dir inside home that must be rejected.
	sshDir := filepath.Join(fakeHome, ".ssh")
	if err := os.MkdirAll(sshDir, 0o700); err != nil {
		t.Fatal(err)
	}

	origHome := mentionHomeDir
	mentionHomeDir = func() (string, error) { return fakeHome, nil }
	defer func() { mentionHomeDir = origHome }()

	var prCalls atomic.Int32
	origPRFetcher := prDetailFetcher
	prDetailFetcher = func(_ context.Context, cwd string, number int) *prDetail {
		prCalls.Add(1)
		if number == 228 {
			return &prDetail{
				Number:       228,
				Title:        "Add mention context expansion",
				State:        "OPEN",
				HeadBranch:   "feat/mention-context",
				BaseBranch:   "main",
				Author:       "lenajeremy",
				URL:          "https://github.com/lenajeremy/agentman/pull/228",
				Body:         "Expands @thread, @project, and #PR tags on send.\x1b[31m",
				Additions:    240,
				Deletions:    18,
				ChangedFiles: 2,
				Files: []ghPRFile{
					{Path: "internal/daemon/mentions.go", Additions: 200, Deletions: 0},
					{Path: "desktop/Agentman/Design/FileMentions.swift", Additions: 40, Deletions: 18},
				},
			}
		}
		return nil // simulate offline/missing for other numbers
	}
	defer func() { prDetailFetcher = origPRFetcher }()

	nestedBlock := "Previous prompt\n\n" + referencedContextOpen + "\n" + referencedContextHeader +
		"\n<thread id=\"old\" name=\"Old\">\nSHOULD_NOT_NEST\n</thread>\n" + referencedContextClose

	claudeSrc := &mentionTestSource{
		kind: protocol.KindClaude,
		sessions: []protocol.Session{
			{ID: "claude:active", Kind: protocol.KindClaude, Name: "Active", Cwd: projDir},
			{ID: "claude:ref-live", Kind: protocol.KindClaude, Name: "OAuth Refactor", Cwd: projDir},
		},
		messages: map[string][]protocol.Message{
			"claude:ref-live": {
				{ID: "m1", Role: protocol.RoleUser, Text: "Refactor OAuth PKCE flow"},
				{ID: "m2", Role: protocol.RoleAssistant, Text: "Updated token.go with PKCE verifier."},
				{ID: "m3", Role: protocol.RoleAssistant, Tool: &protocol.Tool{Name: "Edit", Summary: "token.go", Status: protocol.ToolOK}},
				{ID: "m4", Role: protocol.RoleAssistant, IsSidechain: true, Text: "SIDECHAIN_NOISE"},
				{ID: "m5", Role: protocol.RoleUser, Text: nestedBlock},
			},
			"claude:ref-ended": {
				{ID: "e1", Role: protocol.RoleUser, Text: "Audit SQLite WAL mode"},
				{ID: "e2", Role: protocol.RoleAssistant, Text: "Enabled WAL and busy_timeout=5000."},
			},
		},
	}
	cursorSrc := &mentionTestSource{
		kind:   protocol.KindCursorCLI,
		nextID: "cursor-cli:new-1",
	}

	reg := source.NewRegistry()
	reg.Add(claudeSrc)
	reg.Add(cursorSrc)
	d := New(reg, &recordingSink{})
	d.refresh(context.Background(), true)
	d.folders.remember([]protocol.Session{
		{ID: "claude:ref-ended", Kind: protocol.KindClaude, Name: "SQLite Audit", Cwd: projDir, State: protocol.StateEnded},
	})

	// 1. Send message referencing live thread (duplicated), ended thread, project,
	//    forbidden ~/.ssh project, online PR #228, and offline PR #999.
	reply := d.Handle(context.Background(), protocol.Request{
		Type:      protocol.ReqSendMessage,
		SessionID: "claude:active",
		ClientID:  "send-1",
		Text:      `Compare Thread "OAuth Refactor" with Project "demo-app" and PR #228`,
		References: []protocol.MentionRef{
			{Kind: protocol.MentionThread, ID: "claude:ref-live", Name: "OAuth Refactor"},
			{Kind: protocol.MentionThread, ID: "claude:ref-live", Name: "OAuth Refactor"}, // duplicate
			{Kind: protocol.MentionThread, ID: "claude:ref-ended", Name: "SQLite Audit"},
			{Kind: protocol.MentionProject, Name: "demo-app", Path: projDir},
			{Kind: protocol.MentionProject, Name: "ssh", Path: sshDir},
			{Kind: protocol.MentionPR, Number: 228, Name: "Add mention context expansion"},
			{Kind: protocol.MentionPR, Number: 999, Name: "Offline PR", Branch: "fix/offline", URL: "https://example.com/pr/999"},
		},
	})
	if reply.Type != protocol.EvtSendResult || reply.Status != protocol.StatusDelivered {
		t.Fatalf("send reply = %+v", reply)
	}
	if len(claudeSrc.injected) != 1 {
		t.Fatalf("expected 1 injected message, got %d", len(claudeSrc.injected))
	}
	delivered := claudeSrc.injected[0].text
	if containsTerminalControl(delivered) {
		t.Fatalf("delivered prompt must not contain terminal control characters")
	}

	// Verify thread context (live + ended), deduplication, and stripping.
	if strings.Count(delivered, `<thread id="claude:ref-live"`) != 1 {
		t.Fatalf("expected deduplicated live thread block, got:\n%s", delivered)
	}
	for _, want := range []string{
		referencedContextOpen,
		referencedContextHeader,
		referencedContextClose,
		"Refactor OAuth PKCE flow",
		"Updated token.go with PKCE verifier.",
		"Audit SQLite WAL mode",
		"Enabled WAL and busy_timeout=5000.",
		// Project git branch, dirty files, and top-level files:
		"Git branch: feat/mentions",
		"README.md",
		"main.go",
		"cmd/",
		// PR #228 rich details:
		`number="228"`,
		"feat/mention-context -> main",
		"Author: @lenajeremy",
		"+240 -18 across 2 files",
		"internal/daemon/mentions.go (+200/-0)",
		// Offline PR #999 graceful fallback:
		`number="999"`,
		"Branch: fix/offline",
		"https://example.com/pr/999",
		// Forbidden ~/.ssh rejected safely:
		"Directory could not be read from disk.",
	} {
		if !strings.Contains(delivered, want) {
			t.Errorf("delivered prompt missing %q\n--- delivered ---\n%s", want, delivered)
		}
	}
	for _, forbid := range []string{"SIDECHAIN_NOISE", "SHOULD_NOT_NEST", "node_modules", ".env"} {
		if strings.Contains(delivered, forbid) {
			t.Errorf("delivered prompt must not leak %q\n--- delivered ---\n%s", forbid, delivered)
		}
	}

	// 2. Verify PR detail cache hit on second reference to #228 + StartSession expansion.
	//    Note: ReqStartSession resolves launchDirectory relative to real os.UserHomeDir,
	//    so exercise startLocalSession's expansion directly via appendMentionContext as well
	//    and test ReqStartSession against a temp subfolder under real home if writable.
	second := d.appendMentionContext(context.Background(), projDir, "Check PR #228 again", []protocol.MentionRef{
		{Kind: protocol.MentionPR, Number: 228},
	})
	if !strings.Contains(second, "internal/daemon/mentions.go") {
		t.Fatalf("second expansion missing cached PR detail:\n%s", second)
	}
	// Call 1 was #228, call 2 was #999; the second #228 must hit cache (still 2 calls total).
	if got := prCalls.Load(); got != 2 {
		t.Fatalf("expected PR detail cache hit (2 fetcher calls total), got %d", got)
	}
}

func TestStartSessionExpandsReferences(t *testing.T) {
	fakeHome := t.TempDir()
	t.Setenv("HOME", fakeHome)
	dir := filepath.Join(fakeHome, "work")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		t.Fatal(err)
	}
	rel := "work"

	cursorSrc := &mentionTestSource{
		kind:   protocol.KindCursorCLI,
		nextID: "cursor-cli:started-1",
		sessions: []protocol.Session{
			{ID: "cursor-cli:prev", Kind: protocol.KindCursorCLI, Name: "Prior Thread", Cwd: dir},
		},
		messages: map[string][]protocol.Message{
			"cursor-cli:prev": {
				{ID: "p1", Role: protocol.RoleUser, Text: "Investigate flaky webhook test"},
				{ID: "p2", Role: protocol.RoleAssistant, Text: "Root cause was missing clock mock."},
			},
		},
	}

	reg := source.NewRegistry()
	reg.Add(cursorSrc)
	d := New(reg, &recordingSink{})
	d.refresh(context.Background(), true)

	reply := d.Handle(context.Background(), protocol.Request{
		Type:     protocol.ReqStartSession,
		Kind:     protocol.KindCursorCLI,
		Path:     rel,
		ClientID: "start-ref-1",
		Text:     `Follow up on Thread "Prior Thread"`,
		References: []protocol.MentionRef{
			{Kind: protocol.MentionThread, ID: "cursor-cli:prev", Name: "Prior Thread"},
		},
	})
	if reply.Type != protocol.EvtSessionStarted || reply.SessionID != "cursor-cli:started-1" {
		t.Fatalf("start reply = %+v", reply)
	}
	if len(cursorSrc.launched) != 1 {
		t.Fatalf("expected 1 launch, got %d", len(cursorSrc.launched))
	}
	launchedPrompt := cursorSrc.launched[0].prompt
	if !strings.Contains(launchedPrompt, "Root cause was missing clock mock.") {
		t.Fatalf("launched prompt missing expanded thread transcript:\n%s", launchedPrompt)
	}
}

func TestMentionContextBudgetAndCap(t *testing.T) {
	claudeSrc := &mentionTestSource{
		kind:     protocol.KindClaude,
		messages: map[string][]protocol.Message{},
	}
	var refs []protocol.MentionRef
	bigText := strings.Repeat("detailed technical finding about cache invalidation. ", 90)
	for i := 1; i <= 8; i++ {
		id := "claude:t-" + string(rune('0'+i))
		claudeSrc.sessions = append(claudeSrc.sessions, protocol.Session{
			ID: id, Kind: protocol.KindClaude, Name: "Thread " + string(rune('0'+i)), Cwd: t.TempDir(),
		})
		claudeSrc.messages[id] = []protocol.Message{
			{ID: "u1", Role: protocol.RoleUser, Text: "Goal " + string(rune('0'+i))},
			{ID: "a1", Role: protocol.RoleAssistant, Text: bigText},
			{ID: "u2", Role: protocol.RoleUser, Text: "Follow-up " + string(rune('0'+i))},
			{ID: "a2", Role: protocol.RoleAssistant, Text: bigText},
		}
		refs = append(refs, protocol.MentionRef{Kind: protocol.MentionThread, ID: id, Name: "Thread " + string(rune('0'+i))})
	}
	reg := source.NewRegistry()
	reg.Add(claudeSrc)
	d := New(reg, &recordingSink{})
	d.refresh(context.Background(), true)

	userText := "Synthesize all of these"
	out := d.appendMentionContext(context.Background(), "", userText, refs)
	if !strings.HasPrefix(out, userText) {
		t.Fatalf("user text was modified or truncated")
	}
	if count := strings.Count(out, "<thread "); count > maxExpandedMentionRefs {
		t.Fatalf("expected at most %d expanded threads, got %d", maxExpandedMentionRefs, count)
	}
	// Total appended context must stay bounded near mentionTotalBudgetBytes.
	added := len(out) - len(userText)
	if added > mentionTotalBudgetBytes+512 {
		t.Fatalf("expanded context exceeded budget: %d bytes", added)
	}
}
