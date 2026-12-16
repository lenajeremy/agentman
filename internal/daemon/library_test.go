package daemon

import (
	"context"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/lenajeremy/agentman/internal/library"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

// deskSource is an agent whose sessions a test starts, stops and reads.
type deskSource struct {
	streamingSource
	kind protocol.Kind

	mu      sync.Mutex
	running []protocol.Session
	past    []protocol.Session
	told    []string
}

func (s *deskSource) Kind() protocol.Kind { return s.kind }

func (s *deskSource) Discover(context.Context) ([]protocol.Session, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]protocol.Session{}, s.running...), nil
}

func (s *deskSource) run(sessions ...protocol.Session) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.running = sessions
}

func (s *deskSource) Inject(_ context.Context, id, text string) (protocol.InjectMode, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.told = append(s.told, id+"|"+text)
	return protocol.InjectTmux, nil
}

func (s *deskSource) Past(_ context.Context, dir string, _ int) ([]protocol.Session, error) {
	var found []protocol.Session
	for _, session := range s.past {
		if session.Cwd == dir || strings.HasPrefix(session.Cwd, dir+"/") {
			found = append(found, session)
		}
	}
	return found, nil
}

func (s *deskSource) Directories(context.Context) ([]protocol.Folder, error) {
	byPath := map[string]*protocol.Folder{}
	for _, session := range s.past {
		folder := byPath[session.Cwd]
		if folder == nil {
			folder = &protocol.Folder{Path: session.Cwd}
			byPath[session.Cwd] = folder
		}
		folder.Agents++
		folder.LastActivityAt = max(folder.LastActivityAt, session.LastActivityAt)
	}
	var folders []protocol.Folder
	for _, folder := range byPath {
		folders = append(folders, *folder)
	}
	return folders, nil
}

// desk is a daemon over one config folder, which a test restarts.
type desk struct {
	t     *testing.T
	home  string
	files string
	agent *deskSource
	d     *Daemon
	store *library.Store
	told  []protocol.Library
	moved []library.Move
	hide  map[string]bool
}

func newDesk(t *testing.T, kind protocol.Kind) *desk {
	t.Helper()
	home, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Setenv("HOME", home)
	k := &desk{t: t, home: home, files: t.TempDir(), hide: map[string]bool{}}
	k.agent = &deskSource{kind: kind}
	k.start()
	t.Cleanup(func() { k.store.Close() })
	return k
}

// start is the daemon starting; restart, the computer doing so.
func (k *desk) start() {
	k.t.Helper()
	store, err := library.Open(filepath.Join(k.files, "library.db"))
	if err != nil {
		k.t.Fatal(err)
	}
	registry := source.NewRegistry()
	registry.Add(k.agent)
	k.store, k.d = store, New(registry, &recordingSink{})
	k.d.SetNamesFile(filepath.Join(k.files, "names.json"))
	k.d.SetLinksFile(filepath.Join(k.files, "links.json"))
	k.d.SetAlertsFile(filepath.Join(k.files, "alerts.json"))
	k.d.SetLibrary(store, LibraryHooks{
		Changed: func(current protocol.Library) { k.told = append(k.told, current) },
		Moved:   func(from, to string) { k.moved = append(k.moved, library.Move{From: from, To: to}) },
		Hidden:  func(project string) bool { return k.hide[project] },
	})
	k.d.library.settles = 0 // one sweep is enough, but where a test says
	k.d.refresh(context.Background(), true)
}

func (k *desk) restart() {
	k.t.Helper()
	k.agent.run()
	if err := k.store.Close(); err != nil {
		k.t.Fatal(err)
	}
	k.told = nil
	k.start()
}

func (k *desk) sweep() { k.d.refresh(context.Background(), false) }

func (k *desk) ask(req protocol.Request) protocol.Event {
	return k.d.HandleFrom(context.Background(), "mac", req)
}

// folder makes a folder in the home folder, a repository if git.
func (k *desk) folder(name string, git bool) string {
	k.t.Helper()
	dir := filepath.Join(k.home, name)
	if err := os.MkdirAll(dir, 0o755); err != nil {
		k.t.Fatal(err)
	}
	if git {
		if err := os.MkdirAll(filepath.Join(dir, ".git"), 0o755); err != nil {
			k.t.Fatal(err)
		}
	}
	return dir
}

func (k *desk) session(native, cwd string) protocol.Session {
	return protocol.Session{
		ID: string(k.agent.kind) + ":" + native, Kind: k.agent.kind, NativeID: native, Name: native, Cwd: cwd,
		State: protocol.StateIdle, Inject: protocol.InjectTmux, LastActivityAt: time.Now().UnixMilli(),
	}
}

func (k *desk) projects() []string {
	ids := []string{}
	for _, project := range k.d.Library().Projects {
		ids = append(ids, strings.TrimPrefix(project.ID, k.home+"/"))
	}
	return ids
}

func TestProjectsAndOpenSessionsSurviveARestart(t *testing.T) {
	k := newDesk(t, protocol.KindClaude)
	app := k.folder("work/app", true)
	inside := k.folder("work/app/api", false)
	notes := k.folder("notes", false)
	one, two := k.session("one", inside), k.session("two", notes)
	k.agent.run(one, two)
	k.sweep()
	if got := k.ask(protocol.Request{Type: protocol.ReqRenameSession, SessionID: one.ID, Text: "The billing work"}); got.Type != protocol.EvtSessionUpdate {
		t.Fatalf("rename: %+v", got)
	}
	k.sweep()
	if library := k.d.Library(); len(library.Sessions) != 0 {
		t.Fatalf("running sessions are listed as resting: %+v", library.Sessions)
	}

	k.restart()
	answer := k.ask(protocol.Request{Type: protocol.ReqLibrary})
	if answer.Type != protocol.EvtLibrary || answer.Library == nil {
		t.Fatalf("library: %+v", answer)
	}
	byID := map[string]protocol.SavedSession{}
	for _, saved := range answer.Library.Sessions {
		byID[saved.Session.ID] = saved
	}
	if len(byID) != 2 || len(answer.Library.Projects) != 2 {
		t.Fatalf("after the restart: %+v", answer.Library)
	}
	saved := byID[one.ID]
	if !saved.Paused || saved.Project != app || saved.Session.Name != "The billing work" ||
		saved.Session.OriginalName != "one" || saved.Session.State != protocol.StateEnded {
		t.Errorf("the open session came back as %+v", saved)
	}
	if byID[two.ID].Project != notes {
		t.Errorf("a folder in no repository is project %q", byID[two.ID].Project)
	}

	// Renamed while paused, which no list of running sessions shows.
	k.told = nil
	k.ask(protocol.Request{Type: protocol.ReqRenameSession, SessionID: one.ID, Text: "Billing"})
	if len(k.told) != 1 || k.d.Library().Sessions[0].Session.Name != "Billing" && k.d.Library().Sessions[1].Session.Name != "Billing" {
		t.Errorf("after renaming a paused session: %+v", k.told)
	}
}

func TestClosedSessionsStayInTheirProject(t *testing.T) {
	k := newDesk(t, protocol.KindClaude)
	app := k.folder("app", true)
	one, two := k.session("one", app), k.session("two", app)
	k.agent.run(one, two)
	k.sweep()
	k.told = nil
	k.agent.run(two)
	k.sweep()
	if len(k.told) != 1 || len(k.told[0].Sessions) != 1 || k.told[0].Sessions[0].Paused || k.told[0].Sessions[0].ClosedAt == 0 {
		t.Fatalf("the apps heard %+v", k.told)
	}
	k.sweep()
	if len(k.told) != 1 {
		t.Fatalf("told again with nothing new: %d times", len(k.told))
	}

	// Paused by a restart, then closed by the user: it joins the closed.
	k.restart()
	if got := k.ask(protocol.Request{Type: protocol.ReqEndSession, SessionID: two.ID}); got.Type != protocol.EvtSessionEnded {
		t.Fatalf("closing a paused session: %+v", got)
	}
	for _, saved := range k.d.Library().Sessions {
		if saved.Session.ID == two.ID && saved.Paused {
			t.Fatalf("still paused: %+v", saved)
		}
	}
}

func TestASessionThereForASecondIsNotSaved(t *testing.T) {
	k := newDesk(t, protocol.KindAntigravity)
	app := k.folder("app", true)
	open := k.session("open", app)
	k.agent.run(open)
	k.sweep()
	k.restart()
	k.d.library.settles = settlesAfter
	paused := func() map[string]bool {
		out := map[string]bool{}
		for _, saved := range k.d.Library().Sessions {
			out[saved.Session.NativeID] = saved.Paused
		}
		return out
	}

	// An agent starting opens the last conversation, then another's, each
	// for a moment, before its own.
	start := time.Now()
	at := func(after time.Duration, sessions ...protocol.Session) {
		current := map[string]protocol.Session{}
		for _, session := range sessions {
			current[session.ID] = session
		}
		k.d.keepLibrary(current, start.Add(after))
	}
	job, own := k.session("job", app), k.session("own", app)
	at(0, open, job)
	at(3*time.Second, own)
	if got := paused(); !reflect.DeepEqual(got, map[string]bool{"open": true}) {
		t.Fatalf("after a moment: %v, want the paused one still paused and no other", got)
	}
	// Gone and back, it starts again.
	at(5*time.Second, own, job)
	at(12*time.Second, own, job)
	if got := k.store.SavedIn("antigravity:own") + k.store.SavedIn("antigravity:job"); got != "" {
		t.Fatalf("saved too soon: %q", got)
	}
	at(13*time.Second, own, job)
	if k.store.SavedIn("antigravity:own") != app || k.store.SavedIn("antigravity:job") != "" {
		t.Fatal("the one there for ten seconds is saved, the other not yet")
	}
	at(14*time.Second, job)
	if got := paused(); !reflect.DeepEqual(got, map[string]bool{"open": true, "own": false}) {
		t.Fatalf("at the end: %v, want its own closed", got)
	}
}

func TestAnAgentThatMovesIntoASubfolderKeepsItsProject(t *testing.T) {
	k := newDesk(t, protocol.KindClaude)
	notes, ios, repo := k.folder("notes", false), k.folder("notes/ios", false), k.folder("notes/site", true)
	one := k.session("one", notes)
	k.agent.run(one)
	k.sweep()
	one.Cwd = ios
	k.agent.run(one)
	k.sweep()
	if got := k.projects(); !reflect.DeepEqual(got, []string{"notes"}) {
		t.Fatalf("projects = %v, want only the one it started in", got)
	}
	k.restart()
	if got := k.d.Library().Sessions; len(got) != 1 || !got[0].Paused || got[0].Project != notes || got[0].Session.Cwd != ios {
		t.Fatalf("paused: %+v", got)
	}

	// Into a repository, it is in that one; started in the subfolder, that
	// is its project.
	one.Cwd = repo
	k.agent.run(one, k.session("two", ios))
	k.sweep()
	got := map[string]bool{}
	for _, name := range k.projects() {
		got[name] = true
	}
	if want := map[string]bool{"notes": true, "notes/ios": true, "notes/site": true}; !reflect.DeepEqual(got, want) {
		t.Fatalf("projects = %v, want %v", got, want)
	}
}

func TestWhatIsNotAProjectOrASessionIsNotKept(t *testing.T) {
	k := newDesk(t, protocol.KindClaude)
	side := k.session("side", k.folder("app", true))
	if err := k.d.links.set(side.ID, "claude:main", protocol.RelationSide); err != nil {
		t.Fatal(err)
	}
	unnamed := k.session("tmux", k.folder("early", true))
	unnamed.ID, unnamed.NativeID = "claude:tmux-agentman-1", "agentman-1"
	k.agent.run(
		side, unnamed,
		k.session("home", k.home),
		k.session("library", k.folder("Library/Application Support/Thing", false)),
		k.session("hidden", k.folder(".openclaw/workspace", true)),
		k.session("temporary", t.TempDir()),
		k.session("job", k.folder("agentman-sub-12", false)),
		k.session("limits", k.folder("agentman-agy-limits-12", false)),
	)
	k.sweep()
	if got := k.projects(); len(got) != 0 {
		t.Errorf("kept as projects: %v", got)
	}
	k.restart()
	ids := map[string]bool{}
	for _, saved := range k.d.Library().Sessions {
		ids[saved.Session.ID] = saved.Paused
	}
	// Agents in those folders are the user's all the same, and come back.
	want := map[string]bool{"claude:home": true, "claude:library": true, "claude:hidden": true, "claude:temporary": true}
	if !reflect.DeepEqual(ids, want) {
		t.Errorf("paused after the restart: %v, want %v", ids, want)
	}
}

func TestTheFirstRunFindsRecentProjects(t *testing.T) {
	k := newDesk(t, protocol.KindClaude)
	app, old, gone, hidden := k.folder("app", true), k.folder("old", true), k.folder("gone", true), k.folder("hidden", true)
	copied := k.folder("Worktrees/app-fix", false)
	if err := os.WriteFile(filepath.Join(copied, ".git"), []byte("gitdir: "+app+"/.git/worktrees/app-fix\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	ago := func(native, cwd string, days int) protocol.Session {
		session := k.session(native, cwd)
		session.State, session.Inject = protocol.StateEnded, protocol.InjectNone
		session.LastActivityAt = time.Now().Add(-time.Duration(days) * 24 * time.Hour).UnixMilli()
		return session
	}
	k.agent.past = []protocol.Session{
		ago("a", app, 2), ago("b", copied, 1), ago("c", old, 20), ago("d", gone, 1), ago("e", hidden, 1),
		ago("f", k.home, 1), ago("g", app, 40),
	}
	if err := os.RemoveAll(gone); err != nil {
		t.Fatal(err)
	}
	k.hide[hidden] = true
	k.d.fillLibrary(context.Background())
	if got := k.projects(); !reflect.DeepEqual(got, []string{"app"}) {
		t.Fatalf("projects found: %v, want only the one used lately", got)
	}
	var sessions []string
	for _, saved := range k.d.Library().Sessions {
		if saved.Paused || saved.Project != app {
			t.Errorf("a past session is %+v", saved)
		}
		sessions = append(sessions, saved.Session.ID)
	}
	if !reflect.DeepEqual(sessions, []string{"claude:b", "claude:a"}) {
		t.Errorf("its sessions: %v, want the worktree's and its own", sessions)
	}

	// Removed, it isn't found again at the next start.
	if got := k.ask(protocol.Request{Type: protocol.ReqRemoveProject, Path: app}); got.Type != protocol.EvtLibrary || len(got.Library.Projects) != 0 {
		t.Fatalf("remove: %+v", got)
	}
	k.restart()
	k.d.fillLibrary(context.Background())
	if library := k.d.Library(); len(library.Projects)+len(library.Sessions) != 0 {
		t.Fatalf("a removed project came back: %+v", library)
	}
}

func TestAPinnedSessionStaysPinnedAcrossARestart(t *testing.T) {
	k := newDesk(t, protocol.KindCodex)
	paned := k.session("9f1c", k.folder("app", true))
	paned.ID = "codex:tmux-agentman-codex-1"
	k.agent.run(paned)
	k.sweep()
	if err := k.d.agentAlerts.set(paned.ID, true); err != nil {
		t.Fatal(err)
	}
	k.restart()
	if want := []library.Move{{From: paned.ID, To: "codex:9f1c"}}; !reflect.DeepEqual(k.moved, want) {
		t.Fatalf("moved %v, want %v", k.moved, want)
	}
	if !k.d.agentAlerts.has("codex:9f1c") || k.d.agentAlerts.has(paned.ID) {
		t.Error("the choice to hear from it stayed with the pane")
	}

	prefs := NewPrefsStore(t.TempDir())
	now := time.Now()
	for _, change := range []protocol.PrefsChange{
		{SessionID: "other", Choice: "pin"}, {SessionID: paned.ID, Choice: "pin"}, {SessionID: "put-away", Choice: "archive"},
	} {
		if _, err := prefs.Change(change, now); err != nil {
			t.Fatal(err)
		}
	}
	if err := prefs.Move(paned.ID, "codex:9f1c"); err != nil {
		t.Fatal(err)
	}
	if err := prefs.Move("put-away", "put-away-2"); err != nil {
		t.Fatal(err)
	}
	got := prefs.Prefs()
	if !reflect.DeepEqual(got.Pinned, []string{"other", "codex:9f1c"}) || got.Archived["put-away-2"] != now.UnixMilli() || len(got.Archived) != 1 {
		t.Errorf("prefs after the moves: %+v", got)
	}
}

func TestAPausedSessionIsReopenedWithAMessage(t *testing.T) {
	var opened struct {
		dir  string
		argv []string
	}
	launches := 0
	previous := startResumedPane
	startResumedPane = func(_ context.Context, _, dir string, argv []string, _ string) error {
		launches++
		opened.dir, opened.argv = dir, argv
		return nil
	}
	t.Cleanup(func() { startResumedPane = previous })
	fakeAgent(t, "claude")

	k := newDesk(t, protocol.KindClaude)
	app := k.folder("app", true)
	one := k.session("one", app)
	k.agent.run(one)
	k.sweep()
	k.restart()

	send := protocol.Request{Type: protocol.ReqResumeSession, SessionID: one.ID, ClientID: "c1", Text: "-v carry on"}
	for try := 0; try < 2; try++ { // the second is the app retrying
		if got := k.ask(send); got.Type != protocol.EvtSessionStarted || got.SessionID != one.ID || got.ClientID != "c1" {
			t.Fatalf("send %d: %+v", try, got)
		}
	}
	if launches != 1 || opened.dir != app || !reflect.DeepEqual(opened.argv[1:], []string{"--resume", "one", "--", "-v carry on"}) {
		t.Fatalf("%d launches, the last %q in %s", launches, opened.argv, opened.dir)
	}

	// Up again: another message goes to the agent, and starts nothing.
	k.agent.run(one)
	k.sweep()
	if len(k.d.Library().Sessions) != 0 {
		t.Fatalf("still resting: %+v", k.d.Library().Sessions)
	}
	if got := k.ask(protocol.Request{Type: protocol.ReqResumeSession, SessionID: one.ID, ClientID: "c2", Text: "and this"}); got.Type != protocol.EvtSessionStarted {
		t.Fatalf("to a running session: %+v", got)
	}
	if launches != 1 || !reflect.DeepEqual(k.agent.told, []string{one.ID + "|and this"}) {
		t.Fatalf("%d launches, told %q", launches, k.agent.told)
	}
}

func TestReopeningSaysWhenTheFolderIsGone(t *testing.T) {
	fakeAgent(t, "claude")
	k := newDesk(t, protocol.KindClaude)
	app := k.folder("app", true)
	one := k.session("one", app)
	k.agent.run(one)
	k.sweep()
	k.restart()
	if err := os.RemoveAll(app); err != nil {
		t.Fatal(err)
	}
	got := k.ask(protocol.Request{Type: protocol.ReqResumeSession, SessionID: one.ID})
	if got.Type != protocol.EvtError || !strings.Contains(got.Error, "no longer on this Mac") {
		t.Fatalf("reopening in a deleted folder: %+v", got)
	}
}

// Codex lists a conversation for three days after its agent has gone, as
// after a restart. It is paused then, not idle in a terminal somewhere.
func TestAStoppedCodexSessionIsPaused(t *testing.T) {
	fakeAgent(t, "codex")
	k := newDesk(t, protocol.KindCodex)
	one := k.session("9f1c", k.folder("app", true))
	k.agent.run(one)
	k.sweep()
	k.restart()
	left := one
	left.Inject = protocol.InjectNone
	k.agent.run(left)
	stopped := &stoppedSource{deskSource: k.agent}
	k.d.registry.Add(stopped)
	k.sweep()
	if library := k.d.Library(); len(library.Sessions) != 1 || !library.Sessions[0].Paused {
		t.Fatalf("a Codex nothing is running: %+v", library.Sessions)
	}
	previous := startResumedPane
	startResumedPane = func(context.Context, string, string, []string, string) error { return nil }
	t.Cleanup(func() { startResumedPane = previous })
	if got := k.ask(protocol.Request{Type: protocol.ReqResumeSession, SessionID: one.ID}); got.Type != protocol.EvtSessionStarted {
		t.Fatalf("reopening it: %+v", got)
	}
	stopped.open = true
	k.d.library.stopped = map[string]stoppedAnswer{}
	k.sweep()
	if library := k.d.Library(); len(library.Sessions) != 0 {
		t.Fatalf("one open in a terminal is listed as resting: %+v", library.Sessions)
	}
}

// stoppedSource can tell whether its conversations are open, as Codex can.
type stoppedSource struct {
	*deskSource
	open bool
}

func (s *stoppedSource) ConversationOpen(protocol.Session) (bool, bool) { return s.open, true }
