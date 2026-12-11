package daemon

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
)

func TestClassifyChangePath(t *testing.T) {
	cases := map[string]string{
		"src/webhooks/dispatch.ts":                       protocol.ChangeCategoryCode,
		"desktop/Agentman/Views/TaskPanel.swift":         protocol.ChangeCategoryCode,
		"internal/daemon/workspace.go":                   protocol.ChangeCategoryCode,
		"internal/daemon/workspace_test.go":              protocol.ChangeCategoryTests,
		"desktop/AgentmanTests/T3ParityFeaturesTests.swift": protocol.ChangeCategoryTests,
		"src/webhooks/dispatch.test.ts":                  protocol.ChangeCategoryTests,
		"src/webhooks/__tests__/retry.tsx":               protocol.ChangeCategoryTests,
		"tests/test_worker.py":                           protocol.ChangeCategoryTests,
		"package-lock.json":                              protocol.ChangeCategoryGenerated,
		"go.sum":                                         protocol.ChangeCategoryGenerated,
		"api/proto/service.pb.go":                        protocol.ChangeCategoryGenerated,
		"src/webhooks/fixtures.json":                     protocol.ChangeCategoryGenerated,
		"desktop/Agentman.xcodeproj/project.pbxproj":     protocol.ChangeCategoryGenerated,
		"__generated__/graphql.ts":                       protocol.ChangeCategoryGenerated,
	}
	for path, want := range cases {
		if got := classifyChangePath(path); got != want {
			t.Errorf("classifyChangePath(%q) = %q, want %q", path, got, want)
		}
	}
}

type fakeGuideManager struct {
	called bool
	guide  *protocol.ReviewGuide
}

func (f *fakeGuideManager) Handles(protocol.RequestType) bool                  { return false }
func (f *fakeGuideManager) Handle(context.Context, protocol.Request) protocol.Event { return protocol.Event{} }
func (f *fakeGuideManager) TurnComplete(protocol.Session)                      {}
func (f *fakeGuideManager) NeedsAnswer(protocol.Session)                       {}
func (f *fakeGuideManager) SessionsChanged([]protocol.Session)                 {}
func (f *fakeGuideManager) On() bool                                           { return true }
func (f *fakeGuideManager) WriteReviewGuide(_ context.Context, diffHash, scope, baseBranch string, files []protocol.ReviewGuideFile, _ bool) (*protocol.ReviewGuide, error) {
	f.called = true
	if f.guide != nil {
		cp := *f.guide
		cp.DiffHash = diffHash
		cp.Scope = scope
		cp.BaseBranch = baseBranch
		return &cp, nil
	}
	return nil, os.ErrInvalid
}

func initTestRepo(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	run := func(args ...string) {
		t.Helper()
		cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
		cmd.Env = append(os.Environ(),
			"GIT_AUTHOR_NAME=Test", "GIT_AUTHOR_EMAIL=test@example.com",
			"GIT_COMMITTER_NAME=Test", "GIT_COMMITTER_EMAIL=test@example.com",
		)
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v\n%s", args, err, out)
		}
	}
	run("init")
	if err := os.MkdirAll(filepath.Join(dir, "src"), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "src", "app.go"), []byte("package src\n\nfunc Hello() string { return \"old\" }\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	run("add", ".")
	run("commit", "-m", "initial")
	return dir
}

func TestListChangesClassifiesAndReviewGuideAndUndoFile(t *testing.T) {
	dir := initTestRepo(t)
	if err := os.WriteFile(filepath.Join(dir, "src", "app.go"), []byte("package src\n\nfunc Hello() string { return \"new\" }\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "src", "app_test.go"), []byte("package src\n// test\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "go.sum"), []byte("example v1.0.0 h1:abc\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	d := &Daemon{
		sessions: map[string]protocol.Session{
			"claude:s1": {ID: "claude:s1", Cwd: dir},
		},
	}

	// 1. list_changes returns deterministic categories.
	listed := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqListChanges, SessionID: "claude:s1"})
	if listed.Type != protocol.EvtWorkspace || listed.Workspace == nil {
		t.Fatalf("list_changes = %+v", listed)
	}
	cats := map[string]string{}
	for _, ch := range listed.Workspace.Changes {
		cats[ch.Path] = ch.Category
	}
	if cats["src/app.go"] != protocol.ChangeCategoryCode ||
		cats["src/app_test.go"] != protocol.ChangeCategoryTests ||
		cats["go.sum"] != protocol.ChangeCategoryGenerated {
		t.Fatalf("unexpected categories: %+v", cats)
	}

	// 2. review_guide without manager falls back deterministically, excluding tests/gen from main chapter.
	fb := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqReviewGuide, SessionID: "claude:s1"})
	if fb.Type != protocol.EvtReviewGuide || fb.ReviewGuide == nil {
		t.Fatalf("fallback review_guide = %+v", fb)
	}
	if fb.ReviewGuide.Source != "fallback" || fb.ReviewGuide.CodeFiles != 1 || fb.ReviewGuide.TestFiles != 1 || fb.ReviewGuide.GeneratedFiles != 1 {
		t.Fatalf("fallback guide = %+v", fb.ReviewGuide)
	}
	if len(fb.ReviewGuide.Chapters) != 1 || fb.ReviewGuide.Chapters[0].Files[0] != "src/app.go" {
		t.Fatalf("fallback chapters = %+v", fb.ReviewGuide.Chapters)
	}

	// 3. review_guide delegates to ReviewGuideWriter when installed.
	mgr := &fakeGuideManager{
		guide: &protocol.ReviewGuide{
			Headline:  "Update greeting in Hello",
			Source:    "ai",
			CodeFiles: 1,
			Chapters: []protocol.ReviewChapter{{
				ID: "ch-1", Index: 1, Title: "Return new greeting",
				Summary: "Hello now returns new instead of old.",
				Files:   []string{"src/app.go"},
			}},
		},
	}
	d.SetManager(mgr)
	ai := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqReviewGuide, SessionID: "claude:s1"})
	if !mgr.called || ai.Type != protocol.EvtReviewGuide || ai.ReviewGuide.Headline != "Update greeting in Hello" {
		t.Fatalf("ai review_guide = %+v (called=%v)", ai, mgr.called)
	}

	// 4. undo_file reverts tracked modified file and removes untracked file.
	reverted := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqUndoFile, SessionID: "claude:s1", Path: "src/app.go"})
	if reverted.Type != protocol.EvtChangeUndone {
		t.Fatalf("undo_file tracked = %+v", reverted)
	}
	raw, _ := os.ReadFile(filepath.Join(dir, "src", "app.go"))
	if string(raw) != "package src\n\nfunc Hello() string { return \"old\" }\n" {
		t.Fatalf("app.go not reverted: %q", string(raw))
	}

	removed := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqUndoFile, SessionID: "claude:s1", Path: "src/app_test.go"})
	if removed.Type != protocol.EvtChangeUndone {
		t.Fatalf("undo_file untracked = %+v", removed)
	}
	if _, err := os.Stat(filepath.Join(dir, "src", "app_test.go")); !os.IsNotExist(err) {
		t.Fatalf("expected app_test.go to be removed, err=%v", err)
	}
}
