package daemon

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/lenajeremy/agentman/internal/library"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/source"
)

const (
	// seedFrom is how far back the first run looks for projects.
	seedFrom = 14 * 24 * time.Hour
	// pastFrom is how far back a project's folders are read for sessions the
	// library hasn't seen run.
	pastFrom = 30 * 24 * time.Hour
	// pastFolders bounds the folders read for one project: a worktree each,
	// often, the last used first.
	pastFolders = 12
	// stoppedFor is how long an answer about whether an agent still runs is
	// good for; asking reads the process table.
	stoppedFor = 10 * time.Second
	// settlesAfter is how long a session is there before it is written down.
	// A check an app makes with an agent's CLI is one for a second, and
	// Antigravity, starting, opens the last conversation of all before its
	// own: neither is a session of the user's, and one paused would count as
	// closed when it went.
	settlesAfter = 10 * time.Second
)

// LibraryHooks is what the library needs from around the daemon.
type LibraryHooks struct {
	// Changed is told the library when what it shows changes.
	Changed func(protocol.Library)
	// Moved is told a session is now listed under another id, so that what
	// the user chose for it (pinned, archived) goes along.
	Moved func(from, to string)
	// Hidden reports whether the user hid a project.
	Hidden func(project string) bool
	// Added is told of a project the library takes in.
	Added func(project string)
}

// libraryKeeper writes what runs into the library, sweep by sweep.
type libraryKeeper struct {
	store *library.Store
	hooks LibraryHooks
	home  string
	// stopped is the last answers about whether an agent still runs. Only
	// the sweep uses it.
	stopped map[string]stoppedAnswer
	// since is when each session there now was first seen, without a gap,
	// and settles how long that is before it counts. Only the sweep uses
	// them.
	since   map[string]time.Time
	settles time.Duration
	failed  string
}

type stoppedAnswer struct {
	stopped bool
	at      time.Time
}

// SetLibrary keeps the projects and sessions seen in store.
func (d *Daemon) SetLibrary(store *library.Store, hooks LibraryHooks) {
	// By its real path, as a project is named.
	home, _ := os.UserHomeDir()
	if real, err := filepath.EvalSymlinks(home); err == nil {
		home = real
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	d.library = &libraryKeeper{
		store: store, hooks: hooks, home: filepath.Clean(home), stopped: map[string]stoppedAnswer{},
		settles: settlesAfter,
	}
}

func (d *Daemon) libraryKeeper() *libraryKeeper {
	d.mu.Lock()
	defer d.mu.Unlock()
	return d.library
}

// keepLibrary writes down a sweep's sessions.
func (d *Daemon) keepLibrary(sessions map[string]protocol.Session, now time.Time) {
	k := d.libraryKeeper()
	if k == nil {
		return
	}
	running := make([]library.Running, 0, len(sessions))
	asked := make(map[string]stoppedAnswer, len(k.stopped))
	since := make(map[string]time.Time, len(k.since))
	for _, session := range sessions {
		key := conversationKey(session)
		if key == "" || !keptInLibrary(session) || session.State == protocol.StateEnded {
			continue
		}
		if session.Inject == protocol.InjectNone || session.Inject == "" {
			answer, ok := k.stopped[key]
			if !ok || now.Sub(answer.at) >= stoppedFor {
				answer = stoppedAnswer{stopped: d.registry.Stopped(session), at: now}
			}
			asked[key] = answer
			if answer.stopped {
				continue
			}
		}
		first, ok := k.since[key]
		if !ok {
			first = now
		}
		since[key] = first
		if now.Sub(first) < k.settles {
			continue
		}
		project := d.stillIn(k.store.SavedIn(key), d.projectOf(session.Cwd))
		running = append(running, library.Running{
			Key: key, Session: session, Project: project, Keep: k.keeps(project),
		})
	}
	k.stopped, k.since = asked, since
	changed, moves, err := k.store.Observe(running, now)
	k.note(err)
	for _, move := range moves {
		d.agentAlerts.move(move.From, move.To)
		if k.hooks.Moved != nil {
			k.hooks.Moved(move.From, move.To)
		}
	}
	for _, project := range k.store.TakeAdded() {
		if k.hooks.Added != nil {
			k.hooks.Added(project)
		}
	}
	if changed {
		d.announceLibrary()
	}
}

// note logs a failure to write the library, once for as long as it repeats.
func (k *libraryKeeper) note(err error) {
	text := ""
	if err != nil {
		text = err.Error()
	}
	if text != "" && text != k.failed {
		Logf("library: %v", err)
	}
	k.failed = text
}

// keptInLibrary leaves out what the apps don't list by itself: a chat beside
// another session, a session another agent took over from, and Agentman's own.
func keptInLibrary(session protocol.Session) bool {
	return session.Cwd != "" && session.Relation != protocol.RelationSide &&
		session.SupersededBy == "" && !source.IsHelperFolder(session.Cwd)
}

// projectOf is the project a folder belongs to, as the apps name it: its
// main checkout, or the folder itself, by its real path.
func (d *Daemon) projectOf(cwd string) string {
	if cwd == "" {
		return ""
	}
	if d.projects != nil {
		if root := d.projects.lookup(cwd); root != "" {
			return root
		}
	}
	if real, err := filepath.EvalSymlinks(cwd); err == nil {
		return real
	}
	return filepath.Clean(cwd)
}

// stillIn is the project of a session by its folder now, given the one it was
// saved under: an agent that moves into a folder of its project, outside any
// repository, is still in that project, and doesn't make the folder another.
func (d *Daemon) stillIn(saved, now string) string {
	if saved == "" || !strings.HasPrefix(now, saved+"/") {
		return now
	}
	if d.projects != nil && d.projects.lookup(now) != "" {
		return now // a repository of its own
	}
	return saved
}

// keeps reports whether a project is one to save. Temporary folders, the
// home folder itself, and folders apps keep for themselves (~/Library, any
// hidden one) hold agents now and then, but aren't projects of the user's.
func (k *libraryKeeper) keeps(project string) bool {
	if project == "" || project == "/" || project == k.home {
		return false
	}
	if inside, ok := strings.CutPrefix(project, k.home+"/"); ok {
		return inside != "Library" && !strings.HasPrefix(inside, "Library/") && !strings.Contains("/"+inside, "/.")
	}
	for _, temporary := range []string{"/private/var", "/var", "/private/tmp", "/tmp"} {
		if project == temporary || strings.HasPrefix(project, temporary+"/") {
			return false
		}
	}
	return !strings.Contains(project, "/.")
}

// Library is the saved projects, and the sessions in them that aren't
// running, as the apps show them.
func (d *Daemon) Library() protocol.Library {
	out := protocol.Library{Projects: []protocol.SavedProject{}, Sessions: []protocol.SavedSession{}}
	k := d.libraryKeeper()
	if k == nil {
		return out
	}
	saved := map[string]bool{}
	for _, project := range k.store.Projects() {
		saved[project.ID] = true
		out.Projects = append(out.Projects, protocol.SavedProject{ID: project.ID, UsedAt: project.UsedAt})
	}
	for _, entry := range k.store.Resting() {
		// A paused session shows wherever it was; a closed one only in a
		// project that is kept.
		if !entry.Open && !saved[entry.Project] {
			continue
		}
		session := d.dressed(entry.Session)
		if !keptInLibrary(session) {
			continue
		}
		out.Sessions = append(out.Sessions, protocol.SavedSession{
			Session: session, Project: entry.Project, Paused: entry.Open, ClosedAt: entry.ClosedAt,
		})
	}
	return out
}

// dressed is a saved session with what is kept elsewhere: the user's name
// for it, where it was handed off, its folder's picture.
func (d *Daemon) dressed(session protocol.Session) protocol.Session {
	d.mu.Lock()
	names, links, icons := d.names, d.links, d.folderIcons
	d.mu.Unlock()
	session = links.apply(names.apply(session))
	if icons != nil {
		session.FolderIcon = icons.lookup(session.Cwd)
	}
	normalizeSessionStatus(&session)
	return session
}

// announceLibrary tells the apps on this Mac what the library shows now.
func (d *Daemon) announceLibrary() {
	if k := d.libraryKeeper(); k != nil && k.hooks.Changed != nil {
		k.hooks.Changed(d.Library())
	}
}

// savedSession is a session the library knows that isn't running.
func (d *Daemon) savedSession(id string) (protocol.Session, bool) {
	k := d.libraryKeeper()
	if k == nil {
		return protocol.Session{}, false
	}
	entry, ok := k.store.Session(id)
	if !ok {
		return protocol.Session{}, false
	}
	return d.dressed(entry.Session), true
}

// removeProject answers ReqRemoveProject.
func (d *Daemon) removeProject(id string) protocol.Event {
	k := d.libraryKeeper()
	if k == nil {
		return protocol.Event{Type: protocol.EvtError, Error: "daemon: this daemon keeps no projects"}
	}
	if err := k.store.RemoveProject(id, time.Now()); err != nil {
		return protocol.Event{Type: protocol.EvtError, Error: "daemon: couldn't remove that project: " + err.Error()}
	}
	d.announceLibrary()
	current := d.Library()
	return protocol.Event{Type: protocol.EvtLibrary, Library: &current}
}

// closeSaved closes a paused session: it stays in its project with the ones
// closed before it. Reports whether it was one.
func (d *Daemon) closeSaved(id string) (bool, error) {
	k := d.libraryKeeper()
	if k == nil {
		return false, nil
	}
	if _, ok := k.store.Session(id); !ok {
		return false, nil
	}
	err := k.store.End(id)
	d.announceLibrary()
	return true, err
}

// noteEnded notes that the user ended a session in an app.
func (d *Daemon) noteEnded(session protocol.Session) {
	if k := d.libraryKeeper(); k != nil {
		if key := conversationKey(session); key != "" {
			k.note(k.store.End(key))
		}
	}
}

// fillLibrary adds what the agents' own histories have and the library
// doesn't: the first time, the projects of the last weeks; every time, the
// sessions that ran in its projects while Agentman didn't.
func (d *Daemon) fillLibrary(ctx context.Context) {
	k := d.libraryKeeper()
	if k == nil {
		return
	}
	index, err := d.registry.Folders(ctx)
	if index == nil {
		Logf("library: %v", err)
		return
	}
	now := time.Now()
	folders := map[string][]string{}
	used := map[string]int64{}
	for _, folder := range index.Recent(0) {
		if ctx.Err() != nil {
			return
		}
		if folder.LastActivityAt < now.Add(-pastFrom).UnixMilli() {
			break // the rest are older
		}
		if info, err := os.Stat(folder.Path); err != nil || !info.IsDir() {
			continue
		}
		project := d.projectOf(folder.Path)
		if !k.keeps(project) {
			continue
		}
		used[project] = max(used[project], folder.LastActivityAt)
		if len(folders[project]) < pastFolders {
			folders[project] = append(folders[project], folder.Path)
		}
	}
	changed := false
	if !k.store.Seeded() {
		var projects []library.Project
		for id, at := range used {
			if at < now.Add(-seedFrom).UnixMilli() || (k.hooks.Hidden != nil && k.hooks.Hidden(id)) {
				continue
			}
			projects = append(projects, library.Project{ID: id, UsedAt: at})
		}
		if err := k.store.Seed(projects); err != nil {
			Logf("library: %v", err)
			return
		}
		changed = len(projects) > 0
	}
	for _, project := range k.store.Projects() {
		var past []library.Running
		for _, folder := range folders[project.ID] {
			if ctx.Err() != nil {
				return
			}
			sessions, _ := d.registry.Past(ctx, folder, source.DefaultPastLimit)
			for _, session := range sessions {
				key := conversationKey(session)
				// A folder's history has what ran below it too, which may
				// be another project.
				if key == "" || session.LastActivityAt < now.Add(-pastFrom).UnixMilli() ||
					!keptInLibrary(d.dressed(session)) || d.projectOf(session.Cwd) != project.ID {
					continue
				}
				past = append(past, library.Running{Key: key, Session: session})
			}
		}
		added, err := k.store.AddPast(project.ID, past)
		if err != nil {
			Logf("library: %v", err)
		}
		changed = changed || added
	}
	if changed {
		d.announceLibrary()
	}
}

// errFolderGone turns away reopening a session whose folder was deleted.
var errFolderGone = errors.New("daemon: the folder this session ran in is no longer on this Mac")
