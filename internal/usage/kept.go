package usage

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"maps"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

// Agentman asks agy for titles and summaries, and agy saves each run as a
// conversation of half a megabyte: thousands of them. They can be deleted,
// but what they cost belongs in Usage. So before one is deleted, its calls are
// kept here, and Usage counts them for as long as the conversation is gone.
//
// Unlike the cache, this file is the only record of those calls once the
// conversations are deleted: it is never thrown away or rebuilt. Each kept
// conversation is one line added to its end, so a write cut off part way
// loses only that line, and the conversation it was for wasn't deleted.

// keptConversation is one deleted conversation's calls, from every copy of it
// that was found.
type keptConversation struct {
	ID     string               `json:"id"`
	KeptAt time.Time            `json:"keptAt"`
	Copies []keptConversationDB `json:"copies"`
}

// keptConversationDB is one copy's calls. The calls are written as the cache
// writes them: a change to Record or diskAntigravityCall must still read the
// lines already written (TestAKeptLineFromTheFirstVersionStillReads).
type keptConversationDB struct {
	Path  string                `json:"path"`
	Calls []diskAntigravityCall `json:"calls"`
}

// keptUsage is the file of kept conversations. A conversation that used no
// tokens has nothing to keep, and no line.
type keptUsage struct {
	mu   sync.Mutex
	path string
	// broken is set when the file couldn't be read: nothing more is kept
	// until it can be, so nothing is deleted whose calls would be lost.
	broken error
}

// loadKeptUsage reads the file, and the conversations it keeps: a
// conversation kept twice by its last line.
func loadKeptUsage(path string) (*keptUsage, []keptConversation) {
	k := &keptUsage{path: path}
	f, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) {
		return k, nil
	}
	if err != nil {
		k.broken = err
		return k, nil
	}
	defer f.Close()
	byID := map[string]keptConversation{}
	lines := bufio.NewScanner(f)
	lines.Buffer(make([]byte, 0, 64<<10), 64<<20)
	for lines.Scan() {
		line := bytes.TrimSpace(lines.Bytes())
		if len(line) == 0 {
			continue
		}
		var c keptConversation
		if err := json.Unmarshal(line, &c); err != nil || c.ID == "" {
			// A last line cut off by a crash: its conversation is still
			// there, as the keep that wrote it never finished.
			continue
		}
		byID[c.ID] = c
	}
	if err := lines.Err(); err != nil {
		k.broken = err
		return k, nil
	}
	return k, slices.Collect(maps.Values(byID))
}

// add writes conversations' calls to the end of the file, and to disk,
// before they are counted as kept.
func (k *keptUsage) add(cs []keptConversation) error {
	k.mu.Lock()
	defer k.mu.Unlock()
	if k.broken != nil {
		return fmt.Errorf("usage: the file of kept usage can't be read: %w", k.broken)
	}
	var lines []byte
	for _, c := range cs {
		if c.calls() == 0 {
			continue
		}
		line, err := json.Marshal(c)
		if err != nil {
			return err
		}
		lines = append(append(lines, line...), '\n')
	}
	if len(lines) == 0 {
		return nil
	}
	if err := os.MkdirAll(filepath.Dir(k.path), 0o700); err != nil {
		return err
	}
	f, err := os.OpenFile(k.path, os.O_WRONLY|os.O_CREATE|os.O_APPEND, 0o600)
	if err != nil {
		return err
	}
	if _, err := f.Write(lines); err != nil {
		_ = f.Close()
		return err
	}
	if err := f.Sync(); err != nil {
		_ = f.Close()
		return err
	}
	return f.Close()
}

func (c keptConversation) calls() int {
	n := 0
	for _, copy := range c.Copies {
		n += len(copy.Calls)
	}
	return n
}

// calls are the kept conversations' calls, by the path each copy had.
func keptCalls(cs []keptConversation) map[string][]antigravityCall {
	out := map[string][]antigravityCall{}
	for _, c := range cs {
		for _, copy := range c.Copies {
			if len(copy.Calls) == 0 {
				continue
			}
			calls := make([]antigravityCall, len(copy.Calls))
			for i, call := range copy.Calls {
				calls[i] = antigravityCall{record: call.Record, keys: call.Keys, timed: call.Timed}
			}
			out[copy.Path] = calls
		}
	}
	return out
}

// WithKept names the file that keeps what deleted conversations cost.
func WithKept(path string) ScannerOption {
	return func(s *Scanner) { s.keptPath = path }
}

// KeepAntigravity reads what each Antigravity conversation named cost, from
// every copy of it there is, and keeps it, so it is still counted once the
// conversation is deleted. It returns the IDs it kept: only those may be
// deleted. One with no database, or one that couldn't all be read, isn't
// kept.
func (s *Scanner) KeepAntigravity(ctx context.Context, ids ...string) ([]string, error) {
	kept := s.keptUsage()
	if kept == nil {
		return nil, errors.New("usage: there is no file to keep usage in")
	}
	var cs []keptConversation
	for _, id := range ids {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		c, ok := readKept(ctx, s.antigravityRoots, id)
		if ok {
			cs = append(cs, c)
		}
	}
	if len(cs) == 0 {
		return nil, nil
	}
	if err := kept.add(cs); err != nil {
		return nil, err
	}
	s.antigravity.addKept(keptCalls(cs))
	out := make([]string, len(cs))
	for i, c := range cs {
		out[i] = c.ID
	}
	return out, nil
}

// readKept reads every copy of one conversation, or says it can't be kept.
func readKept(ctx context.Context, roots []string, id string) (keptConversation, bool) {
	paths := findAntigravityConversation(roots, id)
	if len(paths) == 0 {
		return keptConversation{}, false
	}
	c := keptConversation{ID: id, KeptAt: time.Now()}
	for _, path := range paths {
		info, err := os.Stat(path)
		if err != nil {
			return keptConversation{}, false
		}
		calls, bad, err := readAntigravityDB(ctx, path, info.ModTime())
		if err != nil || bad {
			return keptConversation{}, false
		}
		copy := keptConversationDB{Path: path, Calls: make([]diskAntigravityCall, len(calls))}
		for i, call := range calls {
			copy.Calls[i] = diskAntigravityCall{Record: call.record, Keys: call.keys, Timed: call.timed}
		}
		c.Copies = append(c.Copies, copy)
	}
	return c, true
}

// AntigravityTotals are the tokens of every Antigravity call there is, by
// model: those in conversations and those kept from deleted ones.
func (s *Scanner) AntigravityTotals(ctx context.Context) map[string]protocol.Tokens {
	s.keptUsage()
	records, _ := s.antigravity.read(ctx, s.antigravityRoots, time.Time{})
	out := map[string]protocol.Tokens{}
	for _, r := range records {
		out[r.Model] = out[r.Model].Add(r.Tokens)
	}
	return out
}

// keptUsage reads the file of kept usage the first time it is needed.
func (s *Scanner) keptUsage() *keptUsage {
	if s.keptPath == "" {
		return nil
	}
	s.keptOnce.Do(func() {
		var kept []keptConversation
		s.kept, kept = loadKeptUsage(s.keptPath)
		s.antigravity.addKept(keptCalls(kept))
	})
	return s.kept
}

// findAntigravityConversation is every database named for the conversation
// under the roots: agy's own, and any copy its IDE keeps.
func findAntigravityConversation(roots []string, id string) []string {
	if !agyConversationID.MatchString(id) {
		return nil
	}
	name := id + ".db"
	var found []string
	seen := map[string]bool{}
	add := func(path string) {
		real, err := filepath.EvalSymlinks(path)
		if err != nil {
			real = path
		}
		if !seen[real] {
			seen[real] = true
			found = append(found, path)
		}
	}
	// Where agy and its IDE keep them, before looking everywhere else.
	for _, root := range roots {
		for _, path := range []string{filepath.Join(root, "conversations", name), filepath.Join(root, name)} {
			if info, err := os.Stat(path); err == nil && info.Mode().IsRegular() {
				add(path)
			}
		}
	}
	if len(found) > 0 {
		return found
	}
	for _, root := range roots {
		_ = filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
			if err != nil {
				return nil
			}
			if entry.IsDir() {
				if path != root && antigravitySkipDirs[entry.Name()] {
					return filepath.SkipDir
				}
				return nil
			}
			if entry.Name() == name {
				add(path)
			}
			return nil
		})
	}
	return found
}

var agyConversationID = regexp.MustCompile(`^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$`)

// agentmanRunFolder is the folder an Agentman run gives agy to work in, as a
// conversation records it: a temporary folder named agentman-sub-<digits>.
var agentmanRunFolder = regexp.MustCompile(`file:///[^\x00-\x20]*/agentman-sub-[0-9]+([^0-9/]|$)`)

// AgentmanAntigravityRun is a conversation one of Agentman's own runs left.
type AgentmanAntigravityRun struct {
	ID       string
	Modified time.Time
}

// AgentmanAntigravityRuns are the conversations Agentman's own runs left in
// agy's history: those that worked in a folder Agentman made for the run. No
// conversation of the user's works in one.
func (s *Scanner) AgentmanAntigravityRuns(ctx context.Context) ([]AgentmanAntigravityRun, error) {
	var runs []AgentmanAntigravityRun
	seen := map[string]bool{}
	for _, root := range s.antigravityRoots {
		err := filepath.WalkDir(root, func(path string, entry fs.DirEntry, err error) error {
			if err != nil {
				return nil
			}
			if ctx.Err() != nil {
				return ctx.Err()
			}
			if entry.IsDir() {
				if path != root && antigravitySkipDirs[entry.Name()] {
					return filepath.SkipDir
				}
				return nil
			}
			id := strings.TrimSuffix(entry.Name(), ".db")
			if id == entry.Name() || seen[id] || !agyConversationID.MatchString(id) {
				return nil
			}
			if !isAgentmanRun(ctx, path) {
				return nil
			}
			info, err := entry.Info()
			if err != nil {
				return nil
			}
			seen[id] = true
			runs = append(runs, AgentmanAntigravityRun{ID: id, Modified: info.ModTime()})
			return nil
		})
		if err != nil {
			return nil, err
		}
	}
	return runs, nil
}

// isAgentmanRun is whether the conversation's own record of where it worked
// names a folder Agentman made for a run.
func isAgentmanRun(ctx context.Context, path string) bool {
	ctx, cancel := context.WithTimeout(ctx, antigravityQueryTimeout)
	defer cancel()
	db, err := openReadOnlySQLite(path)
	if err != nil {
		return false
	}
	defer db.Close()
	rows, err := db.QueryContext(ctx, `select data from trajectory_metadata_blob where data is not null`)
	if err != nil {
		return false
	}
	defer rows.Close()
	for rows.Next() {
		var data []byte
		if rows.Scan(&data) == nil && agentmanRunFolder.Match(data) {
			return true
		}
	}
	return false
}
