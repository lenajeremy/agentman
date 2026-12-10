package source

import (
	"os"
	"path/filepath"
	"sync"
	"time"
)

// cwdScanBytes is how much of a transcript's tail is searched for live
// working directory updates and sibling-worktree edits.
const cwdScanBytes = modelScanBytes

// liveProcessCwd returns a running process's current working directory, or ""
// when unavailable. Skips pid <= 1 and the daemon's own pid (which unit tests
// reuse as a stand-in live pid).
func liveProcessCwd(pid int) string {
	if pid <= 1 || pid == os.Getpid() {
		return ""
	}
	cwd, err := readProcessCwd(pid)
	if err != nil || !filepath.IsAbs(cwd) {
		return ""
	}
	return filepath.Clean(cwd)
}

// dirExists reports whether path is an existing absolute directory on disk.
func dirExists(path string) bool {
	if path == "" || !filepath.IsAbs(path) {
		return false
	}
	info, err := os.Stat(path)
	return err == nil && info.IsDir()
}

// sameDirectory reports whether two absolute paths name the same directory,
// accounting for symlinks such as /var -> /private/var on macOS.
func sameDirectory(a, b string) bool {
	if a == "" || b == "" {
		return false
	}
	a, b = filepath.Clean(a), filepath.Clean(b)
	if a == b {
		return true
	}
	ia, errA := os.Stat(a)
	ib, errB := os.Stat(b)
	if errA == nil && errB == nil {
		return os.SameFile(ia, ib)
	}
	ra, errA := filepath.EvalSymlinks(a)
	rb, errB := filepath.EvalSymlinks(b)
	return errA == nil && errB == nil && ra == rb
}

// preferLiveDir returns candidate when it is an existing directory distinct
// from base, and base otherwise. Keeping base when both resolve to the same
// directory preserves the user's logical symlink spelling.
func preferLiveDir(base, candidate string) string {
	if candidate == "" || !dirExists(candidate) {
		return base
	}
	if base != "" && sameDirectory(base, candidate) {
		return base
	}
	return filepath.Clean(candidate)
}

// cwdCache remembers a transcript-derived working directory keyed by file path,
// size, mtime, and baseline cwd so an unchanged transcript costs one stat call.
type cwdCache struct {
	mu      sync.Mutex
	entries map[string]cwdCacheEntry
}

type cwdCacheEntry struct {
	size  int64
	mtime time.Time
	base  string
	cwd   string
}

func newCwdCache() *cwdCache {
	return &cwdCache{entries: map[string]cwdCacheEntry{}}
}

// lookup returns the cached result for path at its current size/mtime, calling
// read only when the file changed or base changed.
func (c *cwdCache) lookup(path, base string, read func(path, base string) string) string {
	if path == "" {
		return ""
	}
	info, err := os.Stat(path)
	if err != nil {
		return ""
	}
	c.mu.Lock()
	if entry, ok := c.entries[path]; ok && entry.size == info.Size() && entry.mtime.Equal(info.ModTime()) && entry.base == base {
		c.mu.Unlock()
		return entry.cwd
	}
	c.mu.Unlock()

	cwd := read(path, base)

	c.mu.Lock()
	if c.entries == nil {
		c.entries = map[string]cwdCacheEntry{}
	}
	c.entries[path] = cwdCacheEntry{size: info.Size(), mtime: info.ModTime(), base: base, cwd: cwd}
	c.mu.Unlock()
	return cwd
}

func (c *cwdCache) forget(live map[string]bool) {
	c.mu.Lock()
	defer c.mu.Unlock()
	for path := range c.entries {
		if !live[path] {
			delete(c.entries, path)
		}
	}
}
