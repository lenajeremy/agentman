// Package library keeps the projects agents have worked in and the sessions
// that ran there, in a small SQLite file, so a restart loses neither.
//
// What runs is known by looking: a process, a lock file, a pane. All of that
// goes when the computer restarts, and the sidebar, drawn from it, went
// empty. The conversations were never lost, only which of them were open and
// which projects they were in. That is what is kept here.
//
// A session is open until it is seen to close. One still open that nothing is
// running was cut off, by a restart or by the daemon stopping, and is paused.
package library

import (
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"sort"
	"sync"
	"time"

	_ "modernc.org/sqlite"

	"github.com/lenajeremy/agentman/internal/protocol"
)

const (
	// shutdownGrace is how long before the daemon stopped a session may have
	// closed and still count as cut off: a computer shutting down quits its
	// terminals first, and the daemon, still running, sees them close.
	shutdownGrace = 2 * time.Minute
	// saveEvery bounds how often an agent at work is written down: each of
	// its steps moves its last activity on.
	saveEvery = time.Minute
	// aliveEvery is how often the store notes that the daemon is running.
	aliveEvery = 30 * time.Second
	// keepClosed is how many closed sessions are kept for one project. The
	// rest are in the agents' own histories.
	keepClosed = 20
	// pausedFor is how long a session waits, paused, for the user to come
	// back to it; after that it is one that closed.
	pausedFor = 30 * 24 * time.Hour
)

// Entry is one session the library knows.
type Entry struct {
	// Session is as it was last seen, under its conversation's own id.
	Session protocol.Session
	Project string
	// ListedAs is the id it is listed under: its pane's while it runs in one
	// (Codex, Antigravity), its conversation's otherwise.
	ListedAs string
	// Open until it is seen to close. Open and not running is paused.
	Open bool
	// Ended is set when the user ended it in an app.
	Ended bool
	// Seen is set once it was seen running, rather than read from history.
	Seen     bool
	ClosedAt int64
}

// Project is one project.
type Project struct {
	ID     string
	UsedAt int64
	// RemovedAt is when the user took it off, until an agent works there
	// again; 0 while it is shown.
	RemovedAt int64
}

// Running is a session seen running, with where it belongs.
type Running struct {
	// Key is the conversation's own id, the same wherever it runs.
	Key     string
	Session protocol.Session
	Project string
	// Keep says the project is one to save; a temporary folder isn't.
	Keep bool
}

// Move is a conversation listed under another id than before: it was opened
// in a pane, or left one. What the user chose for it goes along.
type Move struct{ From, To string }

// Store is the library, held in memory and written through to its file.
type Store struct {
	mu       sync.Mutex
	db       *sql.DB
	projects map[string]Project
	entries  map[string]Entry
	// live is the sessions running as last observed.
	live map[string]bool
	// saved is each session's last activity as written down.
	saved  map[string]int64
	seeded bool
	alive  time.Time
	// added is the projects first seen, or seen again after being taken
	// off, since TakeAdded was last asked.
	added []string
}

// migrations bring a file from each version to the next. This is the user's
// own data, so unlike the search index it is never started afresh.
var migrations = []string{
	`CREATE TABLE projects (
		id TEXT PRIMARY KEY,
		used_at INTEGER NOT NULL,
		removed_at INTEGER NOT NULL DEFAULT 0
	);
	CREATE TABLE sessions (
		key TEXT PRIMARY KEY,
		project TEXT NOT NULL,
		session TEXT NOT NULL,
		listed_as TEXT NOT NULL,
		open INTEGER NOT NULL,
		ended INTEGER NOT NULL DEFAULT 0,
		seen INTEGER NOT NULL DEFAULT 0,
		closed_at INTEGER NOT NULL DEFAULT 0
	);
	CREATE TABLE meta (key TEXT PRIMARY KEY, value INTEGER NOT NULL);`,
}

// Open reads the library at path, creating it. A file that can't be read is
// set aside, never deleted, and a new one started.
func Open(path string) (*Store, error) {
	store, err := open(path)
	if err == nil {
		return store, nil
	}
	if _, statErr := os.Stat(path); statErr != nil || errors.Is(err, errNewer) {
		return nil, err
	}
	aside := fmt.Sprintf("%s.unreadable-%d", path, time.Now().Unix())
	if renameErr := os.Rename(path, aside); renameErr != nil {
		return nil, err
	}
	for _, suffix := range []string{"-wal", "-shm"} {
		_ = os.Rename(path+suffix, aside+suffix)
	}
	return open(path)
}

// errNewer is a library written by a newer Agentman: left alone.
var errNewer = errors.New("library: written by a newer Agentman")

func open(path string) (*Store, error) {
	db, err := sql.Open("sqlite", "file:"+path+
		"?_pragma=journal_mode(WAL)&_pragma=synchronous(NORMAL)&_pragma=busy_timeout(5000)")
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	s := &Store{
		db: db, projects: map[string]Project{}, entries: map[string]Entry{},
		live: map[string]bool{}, saved: map[string]int64{},
	}
	if err := errors.Join(s.migrate(), s.load()); err != nil {
		db.Close()
		return nil, fmt.Errorf("library: %w", err)
	}
	_ = os.Chmod(path, 0o600)
	return s, nil
}

func (s *Store) migrate() error {
	var version int
	if err := s.db.QueryRow(`PRAGMA user_version`).Scan(&version); err != nil {
		return err
	}
	if version > len(migrations) {
		return errNewer
	}
	for ; version < len(migrations); version++ {
		tx, err := s.db.Begin()
		if err != nil {
			return err
		}
		if _, err := tx.Exec(migrations[version]); err != nil {
			tx.Rollback()
			return err
		}
		if _, err := tx.Exec(fmt.Sprintf(`PRAGMA user_version = %d`, version+1)); err != nil {
			tx.Rollback()
			return err
		}
		if err := tx.Commit(); err != nil {
			return err
		}
	}
	return nil
}

func (s *Store) load() error {
	meta := map[string]int64{}
	rows, err := s.db.Query(`SELECT key, value FROM meta`)
	if err != nil {
		return err
	}
	for rows.Next() {
		var key string
		var value int64
		if err := rows.Scan(&key, &value); err != nil {
			rows.Close()
			return err
		}
		meta[key] = value
	}
	if err := errors.Join(rows.Err(), rows.Close()); err != nil {
		return err
	}
	s.seeded = meta["seeded"] != 0

	if rows, err = s.db.Query(`SELECT id, used_at, removed_at FROM projects`); err != nil {
		return err
	}
	for rows.Next() {
		var p Project
		if err := rows.Scan(&p.ID, &p.UsedAt, &p.RemovedAt); err != nil {
			rows.Close()
			return err
		}
		s.projects[p.ID] = p
	}
	if err := errors.Join(rows.Err(), rows.Close()); err != nil {
		return err
	}

	if rows, err = s.db.Query(`SELECT key, project, session, listed_as, open, ended, seen, closed_at FROM sessions`); err != nil {
		return err
	}
	cutOff := meta["alive"] - shutdownGrace.Milliseconds()
	forgotten := time.Now().Add(-pausedFor).UnixMilli()
	changed := map[string]bool{}
	for rows.Next() {
		var key, blob string
		var e Entry
		if err := rows.Scan(&key, &e.Project, &blob, &e.ListedAs, &e.Open, &e.Ended, &e.Seen, &e.ClosedAt); err != nil {
			rows.Close()
			return err
		}
		if json.Unmarshal([]byte(blob), &e.Session) != nil {
			continue
		}
		// Closed as the daemon was about to stop: the computer was shutting
		// down, not the user closing it.
		if !e.Open && !e.Ended && e.Seen && meta["alive"] > 0 && e.ClosedAt >= cutOff {
			e.Open, e.ClosedAt = true, 0
			changed[key] = true
		}
		if e.Open && e.Session.LastActivityAt < forgotten {
			e.Open, e.ClosedAt = false, e.Session.LastActivityAt
			changed[key] = true
		}
		s.entries[key] = e
		s.saved[key] = e.Session.LastActivityAt
	}
	failed := []error{rows.Err(), rows.Close()}
	for key := range changed {
		failed = append(failed, s.saveEntry(key, s.entries[key]))
	}
	return errors.Join(failed...)
}

// Close notes when the daemon stopped and closes the file.
func (s *Store) Close() error {
	s.mu.Lock()
	defer s.mu.Unlock()
	return errors.Join(s.setMeta("alive", time.Now().UnixMilli()), s.db.Close())
}

func (s *Store) setMeta(key string, value int64) error {
	_, err := s.db.Exec(`INSERT INTO meta (key, value) VALUES (?, ?)
		ON CONFLICT (key) DO UPDATE SET value = excluded.value`, key, value)
	return err
}

func (s *Store) saveProject(p Project) error {
	s.projects[p.ID] = p
	_, err := s.db.Exec(`INSERT INTO projects (id, used_at, removed_at) VALUES (?, ?, ?)
		ON CONFLICT (id) DO UPDATE SET used_at = excluded.used_at, removed_at = excluded.removed_at`,
		p.ID, p.UsedAt, p.RemovedAt)
	return err
}

func (s *Store) saveEntry(key string, e Entry) error {
	s.entries[key] = e
	blob, err := json.Marshal(e.Session)
	if err != nil {
		return err
	}
	if _, err := s.db.Exec(`INSERT INTO sessions (key, project, session, listed_as, open, ended, seen, closed_at)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?)
		ON CONFLICT (key) DO UPDATE SET project = excluded.project, session = excluded.session,
			listed_as = excluded.listed_as, open = excluded.open, ended = excluded.ended, seen = excluded.seen, closed_at = excluded.closed_at`,
		key, e.Project, string(blob), e.ListedAs, e.Open, e.Ended, e.Seen, e.ClosedAt); err != nil {
		return err
	}
	s.saved[key] = e.Session.LastActivityAt
	return nil
}

// Observe takes in every session running now. It reports whether what the
// library shows has changed (a session closed or came back, a project is
// new), and the conversations now listed under another id.
func (s *Store) Observe(running []Running, now time.Time) (bool, []Move, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	var failed []error
	var moves []Move
	changed := false
	live := make(map[string]bool, len(running))
	for _, r := range running {
		if live[r.Key] {
			continue // one conversation, listed twice
		}
		live[r.Key] = true
		before, known := s.entries[r.Key]
		next := Entry{
			Session: asEnded(r.Session, r.Key), Project: r.Project,
			ListedAs: r.Session.ID, Open: true, Seen: true,
		}
		moved := known && before.ListedAs != next.ListedAs
		if moved {
			moves = append(moves, Move{From: before.ListedAs, To: next.ListedAs})
		}
		back := !known || !before.Open || !s.live[r.Key]
		if back {
			changed = true
		} else {
			next.Ended = before.Ended
		}
		if back || moved || before.Project != next.Project ||
			before.Session.Name != next.Session.Name || before.Session.Cwd != next.Session.Cwd ||
			next.Session.LastActivityAt-s.saved[r.Key] >= saveEvery.Milliseconds() {
			failed = append(failed, s.saveEntry(r.Key, next))
		} else {
			s.entries[r.Key] = next
		}
		if r.Keep {
			added, err := s.use(r.Project, r.Session.LastActivityAt)
			changed = changed || added
			failed = append(failed, err)
		}
	}
	closed := map[string]bool{}
	for key, e := range s.entries {
		if live[key] {
			continue
		}
		moved, stopped := e.ListedAs != key, s.live[key]
		if !moved && !stopped {
			continue
		}
		if moved {
			moves = append(moves, Move{From: e.ListedAs, To: key})
			e.ListedAs = key
		}
		if stopped {
			changed = true
			e.Open, e.ClosedAt = false, now.UnixMilli()
			closed[e.Project] = true
		}
		failed = append(failed, s.saveEntry(key, e))
	}
	s.live = live
	for project := range closed {
		failed = append(failed, s.prune(project))
	}
	if now.Sub(s.alive) >= aliveEvery {
		s.alive = now
		failed = append(failed, s.setMeta("alive", now.UnixMilli()))
	}
	return changed, moves, errors.Join(failed...)
}

// use notes work in a project at a time, adding it when it is new, or when
// the work is since the user took it off. It reports whether it was added.
func (s *Store) use(id string, at int64) (bool, error) {
	p, known := s.projects[id]
	if known && p.RemovedAt != 0 && at <= p.RemovedAt {
		return false, nil
	}
	added := !known || p.RemovedAt != 0
	if !added && at-p.UsedAt < saveEvery.Milliseconds() {
		return false, nil
	}
	if added {
		s.added = append(s.added, id)
	}
	return added, s.saveProject(Project{ID: id, UsedAt: max(at, p.UsedAt)})
}

// TakeAdded is the projects added since it was last asked: first seen, or
// seen again after the user took them off.
func (s *Store) TakeAdded() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	added := s.added
	s.added = nil
	return added
}

// prune lets go of a project's oldest closed sessions past keepClosed.
func (s *Store) prune(project string) error {
	var closed []string
	for key, e := range s.entries {
		if e.Project == project && !e.Open {
			closed = append(closed, key)
		}
	}
	if len(closed) <= keepClosed {
		return nil
	}
	sort.Slice(closed, func(i, j int) bool {
		return s.entries[closed[i]].Session.LastActivityAt > s.entries[closed[j]].Session.LastActivityAt
	})
	var failed []error
	for _, key := range closed[keepClosed:] {
		delete(s.entries, key)
		delete(s.saved, key)
		_, err := s.db.Exec(`DELETE FROM sessions WHERE key = ?`, key)
		failed = append(failed, err)
	}
	return errors.Join(failed...)
}

// End notes that the user ended a session in an app, so that it closing a
// moment later is never taken for the computer shutting down.
func (s *Store) End(key string) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	e, ok := s.entries[key]
	if !ok {
		return nil
	}
	e.Ended = true
	if !s.live[key] {
		e.Open, e.ClosedAt = false, time.Now().UnixMilli()
	}
	return s.saveEntry(key, e)
}

// RemoveProject takes a project off, with the sessions in it, until an agent
// next works there.
func (s *Store) RemoveProject(id string, now time.Time) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	p, ok := s.projects[id]
	if !ok {
		p = Project{ID: id}
	}
	p.RemovedAt = now.UnixMilli()
	failed := []error{s.saveProject(p)}
	for key, e := range s.entries {
		if e.Project == id && !s.live[key] {
			delete(s.entries, key)
			delete(s.saved, key)
			_, err := s.db.Exec(`DELETE FROM sessions WHERE key = ?`, key)
			failed = append(failed, err)
		}
	}
	return errors.Join(failed...)
}

// Seeded reports whether the projects from before the library were added.
func (s *Store) Seeded() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.seeded
}

// Seed adds the projects agents worked in before there was a library, once.
func (s *Store) Seed(projects []Project) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.seeded {
		return nil
	}
	var failed []error
	for _, p := range projects {
		_, err := s.use(p.ID, p.UsedAt)
		failed = append(failed, err)
	}
	if err := errors.Join(append(failed, s.setMeta("seeded", 1))...); err != nil {
		return err
	}
	s.seeded = true
	return nil
}

// AddPast adds sessions an agent's own history has for a project: those from
// before the library, or that ran while the daemon didn't. It reports whether
// any was new.
func (s *Store) AddPast(project string, past []Running) (bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if p, ok := s.projects[project]; !ok || p.RemovedAt != 0 {
		return false, nil
	}
	var failed []error
	changed := false
	for _, r := range past {
		if s.live[r.Key] {
			continue
		}
		if _, known := s.entries[r.Key]; known {
			continue
		}
		changed = true
		failed = append(failed, s.saveEntry(r.Key, Entry{
			Session: asEnded(r.Session, r.Key), Project: project, ListedAs: r.Key, ClosedAt: r.Session.LastActivityAt,
		}))
	}
	return changed, errors.Join(append(failed, s.prune(project))...)
}

// SavedIn is the project a conversation was last saved under, or "".
func (s *Store) SavedIn(key string) string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.entries[key].Project
}

// Projects is the projects shown, the last used first.
func (s *Store) Projects() []Project {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]Project, 0, len(s.projects))
	for _, p := range s.projects {
		if p.RemovedAt == 0 {
			out = append(out, p)
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].UsedAt != out[j].UsedAt {
			return out[i].UsedAt > out[j].UsedAt
		}
		return out[i].ID < out[j].ID
	})
	return out
}

// Resting is the sessions that aren't running, the paused ones first, then
// those last at work.
func (s *Store) Resting() []Entry {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]Entry, 0, len(s.entries))
	for key, e := range s.entries {
		if !s.live[key] {
			out = append(out, e)
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].Open != out[j].Open {
			return out[i].Open
		}
		if a, b := out[i].Session.LastActivityAt, out[j].Session.LastActivityAt; a != b {
			return a > b
		}
		return out[i].Session.ID < out[j].Session.ID
	})
	return out
}

// Session is one the library knows, running or not.
func (s *Store) Session(key string) (Entry, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	e, ok := s.entries[key]
	return e, ok
}

// asEnded is a session as it reads once it isn't running: under its
// conversation's id, under the agent's own name for it (the user's is kept
// elsewhere and put back when it is shown), and without what only a running
// agent has.
func asEnded(session protocol.Session, key string) protocol.Session {
	name := session.Name
	if session.OriginalName != "" {
		name = session.OriginalName
	}
	return protocol.Session{
		ID: key, Kind: session.Kind, NativeID: session.NativeID, Name: name, Cwd: session.Cwd,
		State: protocol.StateEnded, Inject: protocol.InjectNone,
		StartedAt: session.StartedAt, LastActivityAt: session.LastActivityAt,
		Model: session.Model, FolderIcon: session.FolderIcon, Project: session.Project,
	}
}
