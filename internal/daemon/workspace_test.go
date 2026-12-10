package daemon

import (
	"context"
	"encoding/base64"
	"fmt"
	"image"
	"image/png"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"github.com/lenajeremy/agentman/internal/protocol"
)

func workspaceDaemon(dir string) *Daemon {
	return &Daemon{
		sessions: map[string]protocol.Session{
			"codex:test": {ID: "codex:test", Cwd: dir},
		},
		seen: newSeenPaths(),
	}
}

func TestWorkspaceReadsAnImageWithoutExposingItAsText(t *testing.T) {
	dir := t.TempDir()
	file, err := os.Create(filepath.Join(dir, "preview.png"))
	if err != nil {
		t.Fatal(err)
	}
	if err := png.Encode(file, image.NewRGBA(image.Rect(0, 0, 1, 1))); err != nil {
		t.Fatal(err)
	}
	if err := file.Close(); err != nil {
		t.Fatal(err)
	}
	d := workspaceDaemon(dir)
	result := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqReadFile, SessionID: "codex:test", Path: "preview.png"})
	if result.Type != protocol.EvtWorkspace || result.Workspace.MIME != "image/png" || result.Workspace.Text != "" {
		t.Fatalf("image: %+v", result)
	}
	if _, err := base64.StdEncoding.DecodeString(result.Workspace.Image); err != nil {
		t.Fatal(err)
	}
}

func TestWorkspaceConfinesReadsAndHidesPrivateFiles(t *testing.T) {
	dir := t.TempDir()
	outside := filepath.Join(t.TempDir(), "secret.txt")
	if err := os.WriteFile(outside, []byte("outside"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "main.go"), []byte("package main\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, ".env"), []byte("token=secret"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(outside, filepath.Join(dir, "alias.go")); err != nil {
		t.Fatal(err)
	}
	d := workspaceDaemon(dir)
	list := d.workspace(context.Background(), protocol.Request{Type: protocol.ReqListFiles, SessionID: "codex:test"})
	if list.Type != protocol.EvtWorkspace || len(list.Workspace.Entries) != 1 || list.Workspace.Entries[0].Name != "main.go" {
		t.Fatalf("unexpected listing: %+v", list)
	}
	for _, name := range []string{"../secret.txt", ".env", "alias.go", "/etc/passwd", "foo/../../secret.txt"} {
		result := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqReadFile, SessionID: "codex:test", Path: name})
		if result.Type != protocol.EvtError {
			t.Errorf("%q escaped: %+v", name, result)
		}
	}
	read := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqReadFile, SessionID: "codex:test", Path: "main.go"})
	if read.Type != protocol.EvtWorkspace || read.Workspace.Text != "package main\n" {
		t.Fatalf("read: %+v", read)
	}
}

func TestWorkspaceShowsWorkingTreeDiffAndUntrackedFiles(t *testing.T) {
	dir := t.TempDir()
	git := func(args ...string) {
		cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
		cmd.Env = append(os.Environ(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_SYSTEM=/dev/null")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	git("init", "-q")
	git("config", "user.email", "test@example.com")
	git("config", "user.name", "Test")
	if err := os.WriteFile(filepath.Join(dir, "a.go"), []byte("old\n"), 0600); err != nil {
		t.Fatal(err)
	}
	git("add", "a.go")
	git("commit", "-qm", "base")
	if err := os.WriteFile(filepath.Join(dir, "a.go"), []byte("new\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "b.go"), []byte("fresh\n"), 0600); err != nil {
		t.Fatal(err)
	}
	d := workspaceDaemon(dir)
	changes := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqListChanges, SessionID: "codex:test"})
	if changes.Type != protocol.EvtWorkspace || len(changes.Workspace.Changes) != 2 {
		t.Fatalf("changes: %+v", changes)
	}
	diff := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqFileDiff, SessionID: "codex:test", Path: "a.go"})
	if diff.Type != protocol.EvtWorkspace || !strings.Contains(diff.Workspace.Diff, "+new") || !strings.Contains(diff.Workspace.Diff, "-old") {
		t.Fatalf("diff: %+v", diff)
	}
	untracked := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqFileDiff, SessionID: "codex:test", Path: "b.go"})
	if untracked.Type != protocol.EvtWorkspace || !strings.Contains(untracked.Workspace.Diff, "+fresh") {
		t.Fatalf("untracked diff: %+v", untracked)
	}
}

// The diff panel's whitespace button: a file whose only change is its
// indentation shows that change, and nothing once whitespace is left out.
func TestFileDiffCanLeaveOutWhitespace(t *testing.T) {
	dir := t.TempDir()
	git := func(args ...string) {
		cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
		cmd.Env = append(os.Environ(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_SYSTEM=/dev/null")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	git("init", "-q")
	git("config", "user.email", "test@example.com")
	git("config", "user.name", "Test")
	write(t, dir, "a.go", "func a() {\nreturn\n}\n")
	git("add", "a.go")
	git("commit", "-qm", "base")
	write(t, dir, "a.go", "func a() {\n\treturn\n}\n")

	d := workspaceDaemon(dir)
	all := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqFileDiff, SessionID: "codex:test", Path: "a.go"})
	if all.Type != protocol.EvtWorkspace || !strings.Contains(all.Workspace.Diff, "+\treturn") {
		t.Fatalf("whitespace change missing: %+v", all)
	}
	quiet := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqFileDiff, SessionID: "codex:test", Path: "a.go", IgnoreWhitespace: true})
	if quiet.Type != protocol.EvtWorkspace || strings.Contains(quiet.Workspace.Diff, "@@") {
		t.Fatalf("whitespace change shown anyway: %+v", quiet)
	}
}

func TestWorkspaceChangesStayRelativeToNestedSessionDirectory(t *testing.T) {
	dir := t.TempDir()
	sub := filepath.Join(dir, "app")
	if err := os.Mkdir(sub, 0700); err != nil {
		t.Fatal(err)
	}
	git := func(args ...string) {
		cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
		cmd.Env = append(os.Environ(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_SYSTEM=/dev/null")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	git("init", "-q")
	git("config", "user.email", "test@example.com")
	git("config", "user.name", "Test")
	if err := os.WriteFile(filepath.Join(sub, "main.ts"), []byte("before\n"), 0600); err != nil {
		t.Fatal(err)
	}
	git("add", ".")
	git("commit", "-qm", "base")
	if err := os.WriteFile(filepath.Join(sub, "main.ts"), []byte("after\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "outside.ts"), []byte("outside\n"), 0600); err != nil {
		t.Fatal(err)
	}
	d := workspaceDaemon(sub)
	changes := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqListChanges, SessionID: "codex:test"})
	if changes.Type != protocol.EvtWorkspace || len(changes.Workspace.Changes) != 1 || changes.Workspace.Changes[0].Path != "main.ts" {
		t.Fatalf("nested changes: %+v", changes)
	}
}

func TestWorkspaceChangesHideSymlinks(t *testing.T) {
	dir := t.TempDir()
	if out, err := exec.Command("git", "-C", dir, "init", "-q").CombinedOutput(); err != nil {
		t.Fatalf("git init: %v %s", err, out)
	}
	if err := os.WriteFile(filepath.Join(dir, "visible.txt"), []byte("hello\n"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink("visible.txt", filepath.Join(dir, "alias.txt")); err != nil {
		t.Fatal(err)
	}
	changes := workspaceDaemon(dir).Handle(context.Background(), protocol.Request{
		Type: protocol.ReqListChanges, SessionID: "codex:test",
	})
	if changes.Type != protocol.EvtWorkspace || len(changes.Workspace.Changes) != 1 ||
		changes.Workspace.Changes[0].Path != "visible.txt" {
		t.Fatalf("symlink appeared in changes: %+v", changes)
	}
}

func TestWorkspaceDiffBeforeFirstCommitIncludesUnstagedEdits(t *testing.T) {
	dir := t.TempDir()
	git := func(args ...string) {
		t.Helper()
		if out, err := exec.Command("git", append([]string{"-C", dir}, args...)...).CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	git("init", "-q")
	file := filepath.Join(dir, "first.txt")
	if err := os.WriteFile(file, []byte("staged\n"), 0600); err != nil {
		t.Fatal(err)
	}
	git("add", "first.txt")
	if err := os.WriteFile(file, []byte("current\n"), 0600); err != nil {
		t.Fatal(err)
	}
	diff := workspaceDaemon(dir).Handle(context.Background(), protocol.Request{
		Type: protocol.ReqFileDiff, SessionID: "codex:test", Path: "first.txt",
	})
	if diff.Type != protocol.EvtWorkspace || !strings.Contains(diff.Workspace.Diff, "+current") ||
		strings.Contains(diff.Workspace.Diff, "+staged") {
		t.Fatalf("first commit diff: %+v", diff)
	}
}

// gitRepo makes a directory git can report on, so listChanges has something
// real to read rather than a stub.
func gitRepo(t *testing.T) string {
	t.Helper()
	dir := t.TempDir()
	for _, args := range [][]string{
		{"init", "-q"},
		{"config", "user.email", "test@example.com"},
		{"config", "user.name", "Test"},
	} {
		cmd := exec.Command("git", args...)
		cmd.Dir = dir
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Skipf("git unavailable: %v %s", err, out)
		}
	}
	return dir
}

func write(t *testing.T, dir, rel, body string) {
	t.Helper()
	full := filepath.Join(dir, filepath.FromSlash(rel))
	if err := os.MkdirAll(filepath.Dir(full), 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(full, []byte(body), 0o600); err != nil {
		t.Fatal(err)
	}
}

// Regression: every segment beginning with a dot was private, against a nine
// name allowlist. An agent working in .agents or .claude produced a changes
// screen that said there was nothing to review.
func TestWorkspaceListsChangesInsideDotFolders(t *testing.T) {
	dir := gitRepo(t)
	write(t, dir, ".agents/skills/search/cli.ts", "export const go = 1;\n")
	write(t, dir, ".claude/settings.json", "{}\n")
	write(t, dir, ".vscode/launch.json", "{}\n")
	write(t, dir, "main.go", "package main\n")

	d := workspaceDaemon(dir)
	event := d.workspace(context.Background(), protocol.Request{Type: protocol.ReqListChanges, SessionID: "codex:test"})
	if event.Type != protocol.EvtWorkspace {
		t.Fatalf("unexpected event: %+v", event)
	}
	seen := map[string]bool{}
	for _, change := range event.Workspace.Changes {
		seen[change.Path] = true
	}
	for _, want := range []string{
		".agents/skills/search/cli.ts", ".claude/settings.json",
		".vscode/launch.json", "main.go",
	} {
		if !seen[want] {
			t.Errorf("%s was hidden; got %v", want, seen)
		}
	}
}

func TestWorkspaceStillHidesCredentialsInDotFolders(t *testing.T) {
	dir := gitRepo(t)
	write(t, dir, ".env", "TOKEN=live\n")
	write(t, dir, ".env.local", "TOKEN=live\n")
	write(t, dir, ".ssh/id_rsa", "-----BEGIN-----\n")
	write(t, dir, ".aws/config", "[default]\n")
	write(t, dir, ".docker/config.json", "{}\n")
	write(t, dir, ".npmrc", "//registry:_authToken=x\n")
	write(t, dir, ".git-credentials", "https://x:y@github.com\n")
	write(t, dir, "safe.go", "package main\n")

	d := workspaceDaemon(dir)
	event := d.workspace(context.Background(), protocol.Request{Type: protocol.ReqListChanges, SessionID: "codex:test"})
	for _, change := range event.Workspace.Changes {
		if change.Path != "safe.go" {
			t.Errorf("%s should not have been listed", change.Path)
		}
	}
	if event.Workspace.Hidden == 0 {
		t.Error("withheld files were not counted, so the app cannot say so")
	}
	for _, name := range []string{
		".env", ".env.local", ".ssh/id_rsa", ".aws/config",
		".docker/config.json", ".npmrc", ".git-credentials",
	} {
		result := d.Handle(context.Background(), protocol.Request{Type: protocol.ReqReadFile, SessionID: "codex:test", Path: name})
		if result.Type != protocol.EvtError {
			t.Errorf("%q was readable: %+v", name, result)
		}
	}
}

func TestWorkspaceCountsWhatItHidesWhenListingFiles(t *testing.T) {
	dir := t.TempDir()
	write(t, dir, "main.go", "package main\n")
	write(t, dir, ".env", "TOKEN=live\n")
	write(t, dir, ".vscode/launch.json", "{}\n")

	d := workspaceDaemon(dir)
	event := d.workspace(context.Background(), protocol.Request{Type: protocol.ReqListFiles, SessionID: "codex:test"})
	names := map[string]bool{}
	for _, entry := range event.Workspace.Entries {
		names[entry.Name] = true
	}
	if !names["main.go"] || !names[".vscode"] {
		t.Errorf("expected main.go and .vscode, got %v", names)
	}
	if names[".env"] {
		t.Error(".env was listed")
	}
	if event.Workspace.Hidden != 1 {
		t.Errorf("Hidden = %d, want 1", event.Workspace.Hidden)
	}
}

// Regression: a new file's diff was built without a hunk header. The app drops
// everything before the first @@ as preamble, so a complete diff arrived and
// was parsed down to nothing, and the screen then said there were no changes
// to show for a file that was entirely new.
func TestNewFileDiffCarriesAHunkHeader(t *testing.T) {
	dir := gitRepo(t)
	write(t, dir, "fresh.go", "package main\n\nfunc main() {}\n")

	d := workspaceDaemon(dir)
	event := d.workspace(context.Background(), protocol.Request{
		Type: protocol.ReqFileDiff, SessionID: "codex:test", Path: "fresh.go",
	})
	if event.Type != protocol.EvtWorkspace {
		t.Fatalf("unexpected event: %+v", event)
	}
	diff := event.Workspace.Diff
	if !strings.Contains(diff, "@@ -0,0 +1,3 @@") {
		t.Errorf("no hunk header for three added lines:\n%s", diff)
	}
	for _, want := range []string{"+package main", "+func main() {}"} {
		if !strings.Contains(diff, want) {
			t.Errorf("missing %q in:\n%s", want, diff)
		}
	}
}

// The count in the header has to describe what actually follows, or a reader
// is told about lines that are not there.
func TestNewFileDiffHeaderCountsOnlyWhatItSends(t *testing.T) {
	dir := gitRepo(t)
	write(t, dir, "empty.txt", "")

	d := workspaceDaemon(dir)
	event := d.workspace(context.Background(), protocol.Request{
		Type: protocol.ReqFileDiff, SessionID: "codex:test", Path: "empty.txt",
	})
	if event.Type != protocol.EvtWorkspace {
		t.Fatalf("unexpected event: %+v", event)
	}
	if !strings.Contains(event.Workspace.Diff, "@@ -0,0 +1,0 @@") {
		t.Errorf("empty file header wrong:\n%s", event.Workspace.Diff)
	}
}

// The app accepts a diff of at most 256 KiB. A large new file's diff was
// trimmed to that before its header was added, so it came out 47 bytes over,
// and the app dropped the reply and waited 30 seconds for one.
func TestALargeNewFileDiffFitsWhatTheAppAccepts(t *testing.T) {
	dir := t.TempDir()
	if out, err := exec.Command("git", "-C", dir, "init", "-q").CombinedOutput(); err != nil {
		t.Fatalf("%v %s", err, out)
	}
	if err := os.WriteFile(filepath.Join(dir, "big.txt"), []byte(strings.Repeat("a\n", 150_000)), 0o600); err != nil {
		t.Fatal(err)
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	diff, truncated, err := fileDiff(context.Background(), dir, root, "big.txt", false)
	if err != nil {
		t.Fatal(err)
	}
	if len(diff) > maxGitOutput || !truncated {
		t.Fatalf("diff is %d bytes (limit %d), truncated %v", len(diff), maxGitOutput, truncated)
	}
	header := strings.SplitN(diff, "\n", 4)[2]
	lines := strings.Count(diff, "\n+") - 1 // every added line, less the +++ header
	if header != fmt.Sprintf("@@ -0,0 +1,%d @@", lines) {
		t.Errorf("hunk header %q does not count the %d lines sent", header, lines)
	}
}

func TestWorkspaceBranchDiffIncludesCommittedUncommittedAndUntracked(t *testing.T) {
	dir := t.TempDir()
	git := func(args ...string) {
		t.Helper()
		cmd := exec.Command("git", append([]string{"-C", dir}, args...)...)
		cmd.Env = append(os.Environ(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_SYSTEM=/dev/null")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("git %v: %v %s", args, err, out)
		}
	}
	git("init", "-q", "-b", "main")
	git("config", "user.email", "test@example.com")
	git("config", "user.name", "Test")
	write(t, dir, "keep.go", "package main\nvar a = 1\n")
	write(t, dir, "remove.go", "package main\nvar dead = true\n")
	write(t, dir, "app/sub.go", "package app\nvar s = 1\n")
	git("add", ".")
	git("commit", "-qm", "base on main")

	// Feature branch in a separate worktree (the primary multi-agent scenario).
	wt := filepath.Join(t.TempDir(), "wt-feat")
	git("worktree", "add", "-q", "-b", "feat/branch-diff", wt)

	wtGit := func(args ...string) {
		t.Helper()
		cmd := exec.Command("git", append([]string{"-C", wt}, args...)...)
		cmd.Env = append(os.Environ(), "GIT_CONFIG_GLOBAL=/dev/null", "GIT_CONFIG_SYSTEM=/dev/null")
		if out, err := cmd.CombinedOutput(); err != nil {
			t.Fatalf("wt git %v: %v %s", args, err, out)
		}
	}
	// Commit 1 on feature branch: edit keep.go, delete remove.go, add committed.go.
	write(t, wt, "keep.go", "package main\nvar a = 2\n")
	if err := os.Remove(filepath.Join(wt, "remove.go")); err != nil {
		t.Fatal(err)
	}
	write(t, wt, "committed.go", "package main\nvar c = 1\n")
	wtGit("add", "-A")
	wtGit("commit", "-qm", "feature commit")

	// Additional uncommitted edit + untracked file in the worktree.
	write(t, wt, "keep.go", "package main\nvar a = 3\n")
	write(t, wt, "app/untracked.go", "package app\nvar u = 1\n")

	d := workspaceDaemon(wt)

	// Uncommitted scope only sees keep.go + app/untracked.go.
	uncommitted := d.Handle(context.Background(), protocol.Request{
		Type: protocol.ReqListChanges, SessionID: "codex:test",
	})
	if uncommitted.Type != protocol.EvtWorkspace || len(uncommitted.Workspace.Changes) != 2 {
		t.Fatalf("uncommitted changes: %+v", uncommitted)
	}

	// Branch scope sees keep.go (net 1->3), remove.go (deleted), committed.go (added), app/untracked.go (untracked).
	branch := d.Handle(context.Background(), protocol.Request{
		Type: protocol.ReqListChanges, SessionID: "codex:test", Scope: "branch",
	})
	if branch.Type != protocol.EvtWorkspace {
		t.Fatalf("branch changes error: %+v", branch)
	}
	if branch.Workspace.BaseBranch != "main" {
		t.Fatalf("baseBranch = %q, want main", branch.Workspace.BaseBranch)
	}
	byPath := map[string]protocol.WorkspaceChange{}
	for _, c := range branch.Workspace.Changes {
		byPath[c.Path] = c
	}
	for _, want := range []string{"keep.go", "remove.go", "committed.go", "app/untracked.go"} {
		if _, ok := byPath[want]; !ok {
			t.Errorf("missing %q in branch changes: %+v", want, branch.Workspace.Changes)
		}
	}
	if byPath["remove.go"].Status != "D" || byPath["committed.go"].Status != "A" || byPath["app/untracked.go"].Status != "??" {
		t.Errorf("unexpected statuses: %+v", byPath)
	}

	// File diff in branch scope compares against merge-base (shows -var a = 1 and +var a = 3).
	diff := d.Handle(context.Background(), protocol.Request{
		Type: protocol.ReqFileDiff, SessionID: "codex:test", Path: "keep.go", Scope: "branch",
	})
	if diff.Type != protocol.EvtWorkspace || !strings.Contains(diff.Workspace.Diff, "-var a = 1") || !strings.Contains(diff.Workspace.Diff, "+var a = 3") {
		t.Fatalf("branch keep.go diff: %+v", diff)
	}

	// Deleted file committed on branch still renders a deletion diff.
	delDiff := d.Handle(context.Background(), protocol.Request{
		Type: protocol.ReqFileDiff, SessionID: "codex:test", Path: "remove.go", Scope: "branch",
	})
	if delDiff.Type != protocol.EvtWorkspace || !strings.Contains(delDiff.Workspace.Diff, "-var dead = true") {
		t.Fatalf("branch remove.go diff: %+v", delDiff)
	}

	// Untracked file in subdirectory works when session cwd is that subdirectory.
	subDaemon := workspaceDaemon(filepath.Join(wt, "app"))
	subBranch := subDaemon.Handle(context.Background(), protocol.Request{
		Type: protocol.ReqListChanges, SessionID: "codex:test", Scope: "branch",
	})
	if subBranch.Type != protocol.EvtWorkspace || len(subBranch.Workspace.Changes) != 1 || subBranch.Workspace.Changes[0].Path != "untracked.go" {
		t.Fatalf("subdirectory branch changes: %+v", subBranch)
	}

	// Invalid scope is rejected.
	bad := d.Handle(context.Background(), protocol.Request{
		Type: protocol.ReqListChanges, SessionID: "codex:test", Scope: "bogus",
	})
	if bad.Type != protocol.EvtError {
		t.Fatalf("invalid scope should fail: %+v", bad)
	}
}
