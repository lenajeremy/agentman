package source

import (
	"bytes"
	"io"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// cwdChunkBytes is the chunk size used when walking a transcript backwards for
// live working-directory and sibling-worktree detection.
const cwdChunkBytes int64 = modelScanBytes

// cwdMaxScanBytes caps how far back a cold scan walks when searching for the
// last explicit edit/worktree target in a large transcript.
const cwdMaxScanBytes int64 = 32 * 1024 * 1024

// cwdLineBacktrackLimit bounds how far before minOffset an incremental scan
// steps back to align with the start of a line split across two sweeps.
const cwdLineBacktrackLimit int64 = 512 * 1024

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

// cwdScanResult describes the outcome of scanning a transcript range for live
// working-directory updates.
type cwdScanResult struct {
	cwd            string
	decided        bool
	viaExplicitCwd bool
}

// cwdRangeScanner inspects [minOffset, endOffset) of path newest-first and
// reports whether the range contained a decisive cwd/worktree transition.
type cwdRangeScanner func(path, base string, minOffset, endOffset int64, prev cwdScanResult) cwdScanResult

// scanFileRangeReverse reads [minOffset, endOffset) of path backwards in
// cwdChunkBytes chunks, calling visit on each complete line newest-first until
// visit returns true. When minOffset > 0 and does not sit immediately after a
// newline, scanning extends back to the start of that line so a partially
// flushed record from the previous sweep is parsed once complete.
func scanFileRangeReverse(path string, minOffset, endOffset int64, visit func([]byte) bool) {
	if endOffset <= 0 || minOffset >= endOffset {
		return
	}
	file, err := os.Open(path)
	if err != nil {
		return
	}
	defer file.Close()

	if minOffset > 0 {
		minOffset = alignToLineStart(file, minOffset)
	}
	if minOffset >= endOffset {
		return
	}

	var carry []byte
	pos := endOffset
	for pos > minOffset {
		start := pos - cwdChunkBytes
		if start < minOffset {
			start = minOffset
		}
		n := int(pos - start)
		buf := make([]byte, n+len(carry))
		readN, err := file.ReadAt(buf[:n], start)
		if err != nil && err != io.EOF {
			return
		}
		if readN < n {
			copy(buf[readN:], carry)
			buf = buf[:readN+len(carry)]
		} else if len(carry) > 0 {
			copy(buf[n:], carry)
		}
		carry = nil

		// Every chunk except the very first (start == minOffset) may begin
		// mid-line; keep the bytes before its first '\n' as carry for the
		// earlier chunk so no line is ever broken across chunk boundaries.
		stopAt := 0
		if start > minOffset {
			if nl := bytes.IndexByte(buf, '\n'); nl >= 0 {
				carry = append([]byte(nil), buf[:nl]...)
				stopAt = nl + 1
			} else {
				// Entire chunk is part of one long line; accumulate until newline
				// (bounded so a corrupt single-line file cannot grow unboundedly).
				if len(buf) <= int(cwdLineBacktrackLimit)*4 {
					carry = buf
				}
				pos = start
				continue
			}
		}

		for end := len(buf); end > stopAt; {
			nl := bytes.LastIndexByte(buf[stopAt:end], '\n')
			var lineStart int
			if nl >= 0 {
				lineStart = stopAt + nl + 1
			} else {
				lineStart = stopAt
			}
			line := bytes.TrimSuffix(buf[lineStart:end], []byte{'\r'})
			if len(line) > 0 && visit(line) {
				return
			}
			if nl < 0 {
				break
			}
			end = lineStart - 1
		}
		pos = start
	}
}

// alignToLineStart returns offset unchanged when the byte before offset is '\n'
// (exact line boundary), or backs up to the byte after the preceding '\n' so a
// record that was mid-write on the previous sweep is scanned whole.
func alignToLineStart(file *os.File, offset int64) int64 {
	if offset <= 0 {
		return 0
	}
	var prev [1]byte
	if n, err := file.ReadAt(prev[:], offset-1); err == nil && n == 1 && prev[0] == '\n' {
		return offset
	}
	backStart := offset - cwdLineBacktrackLimit
	if backStart < 0 {
		backStart = 0
	}
	buf := make([]byte, offset-backStart)
	n, err := file.ReadAt(buf, backStart)
	if err != nil && err != io.EOF {
		return offset
	}
	buf = buf[:n]
	if nl := bytes.LastIndexByte(buf, '\n'); nl >= 0 {
		return backStart + int64(nl) + 1
	}
	return backStart
}

// cwdCache remembers a transcript-derived working directory keyed by file path,
// size, mtime, and baseline cwd so an unchanged transcript costs one stat call.
// When a transcript grows with neutral activity (reads, non-repo commands,
// prose), only the newly appended slice is scanned and any previously detected
// sibling worktree is preserved instead of falling out of a fixed tail window.
type cwdCache struct {
	mu      sync.Mutex
	entries map[string]cwdCacheEntry
}

type cwdCacheEntry struct {
	size           int64
	mtime          time.Time
	base           string
	cwd            string
	viaExplicitCwd bool
}

func newCwdCache() *cwdCache {
	return &cwdCache{entries: map[string]cwdCacheEntry{}}
}

// lookup returns the cached result for path at its current size/mtime, scanning
// only newly appended bytes when the file grew, or walking backwards in chunks
// on cold start / truncation / baseline change.
func (c *cwdCache) lookup(path, base string, scan cwdRangeScanner) string {
	if path == "" {
		return ""
	}
	info, err := os.Stat(path)
	if err != nil {
		return ""
	}
	size := info.Size()
	mtime := info.ModTime()

	c.mu.Lock()
	entry, ok := c.entries[path]
	c.mu.Unlock()

	cachedValid := ok && entry.base == base && (entry.cwd == "" || dirExists(entry.cwd))
	if cachedValid && entry.size == size && entry.mtime.Equal(mtime) {
		return entry.cwd
	}

	var result cwdScanResult
	if cachedValid && size > entry.size {
		prev := cwdScanResult{cwd: entry.cwd, decided: true, viaExplicitCwd: entry.viaExplicitCwd}
		delta := scan(path, base, entry.size, size, prev)
		if delta.decided {
			result = delta
		} else {
			result = prev
		}
	} else {
		minOffset := max(size-cwdMaxScanBytes, 0)
		result = scan(path, base, minOffset, size, cwdScanResult{})
	}

	c.mu.Lock()
	if c.entries == nil {
		c.entries = map[string]cwdCacheEntry{}
	}
	c.entries[path] = cwdCacheEntry{
		size:           size,
		mtime:          mtime,
		base:           base,
		cwd:            result.cwd,
		viaExplicitCwd: result.viaExplicitCwd,
	}
	c.mu.Unlock()
	return result.cwd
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
