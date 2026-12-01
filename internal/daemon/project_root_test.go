package daemon

import (
	"os"
	"path/filepath"
	"testing"
)

func TestAFoldersProjectIsItsMainCheckout(t *testing.T) {
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	home := filepath.Join(base, "home")
	repo := filepath.Join(home, "code", "agentman")
	worktree := filepath.Join(home, "Agentman", "Worktrees", "agentman", "redesign")
	module := filepath.Join(repo, "vendor", "lib")
	loose := filepath.Join(home, "notes")
	for _, dir := range []string{filepath.Join(repo, ".git", "worktrees", "redesign"), filepath.Join(repo, "mobile", "app"),
		worktree, filepath.Join(repo, ".git", "modules", "lib"), module, loose} {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			t.Fatal(err)
		}
	}
	write := func(path, text string) {
		if err := os.WriteFile(path, []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(worktree, ".git"), "gitdir: "+filepath.Join(repo, ".git", "worktrees", "redesign")+"\n")
	write(filepath.Join(module, ".git"), "gitdir: ../../.git/modules/lib\n")
	// A home folder kept in git is no project.
	if err := os.MkdirAll(filepath.Join(home, ".git"), 0o755); err != nil {
		t.Fatal(err)
	}

	for folder, want := range map[string]string{
		repo:                                 repo,
		filepath.Join(repo, "mobile", "app"): repo,
		worktree:                             repo,
		module:                               module,
		loose:                                "",
		home:                                 "",
	} {
		if got := findProjectRoot(folder, home); got != want {
			t.Errorf("findProjectRoot(%s) = %q, want %q", folder, got, want)
		}
	}

	roots := &projectRoots{found: map[string]string{}, home: home}
	if got := roots.lookup(worktree + "/"); got != repo {
		t.Fatalf("lookup = %q", got)
	}
	if roots.found[worktree] != repo {
		t.Fatalf("kept: %v", roots.found)
	}
	// Through a link to the same folder, the same project.
	link := filepath.Join(base, "link")
	if err := os.Symlink(repo, link); err != nil {
		t.Fatal(err)
	}
	if got := roots.lookup(filepath.Join(link, "mobile")); got != repo {
		t.Fatalf("through a link: %q, want %q", got, repo)
	}
}
