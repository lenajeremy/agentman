package daemon

import (
	"bufio"
	"os"
	"path/filepath"
	"strings"
	"sync"
)

// projectRoots remembers the repository each folder belongs to, found from
// the files on disk rather than by running git: a folder's .git directory
// makes it a checkout, and a .git file names the repository a worktree
// belongs to. Like a folder's picture, the answer is kept for as long as
// the daemon runs.
type projectRoots struct {
	mu    sync.Mutex
	found map[string]string
	home  string
}

func newProjectRoots() *projectRoots {
	home, _ := os.UserHomeDir()
	return &projectRoots{found: map[string]string{}, home: filepath.Clean(home)}
}

// lookup returns the folder of the main checkout cwd is in, or "".
func (p *projectRoots) lookup(cwd string) string {
	if cwd == "" {
		return ""
	}
	cwd = filepath.Clean(cwd)
	p.mu.Lock()
	root, ok := p.found[cwd]
	p.mu.Unlock()
	if ok {
		return root
	}
	root = findProjectRoot(cwd, p.home)
	// One folder by one name: a worktree's .git file names its checkout
	// by the real path (/private/var), the agent by the one it was given.
	if real, err := filepath.EvalSymlinks(root); root != "" && err == nil {
		root = real
	}
	p.mu.Lock()
	p.found[cwd] = root
	p.mu.Unlock()
	return root
}

// findProjectRoot walks up from cwd to the first folder with a .git in it.
// A home folder kept in git (dotfiles) is no project: everything under it
// would be one.
func findProjectRoot(cwd, home string) string {
	dir := filepath.Clean(cwd)
	for {
		if dir == home || dir == "/" {
			return ""
		}
		git := filepath.Join(dir, ".git")
		if info, err := os.Lstat(git); err == nil {
			if info.IsDir() {
				return dir
			}
			if info.Mode().IsRegular() {
				return mainCheckout(dir, git)
			}
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return ""
		}
		dir = parent
	}
}

// mainCheckout reads a worktree's .git file ("gitdir: <repo>/.git/worktrees/
// <name>") for the checkout it was made from. A submodule's file points into
// its parent's .git/modules, and a submodule is a project of its own, as is
// anything this can't read.
func mainCheckout(dir, gitFile string) string {
	file, err := os.Open(gitFile)
	if err != nil {
		return dir
	}
	defer file.Close()
	line, _ := bufio.NewReader(file).ReadString('\n')
	gitdir, ok := strings.CutPrefix(strings.TrimSpace(line), "gitdir:")
	if !ok {
		return dir
	}
	gitdir = strings.TrimSpace(gitdir)
	if !filepath.IsAbs(gitdir) {
		gitdir = filepath.Join(dir, gitdir)
	}
	gitdir = filepath.Clean(gitdir)
	if filepath.Base(filepath.Dir(gitdir)) != "worktrees" {
		return dir
	}
	common := filepath.Dir(filepath.Dir(gitdir))
	if filepath.Base(common) == ".git" {
		return filepath.Dir(common)
	}
	// A bare repository: its worktrees' project is the repository itself.
	return strings.TrimSuffix(common, ".git")
}
