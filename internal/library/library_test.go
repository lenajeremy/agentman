package library

import (
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
)

var start = time.Now().Add(-time.Hour).Truncate(time.Millisecond)

func at(minutes int) time.Time { return start.Add(time.Duration(minutes) * time.Minute) }

// running is a session at work in a project, listed under id.
func running(key, id, project string, active time.Time) Running {
	return Running{
		Key: key, Project: project, Keep: true,
		Session: protocol.Session{
			ID: id, Kind: protocol.KindClaude, NativeID: key[len("claude:"):], Name: "the work", Cwd: project,
			State: protocol.StateBusy, Inject: protocol.InjectTmux, LastActivityAt: active.UnixMilli(),
		},
	}
}

func openAt(t *testing.T, path string) *Store {
	t.Helper()
	store, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	return store
}

func observe(t *testing.T, s *Store, now time.Time, sessions ...Running) (bool, []Move) {
	t.Helper()
	changed, moves, err := s.Observe(sessions, now)
	if err != nil {
		t.Fatal(err)
	}
	return changed, moves
}

// crash is the daemon going away without a word, as when the power goes.
func crash(t *testing.T, s *Store) {
	t.Helper()
	if err := s.db.Close(); err != nil {
		t.Fatal(err)
	}
}

func TestARestartPausesWhatWasOpen(t *testing.T) {
	path := filepath.Join(t.TempDir(), "library.db")
	s := openAt(t, path)
	one := running("claude:1", "claude:1", "/work/app", at(0))
	two := running("claude:2", "claude:2", "/work/site", at(1))
	if changed, _ := observe(t, s, at(1), one, two); !changed {
		t.Fatal("two new sessions changed nothing")
	}
	if changed, _ := observe(t, s, at(2), one, two); changed {
		t.Fatal("the same sessions again are news")
	}
	// The user closes one well before the restart.
	if changed, _ := observe(t, s, at(3), one); !changed {
		t.Fatal("a session closing is no news")
	}
	observe(t, s, at(30), one)
	crash(t, s)

	s = openAt(t, path)
	defer s.Close()
	resting := s.Resting()
	if len(resting) != 2 {
		t.Fatalf("%d sessions after the restart, want both", len(resting))
	}
	if !resting[0].Open || resting[0].Session.ID != "claude:1" {
		t.Errorf("the one that was open is %+v, want it paused and first", resting[0])
	}
	if resting[1].Open || resting[1].Session.ID != "claude:2" || resting[1].ClosedAt != at(3).UnixMilli() {
		t.Errorf("the one the user closed is %+v, want it closed", resting[1])
	}
	session := resting[0].Session
	if session.State != protocol.StateEnded || session.Inject != protocol.InjectNone || session.Name != "the work" {
		t.Errorf("a paused session reads as %+v, want one that isn't running", session)
	}
	if projects := s.Projects(); len(projects) != 2 || projects[0].ID != "/work/site" || projects[1].ID != "/work/app" {
		t.Errorf("projects after the restart are %+v", projects)
	}

	// Brought back, it is neither paused nor closed.
	if changed, _ := observe(t, s, at(31), one); !changed {
		t.Error("a session coming back is no news")
	}
	if resting := s.Resting(); len(resting) != 1 || resting[0].Session.ID != "claude:2" {
		t.Errorf("still resting with one running again: %+v", resting)
	}
}

// A computer shutting down quits the terminals first, and the daemon is
// still there to see them go.
func TestSessionsClosedByAShutdownArePaused(t *testing.T) {
	path := filepath.Join(t.TempDir(), "library.db")
	s := openAt(t, path)
	now := time.Now()
	old := running("claude:old", "claude:old", "/work/app", now.Add(-time.Hour))
	cut := running("claude:cut", "claude:cut", "/work/app", now.Add(-time.Minute))
	ended := running("claude:ended", "claude:ended", "/work/app", now.Add(-time.Minute))
	observe(t, s, now.Add(-20*time.Minute), old, cut, ended)
	observe(t, s, now.Add(-10*time.Minute), cut, ended)
	if err := s.End("claude:ended"); err != nil {
		t.Fatal(err)
	}
	observe(t, s, now.Add(-5*time.Second))
	if err := s.Close(); err != nil {
		t.Fatal(err)
	}

	// Still so after a second restart: what was decided is written down.
	for restart := 0; restart < 2; restart++ {
		s = openAt(t, path)
		open := map[string]bool{}
		for _, e := range s.Resting() {
			open[e.Session.ID] = e.Open
		}
		if len(open) != 3 || !open["claude:cut"] || open["claude:old"] || open["claude:ended"] {
			t.Fatalf("paused after restart %d: %v; want only the one the shutdown closed", restart, open)
		}
		if _, err := s.db.Exec(`UPDATE meta SET value = ? WHERE key = 'alive'`, now.Add(time.Hour).UnixMilli()); err != nil {
			t.Fatal(err)
		}
		crash(t, s)
	}
}

// Codex and Antigravity list a session in a pane under the pane's name, and
// a pane is gone after a restart.
func TestAConversationListedUnderAnotherIDIsMoved(t *testing.T) {
	path := filepath.Join(t.TempDir(), "library.db")
	s := openAt(t, path)
	if _, moves := observe(t, s, at(0), running("claude:1", "claude:tmux-a", "/work/app", at(0))); len(moves) != 0 {
		t.Fatalf("a new session moved: %v", moves)
	}
	crash(t, s)

	s = openAt(t, path)
	defer s.Close()
	if _, moves := observe(t, s, at(1)); len(moves) != 1 || moves[0] != (Move{From: "claude:tmux-a", To: "claude:1"}) {
		t.Fatalf("moves on going to rest are %v", moves)
	}
	if _, moves := observe(t, s, at(2)); len(moves) != 0 {
		t.Fatalf("moved again at rest: %v", moves)
	}
	if _, moves := observe(t, s, at(3), running("claude:1", "claude:tmux-b", "/work/app", at(3))); len(moves) != 1 || moves[0] != (Move{From: "claude:1", To: "claude:tmux-b"}) {
		t.Fatalf("moves on coming back are %v", moves)
	}
}

func TestARemovedProjectStaysAwayUntilUsedAgain(t *testing.T) {
	path := filepath.Join(t.TempDir(), "library.db")
	s := openAt(t, path)
	defer s.Close()
	work := running("claude:1", "claude:1", "/work/app", at(0))
	observe(t, s, at(0), work)
	observe(t, s, at(1))
	if err := s.RemoveProject("/work/app", at(2)); err != nil {
		t.Fatal(err)
	}
	if len(s.Projects()) != 0 || len(s.Resting()) != 0 {
		t.Fatalf("left after removing: %+v, %+v", s.Projects(), s.Resting())
	}
	if added, err := s.AddPast("/work/app", []Running{work}); err != nil || added {
		t.Fatalf("its past came back by itself: %v, %v", added, err)
	}
	// Listed again without doing anything, as an idle agent is.
	observe(t, s, at(3), work)
	if len(s.Projects()) != 0 {
		t.Fatal("an idle session brought the project back")
	}
	observe(t, s, at(4), running("claude:1", "claude:1", "/work/app", at(4)))
	if projects := s.Projects(); len(projects) != 1 || projects[0].RemovedAt != 0 {
		t.Fatalf("after working there again: %+v", projects)
	}
}

func TestSeedingHappensOnceAndKeepsWhatIsThere(t *testing.T) {
	path := filepath.Join(t.TempDir(), "library.db")
	s := openAt(t, path)
	if s.Seeded() {
		t.Fatal("a new library is already seeded")
	}
	observe(t, s, at(5), running("claude:1", "claude:1", "/work/app", at(5)))
	if err := s.Seed([]Project{{ID: "/work/app", UsedAt: at(1).UnixMilli()}, {ID: "/work/site", UsedAt: at(2).UnixMilli()}}); err != nil {
		t.Fatal(err)
	}
	crash(t, s)
	s = openAt(t, path)
	defer s.Close()
	if !s.Seeded() {
		t.Fatal("seeding isn't remembered")
	}
	if err := s.Seed([]Project{{ID: "/work/late", UsedAt: at(3).UnixMilli()}}); err != nil {
		t.Fatal(err)
	}
	projects := s.Projects()
	if len(projects) != 2 || projects[0].ID != "/work/app" || projects[0].UsedAt != at(5).UnixMilli() {
		t.Fatalf("seeded projects are %+v", projects)
	}
}

func TestPastSessionsFillInWithoutTouchingKnownOnes(t *testing.T) {
	s := openAt(t, filepath.Join(t.TempDir(), "library.db"))
	defer s.Close()
	live := running("claude:live", "claude:live", "/work/app", at(0))
	observe(t, s, at(0), live)
	past := []Running{live}
	for i := 0; i < keepClosed+5; i++ {
		past = append(past, running("claude:p"+string(rune('a'+i)), "claude:p"+string(rune('a'+i)), "/work/app", at(-i)))
	}
	if added, err := s.AddPast("/work/app", past); err != nil || !added {
		t.Fatalf("added %v, %v", added, err)
	}
	resting := s.Resting()
	if len(resting) != keepClosed {
		t.Fatalf("%d closed sessions are kept, want %d", len(resting), keepClosed)
	}
	if resting[0].Session.ID != "claude:pa" || resting[0].Open || resting[0].ClosedAt == 0 {
		t.Fatalf("the newest is %+v", resting[0])
	}
	if e, _ := s.Session("claude:live"); !e.Open {
		t.Fatal("the running session was taken for a past one")
	}
}

func TestTheUsersNameIsNotKeptAsTheAgents(t *testing.T) {
	s := openAt(t, filepath.Join(t.TempDir(), "library.db"))
	defer s.Close()
	named := running("claude:1", "claude:1", "/work/app", at(0))
	named.Session.Name, named.Session.OriginalName = "Mine", "the agent's"
	observe(t, s, at(0), named)
	if e, _ := s.Session("claude:1"); e.Session.Name != "the agent's" || e.Session.OriginalName != "" {
		t.Fatalf("kept under %q (%q)", e.Session.Name, e.Session.OriginalName)
	}
}

// An agent at work moves its last activity on at every step, and the sweep
// is every second.
func TestWorkIsNotWrittenAtEverySweep(t *testing.T) {
	s := openAt(t, filepath.Join(t.TempDir(), "library.db"))
	defer s.Close()
	observe(t, s, start, running("claude:1", "claude:1", "/work/app", start))
	var before, after int64
	count := func(into *int64) {
		if err := s.db.QueryRow(`SELECT total_changes()`).Scan(into); err != nil {
			t.Fatal(err)
		}
	}
	count(&before)
	for second := 1; second <= 120; second++ {
		now := start.Add(time.Duration(second) * time.Second)
		observe(t, s, now, running("claude:1", "claude:1", "/work/app", now))
	}
	count(&after)
	// Two minutes: the session and its project each twice, and the note that
	// the daemon is running four times.
	if after-before > 8 {
		t.Fatalf("%d writes in two minutes of work", after-before)
	}
}

func TestAnUnreadableFileIsSetAside(t *testing.T) {
	dir := t.TempDir()
	path := filepath.Join(dir, "library.db")
	if err := os.WriteFile(path, []byte("not a database, but maybe someone's data"), 0o600); err != nil {
		t.Fatal(err)
	}
	s := openAt(t, path)
	defer s.Close()
	observe(t, s, at(0), running("claude:1", "claude:1", "/work/app", at(0)))
	if aside, _ := filepath.Glob(path + ".unreadable-*"); len(aside) != 1 {
		t.Fatalf("set aside: %v", aside)
	}
}

func TestANewerAgentmansLibraryIsLeftAlone(t *testing.T) {
	path := filepath.Join(t.TempDir(), "library.db")
	s := openAt(t, path)
	if _, err := s.db.Exec(`PRAGMA user_version = 99`); err != nil {
		t.Fatal(err)
	}
	crash(t, s)
	if _, err := Open(path); err == nil {
		t.Fatal("opened a library from a newer Agentman")
	}
	if aside, _ := filepath.Glob(path + ".unreadable-*"); len(aside) != 0 {
		t.Fatalf("set aside: %v", aside)
	}
}

// A project first seen, or seen again after the user took it off, is told
// once, so it can be put in the space the user is in.
func TestNewProjectsAreToldOnce(t *testing.T) {
	s := openAt(t, filepath.Join(t.TempDir(), "library.db"))
	defer s.Close()
	observe(t, s, at(0), running("claude:1", "claude:1", "/work/app", at(0)))
	if added := s.TakeAdded(); len(added) != 1 || added[0] != "/work/app" {
		t.Fatalf("first seen: %v", added)
	}
	observe(t, s, at(30), running("claude:1", "claude:1", "/work/app", at(30)))
	if added := s.TakeAdded(); len(added) != 0 {
		t.Fatalf("seen again: %v", added)
	}
	if err := s.RemoveProject("/work/app", at(31)); err != nil {
		t.Fatal(err)
	}
	observe(t, s, at(32), running("claude:1", "claude:1", "/work/app", at(32)))
	if added := s.TakeAdded(); len(added) != 1 {
		t.Fatalf("used again after being taken off: %v", added)
	}
}
