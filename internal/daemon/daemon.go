// Package daemon runs on the user's machine and is the only component that
// touches agent data.
//
// It owns everything: discovering sessions, reading transcripts, receiving
// hooks, and answering the app's requests. The relay is a pipe, and the app is
// a view. That concentration is deliberate — it is what allows the relay to
// store nothing.
package daemon

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"strings"
	"sync"
	"time"
	"unicode"
	"unicode/utf8"

	"github.com/lenajeremy/agentman/internal/hook"
	"github.com/lenajeremy/agentman/internal/limits"
	"github.com/lenajeremy/agentman/internal/parser"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/push"
	"github.com/lenajeremy/agentman/internal/search"
	"github.com/lenajeremy/agentman/internal/source"
	"github.com/lenajeremy/agentman/internal/usage"
)

// discoverInterval is how often the session list is refreshed.
//
// Hooks report state changes immediately, so this only has to catch sessions
// appearing and disappearing — a poll is fine, and one second is well below
// what a human notices.
const discoverInterval = time.Second

// Session mutations are serialized before an adapter validates the current
// terminal state. This prevents two devices (or a double tap) from both
// validating question A and then typing the second answer into question B.
// A fixed stripe set avoids retaining one mutex for every session ever seen;
// rare hash collisions merely serialize unrelated actions briefly.
const actionLockStripes = 64

// turnQuestionGrace gives discovery time to distinguish "the turn finished"
// from "Claude stopped because it opened a question". Claude emits the same
// Stop hook for both, while the question exists only in the tmux pane and is
// normally found on the next one-second sweep.
const turnQuestionGrace = 2 * discoverInterval

// Hooks are authoritative but source files and APIs can lag behind them. Keep
// short-lived busy/idle states long enough for polling to catch up; a waiting
// state remains until newer activity or another hook resolves it because an
// unanswered permission prompt has no natural timeout.
const hookStateGrace = 5 * discoverInterval

// hookWaitingGrace bounds a "blocked on the user" lease.
//
// Claude fires its Notification hook for two different situations: the agent
// opened a permission prompt, and the prompt has simply sat idle for a while.
// Only the first is actionable, and nothing in the event distinguishes them.
// A lease that never expired pinned a session to "needs you" indefinitely on
// the strength of the second, with no question to answer.
//
// Generous, because a real permission prompt has no natural timeout, but
// finite, because being wrong here is worse than being late.
const hookWaitingGrace = 10 * time.Minute

const maxHookQuestionInspectionRetries = 3

// maxRememberedLaunches bounds the launches kept to answer a retried request.
const maxRememberedLaunches = 128

// A discovery sweep can change hundreds of sessions at once (daemon restart,
// agent upgrade, large workspace). One full snapshot is both smaller and less
// bursty than enough individual updates to overflow an otherwise healthy
// websocket's bounded queue.
const maxIncrementalSessionEvents = 6

// Transport is how the daemon reaches the app. Abstracted so the daemon can
// run over a relay websocket, a LAN listener, or an in-process pipe in tests.
type Transport interface {
	// Send delivers one event to every connected app.
	Send(event protocol.Event) error
}

// Daemon wires discovery, hooks, and subscriptions together.
type Daemon struct {
	registry *source.Registry
	// folderIcons is each folder's favicon or logo, for the apps to show
	// beside its agents in place of initials.
	folderIcons *folderIcons
	// projects is each folder's repository, for the apps to group by.
	projects *projectRoots
	// library keeps the projects and sessions seen across restarts; nil
	// until SetLibrary.
	library *libraryKeeper
	// usage reads what the agents spent, for ReqUsage.
	usage     *usage.Scanner
	usageOnce sync.Once
	// keptUsagePath keeps what deleted Antigravity conversations cost;
	// tidyAgy deletes those Agentman's own runs left, once kept.
	keptUsagePath string
	tidyAgy       bool
	// usageHistoryPath keeps what every agent spent, hour by hour, for once
	// their own records of it are gone.
	usageHistoryPath string
	// limits reads what is left of each agent's plan, for ReqLimits.
	limits     *limits.Reader
	limitsOnce sync.Once
	// search finds words in every conversation, for ReqSearch, from an index
	// kept at searchPath; nil until it is open.
	search     *search.Indexer
	searchPath string
	// mentions is each folder's files, for `@` in a message box.
	mentions mentionIndex
	// files joins the parts of files sent to agents from a phone.
	files fileUploads
	// names is the user's names for sessions, applied as they are found.
	names *sessionNames
	// sharedNotes keeps the notes marked for every agent where each reads them.
	sharedNotes *sharedNotes
	// agentAlerts is the agents the user asked to hear from directly while
	// Agentman is on.
	agentAlerts *agentAlerts
	// quietIn reports whether agents in a project keep quiet: the user is
	// in a space the project isn't in.
	quietIn func(project string) bool
	// placeIn puts a project an agent is started in into the space the
	// user is in, when it is in none.
	placeIn func(project string)
	// links records session lineage (side chats, forks, cross-provider handoffs).
	links *sessionLinks
	// prs caches recent GitHub PR lists per repository for `#` mentions.
	prs prCache
	// prDetails caches expanded `gh pr view` details for `#PR` mention context.
	prDetails prDetailCache
	sink      Transport

	mu sync.Mutex
	// sessions is the last discovered list, kept so hook events can be matched
	// against a known session without re-scanning the disk.
	sessions map[string]protocol.Session
	// daemonInfo says which agentman this is and what is newer. See
	// SetDaemonInfo.
	daemonInfo func() *protocol.DaemonInfo
	// manager is Agentman, the manager agent, when am serve runs one. See
	// SetManager.
	manager ManagerHook
	// turns gives hook and polling completions one shared generation to claim.
	// Unlike a time window, it permits two real short turns to notify while
	// still making duplicate hook/poll reports for one turn idempotent.
	turns map[string]turnState
	// lastAlert is when each session last produced a completion notification,
	// so a burst of short turns becomes one.
	lastAlert map[string]time.Time
	// lastAgentmanAlert is when Agentman last had word pushed, other than a
	// card, so a run of briefs is one alert.
	lastAgentmanAlert time.Time
	// hookStates prevent the next stale discovery snapshot from immediately
	// undoing a state transition delivered by an agent hook.
	hookStates map[string]hookState
	// hookCwds hold recent working-directory updates reported by hooks so a
	// cwd change (e.g. EnterWorktree or `cd`) takes effect immediately.
	hookCwds map[string]hookCwd
	// pendingTurns delays hook completion just long enough for discovery to
	// reveal a blocking question. Timers are keyed so duplicate hooks cannot
	// schedule duplicate alerts.
	pendingTurns       map[string]pendingTurn
	turnDelay          time.Duration
	questionRetryDelay time.Duration
	// Fields rather than constants so a test can exercise the rules without
	// waiting out a production interval, matching turnDelay above.
	minAlertedTurn time.Duration
	alertCoalesce  time.Duration
	// follows holds the active live tail for each watched session. Only
	// sessions the app is actually watching appear here, which is what keeps
	// idle sessions free.
	follows map[string]*follow
	// waiting holds subscriptions to sessions that are not running yet, by
	// session and then subscriber. Opening an ended session subscribes to it,
	// and reopening it keeps its id, so the phone never asks again: the tail
	// starts here, on the sweep that first sees the session live.
	waiting map[string]map[string]struct{}
	// actionLocks cover send, answer, and interrupt from validation through the
	// adapter action. Read-only history requests remain fully concurrent.
	actionLocks [actionLockStripes]sync.Mutex
	// push reaches a phone whose websocket is gone because iOS suspended the
	// app — the case a live-socket notification cannot cover. Nil until the CLI
	// supplies one, so tests and `-relay none` need no push configuration.
	push *push.Sender
	// attachments is nil on a daemon running without a relay, which is also
	// the only configuration a phone cannot send images to.
	attachments AttachmentStore
	// seen is what a phone is allowed to read outside a session's directory:
	// the files that session's agent already opened.
	seen *seenPaths
	// pushedQuestions remembers the last question announced per session, so a
	// prompt sitting unanswered across many sweeps rings the phone once.
	pushedQuestions map[string]string

	// sweepLogged is when a slow or failed sweep was last written to the log,
	// and sweepFailure the failure written. Only the sweep loop uses them.
	sweepLogged  time.Time
	sweepFailure string
	// sweepWarned is when the apps were last told a sweep failed.
	sweepWarned time.Time

	// serverWatcher finds the web servers each agent has started, and sharer
	// turns one into a preview link on request. Both nil until SetServers.
	serverWatcher ServerWatcher
	sharer        ServerSharer
	// serverLists is the latest watcher result, merged into each discovered
	// session so a discovery sweep never erases what the watcher found.
	serverLists map[string][]protocol.Server
	// serverScanInterval is a field so tests can scan quickly.
	serverScanInterval time.Duration
	// A launch request is never replayed automatically, but a manual retry with
	// the same client ID must return the original process rather than fork it.
	// launches remembers launch client IDs for idempotency.
	launches map[string]string
	// handoffFloors records each active handed-off session's latest divider
	// timestamp so live Follow messages never sort above the switch divider.
	handoffFloors map[string]int64

	// folders remembers the sessions a folder listing returned, so an ended
	// one can be reopened by naming it rather than by the phone describing
	// it. See resume.go.
	folders folderMemory
	// resumes stops one ended session being reopened twice while the first
	// is still coming up. See resume.go.
	resumes resumeMemory
}

// follow is one live tail. It is tracked by pointer identity so that a
// finishing tail can only ever cancel itself.
type follow struct {
	cancel      context.CancelFunc
	subscribers map[string]struct{}
}

type pendingTurn struct {
	timer      *time.Timer
	token      *byte
	generation uint64
	attempt    int
}

type turnState struct {
	generation uint64
	notified   bool
	// startedAt is what makes a turn's length knowable, which is what decides
	// whether finishing it is worth a notification.
	startedAt time.Time
}

type hookState struct {
	state protocol.State
	at    int64
	until time.Time
}

type hookCwd struct {
	cwd   string
	until time.Time
}

// New creates a daemon.
func New(registry *source.Registry, sink Transport) *Daemon {
	return &Daemon{
		registry:           registry,
		sink:               sink,
		sessions:           map[string]protocol.Session{},
		follows:            map[string]*follow{},
		waiting:            map[string]map[string]struct{}{},
		turns:              map[string]turnState{},
		lastAlert:          map[string]time.Time{},
		hookStates:         map[string]hookState{},
		hookCwds:           map[string]hookCwd{},
		pendingTurns:       map[string]pendingTurn{},
		turnDelay:          turnQuestionGrace,
		minAlertedTurn:     minAlertedTurn,
		alertCoalesce:      alertCoalesce,
		questionRetryDelay: discoverInterval,
		pushedQuestions:    map[string]string{},
		serverLists:        map[string][]protocol.Server{},
		folderIcons:        newFolderIcons(),
		projects:           newProjectRoots(),
		serverScanInterval: serverScanInterval,
		seen:               newSeenPaths(),
		launches:           map[string]string{},
		links:              loadSessionLinks(""),
	}
}

// AttachmentStore collects an image a phone left with the relay and returns
// where it landed on disk. An interface so a daemon without a relay simply has
// none, and so tests need no network.
type AttachmentStore interface {
	// Save collects a phone's upload from the relay.
	Save(ctx context.Context, sessionID, uploadID string) (string, error)
	// SaveData files an image that came with the message itself.
	SaveData(sessionID string, data []byte) (string, error)
}

// SealedAttachmentStore also collects an image a phone sealed before
// leaving it with the relay.
type SealedAttachmentStore interface {
	SaveSealed(ctx context.Context, sessionID, uploadID, key string) (string, error)
}

// SetAttachments installs the store images are collected into.
func (d *Daemon) SetAttachments(store AttachmentStore) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.attachments = store
}

// saveAttachments collects every image on one message, in order.
//
// All or nothing: a message that mentions two screenshots and arrives with one
// is worse than one that fails and can be sent again, because the agent would
// answer about the wrong picture.
func (d *Daemon) saveAttachments(ctx context.Context, sessionID string, ids, keys []string) ([]string, error) {
	d.mu.Lock()
	store := d.attachments
	d.mu.Unlock()
	if store == nil {
		return nil, errors.New("this Mac cannot receive images — it is running without a relay")
	}
	paths := make([]string, 0, len(ids))
	for i, id := range ids {
		var path string
		var err error
		if i < len(keys) && keys[i] != "" {
			sealed, ok := store.(SealedAttachmentStore)
			if !ok {
				return nil, errors.New("this Mac cannot receive sealed images")
			}
			path, err = sealed.SaveSealed(ctx, sessionID, id, keys[i])
		} else {
			path, err = store.Save(ctx, sessionID, id)
		}
		if err != nil {
			return nil, err
		}
		paths = append(paths, path)
	}
	return paths, nil
}

// SetPush installs the push sender. Separate from New so that a daemon without
// push configured is the default rather than a special case.
func (d *Daemon) SetPush(sender *push.Sender) {
	d.mu.Lock()
	defer d.mu.Unlock()
	d.push = sender
}

// alert delivers a notification to phones that are not currently listening.
//
// Fired in the background: the callers are a discovery sweep and a hook
// callback, and neither can afford to wait on a third-party HTTP request.
func (d *Daemon) alert(alert push.Alert) {
	d.mu.Lock()
	sender := d.push
	d.mu.Unlock()
	if sender == nil {
		return
	}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), 15*time.Second)
		defer cancel()
		_ = sender.Send(ctx, alert)
	}()
}

// ForgetPushOf stops the notifications of removed phones: those their
// tokens registered, and any registered before owners were kept.
func (d *Daemon) ForgetPushOf(tokens []string) {
	d.mu.Lock()
	sender := d.push
	d.mu.Unlock()
	if sender != nil && sender.Store != nil {
		sender.Store.ForgetOwners(tokens)
	}
}

// ForgetAllPush stops every phone's notifications: after the pairings are
// all reset.
func (d *Daemon) ForgetAllPush() {
	d.mu.Lock()
	sender := d.push
	d.mu.Unlock()
	if sender != nil && sender.Store != nil {
		sender.Store.Clear()
	}
}

// AlertDevicePaired tells the user's phones that a device has just paired
// with this Mac, so one paired by someone else doesn't go unnoticed. Every
// phone hears it, whatever alerts it chose.
func (d *Daemon) AlertDevicePaired(device protocol.Device) {
	who := strings.TrimSpace(device.Name)
	if who == "" {
		who = strings.TrimSpace(device.Model)
	}
	if who == "" {
		who = "A device"
	}
	d.alert(push.Alert{
		Kind:  push.KindSecurity,
		Title: "New device paired with this Mac",
		Body:  who + " can now reach your agents. Not yours? Remove it in Agentman for Mac › Settings › Devices.",
	})
}

// Notification rules for a finished turn.
//
// "Your agent is done" is worth interrupting someone for exactly when they
// walked away. Every other time it is noise, and a feed of noise is one nobody
// reads — which costs the notification that did matter.
const (
	// Under this, you did not have time to leave the machine.
	minAlertedTurn = 30 * time.Second
	// A session finishing several turns in a row is one event to a person.
	alertCoalesce = 90 * time.Second
)

// suppressTurnAlert reports why a finished turn should not be announced, or ""
// when it should be. Returning the reason rather than a bool keeps the rules
// legible in tests, where "it did not fire" is otherwise indistinguishable
// from "it fired for the wrong reason".
func (d *Daemon) suppressTurnAlert(sessionID string, now time.Time) string {
	d.mu.Lock()
	defer d.mu.Unlock()

	// Someone is looking at this session right now, so the completion is
	// already on their screen. This is what serve.go always claimed push was
	// for — covering the gap when the app is suspended and there is no socket
	// to deliver on — and it was never actually checked.
	if follow, ok := d.follows[sessionID]; ok && len(follow.subscribers) > 0 {
		return "an app is watching this session"
	}
	if state, ok := d.turns[sessionID]; ok && !state.startedAt.IsZero() {
		if now.Sub(state.startedAt) < d.minAlertedTurn {
			return "the turn was too short to have left for"
		}
	}
	if last, ok := d.lastAlert[sessionID]; ok && now.Sub(last) < d.alertCoalesce {
		return "this session was announced a moment ago"
	}
	d.lastAlert[sessionID] = now
	return ""
}

// alertTurnComplete pushes a finished turn. The preview only travels when the
// user has opted in, since it leaves the machine.
func (d *Daemon) alertTurnComplete(event protocol.Event) {
	// Agentman hears every finished turn, whether or not a phone is set up
	// for push.
	d.managerTurnComplete(event.SessionID)
	d.mu.Lock()
	sender := d.push
	d.mu.Unlock()
	if sender == nil {
		return
	}
	if reason := d.suppressTurnAlert(event.SessionID, time.Now()); reason != "" {
		return
	}
	name := event.SessionName
	if name == "" {
		name = event.SessionID
	}
	body := sender.Preview(event.Preview)
	if body == "" {
		body = "Finished its turn."
	}
	// While Agentman is on, it speaks for the agents: this reaches only the
	// phones that asked to hear from every agent, or from this one.
	if d.quiet(event.SessionID) {
		return
	}
	d.alert(push.Alert{Kind: push.KindFinished, Title: name, Body: body, SessionID: event.SessionID,
		Covered: d.covered(event.SessionID)})
}

// alertNeedsAnswer pushes a session that has become blocked on a decision, once
// per distinct question.
func (d *Daemon) alertNeedsAnswer(session protocol.Session) {
	if session.Question == nil {
		return
	}
	d.managerNeedsAnswer(session)
	d.mu.Lock()
	previous, seen := d.pushedQuestions[session.ID]
	if seen && previous == session.Question.ID {
		d.mu.Unlock()
		return
	}
	d.pushedQuestions[session.ID] = session.Question.ID
	sender := d.push
	d.mu.Unlock()
	if sender == nil {
		return
	}
	name := session.Name
	if name == "" {
		name = session.ID
	}
	body := sender.Preview(session.Question.Prompt)
	if body == "" {
		body = "Waiting on you to choose."
	}
	if d.quiet(session.ID) {
		return
	}
	// Agentman puts a card up for it, which is what rings while it is on.
	d.alert(push.Alert{Kind: push.KindNeedsYou, Title: name + " needs your answer", Body: body, SessionID: session.ID,
		Covered: d.covered(session.ID)})
}

// Run drives discovery and hook handling until ctx is cancelled.
func (d *Daemon) Run(ctx context.Context, hooks <-chan hook.Event) error {
	ticker := time.NewTicker(discoverInterval)
	defer ticker.Stop()
	defer d.stopPendingTurns()

	d.refresh(ctx, true)
	go d.warmUsage(ctx)
	go d.runSearch(ctx)
	go d.fillLibrary(ctx)

	d.mu.Lock()
	watcher, sharer := d.serverWatcher, d.sharer
	d.mu.Unlock()
	if sharer != nil {
		defer sharer.CloseAll()
	}
	if watcher != nil {
		// Its own loop: a scan runs lsof and probes ports, which can take a
		// second or two, and must never delay a hook or a discovery sweep.
		scanDone := make(chan struct{})
		defer func() { <-scanDone }()
		go func() {
			defer close(scanDone)
			d.watchServers(ctx)
		}()
	}

	for {
		select {
		case <-ctx.Done():
			d.stopAllFollows()
			return nil

		case <-ticker.C:
			d.refresh(ctx, false)

		case event, ok := <-hooks:
			if !ok {
				hooks = nil // channel closed; keep discovery running
				continue
			}
			d.handleHook(event)
		}
	}
}

// sweepWarnEvery is how often the apps and the log hear that sweeps fail.
const sweepWarnEvery = time.Minute

// slowSweep is how long a sweep runs before the log says so.
const slowSweep = 5 * time.Second

// noteSweep writes a slow sweep, or one failing in a new way, to the log, at
// most once a minute: while one runs late or fails, agents' states stand
// still.
func (d *Daemon) noteSweep(took time.Duration, err error) {
	failure := ""
	if err != nil {
		failure = err.Error()
	}
	slow := took >= slowSweep
	newFailure := failure != "" && failure != d.sweepFailure
	if failure == "" {
		d.sweepFailure = ""
	}
	if Logf == nil || (!slow && !newFailure) || time.Since(d.sweepLogged) < time.Minute {
		return
	}
	d.sweepLogged, d.sweepFailure = time.Now(), failure
	if err != nil {
		Logf("sweep      failed after %s: %v", took.Round(100*time.Millisecond), err)
		return
	}
	Logf("slow       sweep took %s", took.Round(100*time.Millisecond))
}

// refresh re-discovers sessions and reports what changed.
//
// Only differences are sent. A phone on cell data should not receive the full
// session list every second just to learn that nothing happened.
func (d *Daemon) refresh(ctx context.Context, initial bool) {
	started := time.Now()
	found, err := d.registry.Discover(ctx)
	d.noteSweep(time.Since(started), err)
	if err != nil {
		// Partial results are still worth reporting: one broken adapter must
		// not blank the user's whole list. Said once a minute, not at every
		// sweep: it goes to every phone, and a failure can last for days.
		if now := time.Now(); now.Sub(d.sweepWarned) >= sweepWarnEvery {
			d.sweepWarned = now
			_ = d.sink.Send(protocol.Event{Type: protocol.EvtError, Error: err.Error()})
		}
	}

	found = normalizeDiscoveredSessions(found)
	d.applyHookCwds(found, time.Now())
	// Outside the lock: a folder not looked at for a while is searched.
	if d.folderIcons != nil {
		for i := range found {
			found[i].FolderIcon = d.folderIcons.lookup(found[i].Cwd)
		}
	}
	if d.projects != nil {
		for i := range found {
			found[i].Project = d.projects.lookup(found[i].Cwd)
		}
	}
	d.mu.Lock()
	previous := d.sessions
	current := make(map[string]protocol.Session, len(found))
	for _, session := range found {
		session = d.applyHookStateLocked(session, time.Now())
		// The user's name for it, before anything sees it: alerts, apps,
		// Agentman.
		session = d.names.apply(session)
		session = d.links.apply(session)
		session.Alerts = d.agentAlerts.has(session.ID)
		session.Servers = d.serverLists[session.ID]
		current[session.ID] = session
		before, existed := previous[session.ID]
		if session.State == protocol.StateBusy && (!existed || before.State != protocol.StateBusy) {
			d.startTurnLocked(session.ID)
		}
	}
	// Publish a distinct map. Hook/timer callbacks mutate d.sessions under d.mu,
	// while the immutable local snapshot below is diffed and emitted after the
	// lock is released. Sharing the map here creates a real concurrent
	// iteration/write panic window.
	d.sessions = cloneSessionMap(current)
	sharedNotes := d.sharedNotes
	var arrived []waitingSubscription
	for sessionID, subscribers := range d.waiting {
		if _, live := current[sessionID]; !live {
			continue
		}
		for subscriber := range subscribers {
			arrived = append(arrived, waitingSubscription{session: sessionID, subscriber: subscriber})
		}
		delete(d.waiting, sessionID)
	}
	d.mu.Unlock()
	sharedNotes.observe(found)
	// A sweep cut short as the daemon stops finds fewer agents than run.
	if ctx.Err() == nil {
		d.keepLibrary(current, time.Now())
	}
	for _, wait := range arrived {
		_ = d.startFollow(wait.subscriber, wait.session)
	}

	if initial {
		_ = d.sink.Send(d.sessionsEvent(fitSessionList(found)))
		return
	}

	changed := make(map[string]struct{})
	for id, session := range current {
		before, existed := previous[id]
		if !existed || !before.SameAs(session) {
			changed[id] = struct{}{}
		}
	}
	var gone []string
	for id := range previous {
		if _, still := current[id]; !still {
			gone = append(gone, id)
		}
	}
	if len(changed)+len(gone) > 0 {
		defer d.managerSessionsChanged()
	}
	bulk := len(changed)+len(gone) > maxIncrementalSessionEvents
	if bulk {
		list := make([]protocol.Session, 0, len(current))
		for _, session := range current {
			list = append(list, session)
		}
		source.SortSessions(list)
		_ = d.sink.Send(d.sessionsEvent(fitSessionList(list)))
	}

	for id, session := range current {
		before, existed := previous[id]
		if _, didChange := changed[id]; didChange && !bulk {
			s := session
			_ = d.sink.Send(protocol.Event{Type: protocol.EvtSessionUpdate, Session: &s})
		}
		// A turn that just ended. Hooks report this precisely, but only Claude
		// Code actually delivers them — Codex registers them and stays silent,
		// and OpenCode has no hook system at all. Without this the headline
		// feature, "your agent is done", simply never fires for two of the
		// three agents.
		if existed && before.State == protocol.StateBusy && session.State == protocol.StateIdle {
			d.announceTurnComplete(ctx, session)
		}
		// A blocked agent is the most actionable thing the daemon knows, and the
		// one most likely to be missed: the phone is asleep precisely because the
		// user walked away. Announced once per distinct question.
		if session.Question != nil {
			d.alertNeedsAnswer(session)
		} else {
			d.mu.Lock()
			delete(d.pushedQuestions, id)
			d.mu.Unlock()
		}
	}
	for _, id := range gone {
		d.mu.Lock()
		delete(d.turns, id)
		delete(d.hookStates, id)
		delete(d.hookCwds, id)
		delete(d.pushedQuestions, id)
		delete(d.lastAlert, id)
		// A launch is remembered so a retried request returns the session it
		// started; once that session has ended, the retry window has too.
		for clientID, launched := range d.launches {
			if launched == id {
				delete(d.launches, clientID)
			}
		}
		if pending, ok := d.pendingTurns[id]; ok {
			pending.timer.Stop()
			delete(d.pendingTurns, id)
		}
		d.mu.Unlock()
		d.stopFollowAll(id, true)
		if !bulk {
			_ = d.sink.Send(protocol.Event{Type: protocol.EvtSessionGone, SessionID: id})
		}
	}
	// A launch whose session never showed up is never "gone" either. Past a
	// bound, only launches of sessions still running are worth remembering.
	d.mu.Lock()
	if len(d.launches) > maxRememberedLaunches {
		for clientID, launched := range d.launches {
			if _, live := current[launched]; !live {
				delete(d.launches, clientID)
			}
		}
	}
	d.mu.Unlock()
}

func cloneSessionMap(sessions map[string]protocol.Session) map[string]protocol.Session {
	cloned := make(map[string]protocol.Session, len(sessions))
	for id, session := range sessions {
		cloned[id] = session
	}
	return cloned
}

// announceTurnComplete rings the phone for a turn that ended, unless a hook
// already did.
//
// The two paths overlap for any agent whose hooks work, and a notification
// arriving twice for one piece of work is worse than a slightly later one, so
// the hook wins and this fills the gap behind it.
func (d *Daemon) announceTurnComplete(ctx context.Context, session protocol.Session) {
	d.mu.Lock()
	generation := d.ensureTurnLocked(session.ID)
	claimed := d.claimTurnLocked(session.ID, generation)
	d.mu.Unlock()
	if !claimed {
		return
	}

	event := protocol.Event{
		Type:        protocol.EvtTurnComplete,
		SessionID:   session.ID,
		SessionName: session.Name,
		Preview:     d.latestPreview(ctx, session.ID),
	}
	_ = d.sink.Send(event)
	d.alertTurnComplete(event)
}

// latestPreview is the closing words of a session's last turn, read from its
// transcript.
//
// A notification saying only "it finished" makes you open the app to learn
// anything, which is the thing this is meant to save you.
//
// System messages count, not just the agent's own words: a turn that died on
// a provider error produces no assistant text at all, and reporting that as a
// bare "done" is actively misleading — it reads as success. Taking the last of
// either kind gets this right without a special case, since the failure is
// recorded after whatever content preceded it.
func (d *Daemon) latestPreview(ctx context.Context, sessionID string) string {
	page, err := d.registry.Page(ctx, sessionID, "", 6)
	if err != nil {
		return ""
	}
	for i := len(page.Messages) - 1; i >= 0; i-- {
		m := page.Messages[i]
		if strings.TrimSpace(m.Text) == "" {
			continue
		}
		if m.Role == protocol.RoleAssistant || m.Role == protocol.RoleSystem {
			return clipPreview(m.Text)
		}
	}
	return ""
}

func clipPreview(text string) string {
	flat := strings.Join(strings.Fields(text), " ")
	runes := []rune(flat)
	if len(runes) <= 180 {
		return flat
	}
	return string(runes[:179]) + "…"
}

// handleHook applies a hook event to session state and rings the phone when a
// turn completes.
func (d *Daemon) handleHook(event hook.Event) {
	if source.IsHelperFolder(event.Payload.Cwd) {
		return
	}
	state, hasState := event.State()
	hookDir := existingAbsDir(event.Payload.Cwd)

	d.mu.Lock()
	event.SessionID = d.canonicalHookSessionIDLocked(event)
	session, known := d.sessions[event.SessionID]
	if hasState && state == protocol.StateBusy && (!known || session.State != protocol.StateBusy) {
		d.startTurnLocked(event.SessionID)
	}
	changed := false
	cwdChanged := false
	if known && hasState && session.State != state {
		receivedAt := event.ReceivedAt
		if receivedAt == 0 {
			receivedAt = time.Now().UnixMilli()
		}
		lease := hookState{state: state, at: receivedAt, until: time.Now().Add(hookStateGrace)}
		if state == protocol.StateWaitingInput {
			lease.until = time.Now().Add(hookWaitingGrace)
		}
		d.hookStates[event.SessionID] = lease
		session.State = state
		session.LastActivityAt = event.ReceivedAt
		changed = true
	}
	if known && hookDir != "" && !sameDirPath(session.Cwd, hookDir) && !source.IsLinkedWorktreeOfMain(session.Cwd, hookDir) {
		if d.hookCwds == nil {
			d.hookCwds = map[string]hookCwd{}
		}
		d.hookCwds[event.SessionID] = hookCwd{cwd: hookDir, until: time.Now().Add(hookStateGrace)}
		session.Cwd = hookDir
		changed = true
		cwdChanged = true
	}
	if changed {
		d.sessions[event.SessionID] = session
	}
	d.mu.Unlock()

	if cwdChanged {
		var icon, project string
		if d.folderIcons != nil {
			icon = d.folderIcons.lookup(hookDir)
		}
		if d.projects != nil {
			project = d.projects.lookup(hookDir)
		}
		d.mu.Lock()
		if current, ok := d.sessions[event.SessionID]; ok && current.Cwd == hookDir {
			current.FolderIcon = icon
			current.Project = project
			d.sessions[event.SessionID] = current
			session = current
		}
		d.mu.Unlock()
	}

	// A hook can arrive before discovery has seen the session — a brand new
	// session fires SessionStart immediately. Report state anyway; the next
	// sweep fills in the rest.
	if (hasState || cwdChanged) && known {
		s := session
		_ = d.sink.Send(protocol.Event{Type: protocol.EvtSessionUpdate, Session: &s})
	}

	if event.IsTurnComplete() {
		name := session.Name
		if name == "" {
			name = "agent"
		}
		d.scheduleHookTurn(protocol.Event{
			Type:        protocol.EvtTurnComplete,
			SessionID:   event.SessionID,
			SessionName: name,
			Preview:     event.Preview(),
		})
	}
}

// applyHookStateLocked reconciles a polled snapshot with a newer hook event.
// d.mu must be held by the caller.
func (d *Daemon) applyHookStateLocked(session protocol.Session, now time.Time) protocol.Session {
	latest, ok := d.hookStates[session.ID]
	if !ok {
		return session
	}
	// A session Agentman runs through an agent's ACP server knows its own
	// state from the server; a hook only says it later, and less.
	if session.Kind == protocol.KindKiro && session.Inject == protocol.InjectAPI {
		delete(d.hookStates, session.ID)
		return session
	}
	// A parsed question is more specific than Claude's ambiguous Stop=idle
	// hook. Never hide it behind an older lifecycle state.
	if session.Question != nil || session.State == protocol.StateWaitingInput {
		if latest.state != protocol.StateWaitingInput {
			delete(d.hookStates, session.ID)
		}
		return session
	}
	// For a session we can see into, the pane settles what the hook could not.
	// Discovery parses any prompt actually on screen, so reaching here — no
	// question, on a tmux-backed session — means the notification was the idle
	// kind rather than a real block. Believing it would show "needs you" with
	// nothing to answer.
	if latest.state == protocol.StateWaitingInput && session.Inject == protocol.InjectTmux {
		delete(d.hookStates, session.ID)
		return session
	}
	if session.LastActivityAt > latest.at {
		delete(d.hookStates, session.ID)
		return session
	}
	if session.State == latest.state {
		if latest.state != protocol.StateWaitingInput {
			delete(d.hookStates, session.ID)
		}
		return session
	}
	if !latest.until.After(now) {
		delete(d.hookStates, session.ID)
		return session
	}
	session.State = latest.state
	session.LastActivityAt = max(session.LastActivityAt, latest.at)
	return session
}

// applyHookCwds reconciles discovered sessions with recent hook cwd updates so
// a directory switch reported by a hook is not briefly reverted before
// discovery observes it.
func (d *Daemon) applyHookCwds(found []protocol.Session, now time.Time) {
	d.mu.Lock()
	defer d.mu.Unlock()
	if len(d.hookCwds) == 0 {
		return
	}
	for i := range found {
		lease, ok := d.hookCwds[found[i].ID]
		if !ok {
			continue
		}
		if sameDirPath(found[i].Cwd, lease.cwd) || !lease.until.After(now) || existingAbsDir(lease.cwd) == "" {
			delete(d.hookCwds, found[i].ID)
			continue
		}
		found[i].Cwd = lease.cwd
	}
}

func existingAbsDir(raw string) string {
	if raw == "" || !filepath.IsAbs(raw) {
		return ""
	}
	cleaned := filepath.Clean(raw)
	info, err := os.Stat(cleaned)
	if err != nil || !info.IsDir() {
		return ""
	}
	return cleaned
}

func sameDirPath(a, b string) bool {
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
	return false
}

// canonicalHookSessionIDLocked maps an agent-native hook id onto the stable
// app-visible session id. Codex tmux sessions are deliberately keyed by pane
// before their rollout exists, so the hook reports codex:<thread> while the
// phone knows codex:tmux-<pane>. NativeID is the bridge between the two.
// d.mu must be held by the caller.
func (d *Daemon) canonicalHookSessionIDLocked(event hook.Event) string {
	if _, known := d.sessions[event.SessionID]; known {
		return event.SessionID
	}
	_, nativeID, ok := strings.Cut(event.SessionID, ":")
	if !ok || nativeID == "" {
		return event.SessionID
	}
	for id, session := range d.sessions {
		if session.Kind == event.Kind && session.NativeID == nativeID {
			return id
		}
	}
	return event.SessionID
}

func (d *Daemon) scheduleHookTurn(event protocol.Event) {
	d.mu.Lock()
	delay := d.turnDelay
	generation := d.ensureTurnLocked(event.SessionID)
	// Codex exposes only a completion hook. When polling never catches its busy
	// state, each delivered notify callback is the only evidence of a new turn.
	// Claude has UserPromptSubmit and must instead keep duplicate Stop hooks on
	// the same generation.
	if state := d.turns[event.SessionID]; event.SessionID != "" &&
		strings.HasPrefix(event.SessionID, string(protocol.KindCodex)+":") && state.notified {
		d.startTurnLocked(event.SessionID)
		generation = d.turns[event.SessionID].generation
	}
	if previous, ok := d.pendingTurns[event.SessionID]; ok {
		previous.timer.Stop()
	}
	if delay <= 0 {
		delete(d.pendingTurns, event.SessionID)
		d.mu.Unlock()
		d.finishHookTurn(event, nil, generation, 0)
		return
	}
	token := new(byte)
	timer := time.AfterFunc(delay, func() { d.finishHookTurn(event, token, generation, 0) })
	d.pendingTurns[event.SessionID] = pendingTurn{
		timer: timer, token: token, generation: generation, attempt: 0,
	}
	d.mu.Unlock()
}

func (d *Daemon) finishHookTurn(
	event protocol.Event,
	token *byte,
	generation uint64,
	attempt int,
) {
	d.mu.Lock()
	if token != nil {
		pending, ok := d.pendingTurns[event.SessionID]
		if !ok || pending.token != token || pending.generation != generation ||
			pending.attempt != attempt {
			d.mu.Unlock()
			return
		}
	}
	delete(d.pendingTurns, event.SessionID)
	session, known := d.sessions[event.SessionID]
	if known && (session.State == protocol.StateWaitingInput || session.Question != nil) {
		d.mu.Unlock()
		return
	}
	d.mu.Unlock()

	// Claude's Stop hook is ambiguous: it also fires when AskUserQuestion opens.
	// Whole-registry discovery can be delayed by an unrelated API adapter, so
	// inspect this one terminal pane directly before announcing completion.
	if strings.HasPrefix(event.SessionID, string(protocol.KindClaude)+":") {
		inspectCtx, cancel := context.WithTimeout(context.Background(), discoverInterval)
		question, inspectErr := d.registry.CurrentQuestion(inspectCtx, event.SessionID)
		cancel()
		if inspectErr != nil {
			if attempt < maxHookQuestionInspectionRetries {
				d.retryHookQuestionInspection(event, generation, attempt+1)
			}
			// Never translate "could not inspect" into "definitely finished".
			return
		}
		if question != nil {
			d.mu.Lock()
			current, stillKnown := d.sessions[event.SessionID]
			state := d.turns[event.SessionID]
			// The pane inspection is asynchronous. A new turn may have begun
			// while it was in flight; never let an old question overwrite that
			// newer busy state.
			stillCurrent := state.generation == generation && !state.notified
			if stillKnown && stillCurrent {
				current.Question = question
				current.State = protocol.StateWaitingInput
				// Held to the bounds a sweep applies, because this goes to the
				// phone directly rather than through one.
				if normalized := normalizeDiscoveredSessions([]protocol.Session{current}); len(normalized) == 1 {
					current = normalized[0]
				}
				d.sessions[event.SessionID] = current
			}
			d.mu.Unlock()
			if stillKnown && stillCurrent {
				_ = d.sink.Send(protocol.Event{Type: protocol.EvtSessionUpdate, Session: &current})
			}
			return
		}
	}

	d.mu.Lock()
	// Discovery may have completed while the targeted pane check was running.
	// Reconcile that newer snapshot before claiming the completion generation.
	session, known = d.sessions[event.SessionID]
	if known && (session.State == protocol.StateWaitingInput || session.Question != nil) {
		d.mu.Unlock()
		return
	}
	// Claim the generation only for a real completion. A suppressed question must
	// not silence the completion notification for the next actual turn.
	claimed := d.claimTurnLocked(event.SessionID, generation)
	d.mu.Unlock()
	if !claimed {
		return
	}
	// Claude's Stop hook carries the closing words and Codex's notify does
	// too, but not every agent's does. Without them the notification says
	// only that something finished, so read them from the transcript the
	// way a completion found by polling does.
	if event.Preview == "" {
		ctx, cancel := context.WithTimeout(context.Background(), hookPreviewTimeout)
		event.Preview = d.latestPreview(ctx, event.SessionID)
		cancel()
	}
	_ = d.sink.Send(event)
	d.alertTurnComplete(event)
}

// hookPreviewTimeout bounds the transcript read that fills a hook's missing
// preview. A late notification is worse than one without the agent's words.
const hookPreviewTimeout = 2 * time.Second

func (d *Daemon) retryHookQuestionInspection(
	event protocol.Event,
	generation uint64,
	attempt int,
) {
	d.mu.Lock()
	state := d.turns[event.SessionID]
	if state.generation != generation || state.notified {
		d.mu.Unlock()
		return
	}
	if previous, ok := d.pendingTurns[event.SessionID]; ok {
		previous.timer.Stop()
	}
	token := new(byte)
	delay := d.questionRetryDelay
	if delay <= 0 {
		delay = discoverInterval
	}
	timer := time.AfterFunc(delay, func() {
		d.finishHookTurn(event, token, generation, attempt)
	})
	d.pendingTurns[event.SessionID] = pendingTurn{
		timer: timer, token: token, generation: generation, attempt: attempt,
	}
	d.mu.Unlock()
}

func (d *Daemon) startTurnLocked(sessionID string) uint64 {
	state := d.turns[sessionID]
	state.generation++
	state.notified = false
	state.startedAt = time.Now()
	d.turns[sessionID] = state
	return state.generation
}

func (d *Daemon) ensureTurnLocked(sessionID string) uint64 {
	state := d.turns[sessionID]
	if state.generation == 0 {
		return d.startTurnLocked(sessionID)
	}
	return state.generation
}

func (d *Daemon) claimTurnLocked(sessionID string, generation uint64) bool {
	state := d.turns[sessionID]
	if state.generation != generation || state.notified {
		return false
	}
	state.notified = true
	d.turns[sessionID] = state
	return true
}

func (d *Daemon) stopPendingTurns() {
	d.mu.Lock()
	for id, pending := range d.pendingTurns {
		pending.timer.Stop()
		delete(d.pendingTurns, id)
	}
	d.mu.Unlock()
}

// Handle answers one request from the app.
func (d *Daemon) Handle(ctx context.Context, req protocol.Request) protocol.Event {
	return d.HandleFrom(ctx, "local", req)
}

// HandleFrom answers one request and attributes subscription state to the app
// connection that sent it. Without that identity, one phone leaving a screen
// could unsubscribe a second phone that was still watching the same session.
func (d *Daemon) HandleFrom(
	ctx context.Context,
	subscriberID string,
	req protocol.Request,
) protocol.Event {
	// The manager's requests are about the conversation with it, not about a
	// session, so they skip the session checks below.
	if manager := d.managerHook(); manager != nil && manager.Handles(req.Type) {
		// A phone's images reach the relay ahead of the message, as they do
		// for an agent; Agentman is handed their bytes, as the Mac sends them.
		if req.Type == protocol.ReqManagerSend && len(req.UploadIDs) > 0 {
			images, err := d.uploadedImages(ctx, req.UploadIDs, req.UploadKeys)
			if err != nil {
				return protocol.Event{Type: protocol.EvtError, Error: err.Error()}
			}
			req.Images = append(req.Images, images...)
			req.UploadIDs = nil
		}
		return manager.Handle(ctx, req)
	}
	if err := validateRequest(req); err != nil {
		if req.Type == protocol.ReqSendMessage || req.Type == protocol.ReqAnswer || req.Type == protocol.ReqMoveQuestion || req.Type == protocol.ReqCloseQuestion ||
			req.Type == protocol.ReqInterrupt || req.Type == protocol.ReqReviewArtifact ||
			req.Type == protocol.ReqSetMode || req.Type == protocol.ReqSetModel ||
			req.Type == protocol.ReqSendQueued {
			return protocol.Event{
				Type: protocol.EvtSendResult, SessionID: req.SessionID,
				ClientID: req.ClientID, Status: protocol.StatusFailed, Error: err.Error(),
			}
		}
		return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
	}
	// A message's images are collected from the relay before the session is
	// locked: that can take up to 30 seconds each, and Stop must not wait for
	// it.
	var attachmentPaths []string
	// A phone's switch to another agent, or question in a side chat, brings
	// its pictures the same way.
	if (req.Type == protocol.ReqSendMessage || req.Type == protocol.ReqResumeSession ||
		req.Type == protocol.ReqSwitchAgent || req.Type == protocol.ReqStartSideChat) && len(req.UploadIDs) > 0 {
		saved, saveErr := d.saveAttachments(ctx, req.SessionID, req.UploadIDs, req.UploadKeys)
		if saveErr != nil && req.Type != protocol.ReqSendMessage {
			return protocol.Event{
				Type: protocol.EvtError, SessionID: req.SessionID,
				ClientID: req.ClientID, Error: saveErr.Error(),
			}
		}
		if saveErr != nil {
			return protocol.Event{
				Type: protocol.EvtSendResult, SessionID: req.SessionID,
				ClientID: req.ClientID, Status: protocol.StatusFailed,
				Error: saveErr.Error(),
			}
		}
		attachmentPaths = saved
	}
	// The Mac app sends its images with the message rather than through the
	// relay; they are filed the same way and reach the agent the same way.
	if (req.Type == protocol.ReqSendMessage || req.Type == protocol.ReqSwitchAgent || req.Type == protocol.ReqResumeSession) && len(req.Images) > 0 {
		saved, saveErr := d.saveInlineImages(req.SessionID, req.Images)
		if saveErr != nil {
			if req.Type != protocol.ReqSendMessage {
				return protocol.Event{
					Type: protocol.EvtError, SessionID: req.SessionID,
					ClientID: req.ClientID, Error: saveErr.Error(),
				}
			}
			return protocol.Event{
				Type: protocol.EvtSendResult, SessionID: req.SessionID,
				ClientID: req.ClientID, Status: protocol.StatusFailed,
				Error: saveErr.Error(),
			}
		}
		attachmentPaths = append(attachmentPaths, saved...)
	}
	if requestMutatesSession(req.Type) {
		lock := d.actionLock(req.SessionID)
		lock.Lock()
		defer lock.Unlock()
	}

	switch req.Type {
	case protocol.ReqListSessions:
		return d.sessionsEvent(d.snapshot())

	case protocol.ReqListDirectories:
		names, err := listLaunchDirectories(req.Path)
		if err != nil {
			return protocol.Event{Type: protocol.EvtError, Error: err.Error()}
		}
		event := protocol.Event{
			Type: protocol.EvtDirectories, Path: req.Path, Directories: names,
			Folders: d.annotateDirectories(ctx, req.Path, names),
		}
		// Choosing a project's picture: the pictures beside the folders.
		if req.WithPictures {
			if event.Pictures, _ = listLaunchPictures(req.Path); event.Pictures == nil {
				event.Pictures = []string{}
			}
		}
		return event

	case protocol.ReqReadPicture:
		picture, err := readLaunchPicture(ctx, req.Path, req.Size)
		if err != nil {
			return protocol.Event{Type: protocol.EvtError, Path: req.Path, Error: err.Error()}
		}
		return protocol.Event{Type: protocol.EvtPicture, Path: req.Path, Picture: &picture}

	case protocol.ReqListFolders:
		folders, err := d.listFolders(ctx)
		if err != nil && folders == nil {
			return protocol.Event{Type: protocol.EvtError, Error: err.Error()}
		}
		return protocol.Event{Type: protocol.EvtFolders, Folders: folders}

	case protocol.ReqDirectorySessions:
		sessions, dir, err := d.directorySessions(ctx, req.Path)
		if err != nil {
			return protocol.Event{Type: protocol.EvtError, Error: err.Error()}
		}
		if sessions == nil {
			sessions = []protocol.Session{} // an empty folder is [], not absent
		}
		// Remembered so resuming one of them names a session the daemon
		// itself found, rather than trusting a kind and a directory sent up
		// from the phone.
		d.folders.remember(sessions)
		return protocol.Event{Type: protocol.EvtDirectorySessions, Path: dir, Sessions: sessions}

	case protocol.ReqResumeSession:
		var message *resumeMessage
		if req.Text != "" || len(attachmentPaths) > 0 {
			// A retried request must not tell the agent twice.
			d.mu.Lock()
			told := d.launches[req.ClientID]
			d.mu.Unlock()
			if told != "" {
				return protocol.Event{Type: protocol.EvtSessionStarted, SessionID: told, ClientID: req.ClientID}
			}
			message = &resumeMessage{text: req.Text, paths: attachmentPaths}
			if session, ok := d.resumable(req.SessionID); ok {
				message.text = d.appendMentionContext(ctx, session.Cwd, req.Text, req.References)
			}
		}
		id, err := d.resumeSession(ctx, req.SessionID, message)
		if err != nil {
			return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, ClientID: req.ClientID, Error: err.Error()}
		}
		if message != nil {
			d.mu.Lock()
			d.launches[req.ClientID] = id
			d.mu.Unlock()
		}
		return protocol.Event{Type: protocol.EvtSessionStarted, SessionID: id, ClientID: req.ClientID}

	case protocol.ReqLibrary:
		current := d.Library()
		return protocol.Event{Type: protocol.EvtLibrary, Library: &current}

	case protocol.ReqRemoveProject:
		return d.removeProject(req.Path)

	case protocol.ReqHandoffSession:
		id, err := d.handoffSession(ctx, req.SessionID)
		if err != nil {
			return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
		}
		return protocol.Event{Type: protocol.EvtSessionStarted, SessionID: id}

	case protocol.ReqReleaseSession:
		if err := d.registry.Release(ctx, req.SessionID, req.Stop); err != nil {
			return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
		}
		return protocol.Event{Type: protocol.EvtSessionReleased, SessionID: req.SessionID}

	case protocol.ReqEndSession:
		_, closes := d.registry.PaneFor(req.SessionID)
		d.mu.Lock()
		ending, running := d.sessions[req.SessionID]
		d.mu.Unlock()
		// A paused session has nothing to stop: it only joins the closed.
		if !running {
			if closed, err := d.closeSaved(req.SessionID); closed {
				if err != nil {
					return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
				}
				return protocol.Event{Type: protocol.EvtSessionEnded, SessionID: req.SessionID}
			}
		}
		if err := d.endSession(ctx, req.SessionID); err != nil {
			return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
		}
		d.noteEnded(ending)
		return protocol.Event{Type: protocol.EvtSessionEnded, SessionID: req.SessionID, Closed: closes}

	case protocol.ReqCreateDirectory:
		created, err := createLaunchDirectory(req.Path)
		if err != nil {
			return protocol.Event{Type: protocol.EvtError, Error: err.Error()}
		}
		// Answered with the parent's listing, so the new folder is simply
		// there to tap rather than something the phone has to splice in.
		parent := path.Dir(created)
		if parent == "." {
			parent = ""
		}
		names, err := listLaunchDirectories(parent)
		if err != nil {
			return protocol.Event{Type: protocol.EvtError, Error: err.Error()}
		}
		return protocol.Event{
			Type: protocol.EvtDirectories, Path: parent, Directories: names,
			Folders: d.annotateDirectories(ctx, parent, names),
		}

	case protocol.ReqStartSession:
		id, err := d.startLocalSession(ctx, req)
		if err != nil {
			return protocol.Event{Type: protocol.EvtError, Error: err.Error()}
		}
		return protocol.Event{Type: protocol.EvtSessionStarted, SessionID: id}

	case protocol.ReqFetchMessages:
		limit := req.Limit
		if limit <= 0 || limit > maxPageMessages {
			limit = maxPageMessages
		}
		if page, handled, err := d.fetchStitchedMessages(ctx, req.SessionID, req.Before, limit); handled {
			if err != nil {
				return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
			}
			d.seen.record(req.SessionID, page.Messages)
			describeTools(page.Messages)
			return fitMessageEvent(protocol.Event{Type: protocol.EvtPage, Page: &page})
		}
		page, err := d.registry.Page(ctx, req.SessionID, req.Before, limit)
		// An ended conversation opened from a search may have been
		// forgotten since; naming it again is enough to read it.
		if err != nil && d.reopenFromSearch(ctx, req.SessionID) {
			page, err = d.registry.Page(ctx, req.SessionID, req.Before, limit)
		}
		if err != nil {
			return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
		}
		d.seen.record(req.SessionID, page.Messages)
		describeTools(page.Messages)
		event := protocol.Event{Type: protocol.EvtPage, Page: &page}
		return fitMessageEvent(event)

	case protocol.ReqFetchPrompts:
		page, err := d.prompts(ctx, req.SessionID, req.Before, req.Limit)
		if err != nil && d.reopenFromSearch(ctx, req.SessionID) {
			page, err = d.prompts(ctx, req.SessionID, req.Before, req.Limit)
		}
		if err != nil {
			return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
		}
		return fitMessageEvent(protocol.Event{Type: protocol.EvtPage, Page: &page})

	case protocol.ReqSubscribe:
		if err := d.startFollow(subscriberID, req.SessionID); err != nil {
			return protocol.Event{Type: protocol.EvtError, SessionID: req.SessionID, Error: err.Error()}
		}
		return protocol.Event{}

	case protocol.ReqUnsubscribe:
		d.stopFollow(subscriberID, req.SessionID)
		return protocol.Event{}

	case protocol.ReqRegisterPush:
		d.mu.Lock()
		sender := d.push
		d.mu.Unlock()
		if sender == nil || sender.Store == nil {
			return protocol.Event{
				Type:  protocol.EvtError,
				Error: "daemon: push notifications are not configured on this machine",
			}
		}
		var prefs *push.Prefs
		if notify := req.Notify; notify != nil {
			prefs = &push.Prefs{Finished: notify.Finished, NeedsYou: notify.NeedsYou,
				Agentman: push.DefaultPrefs.Agentman, Agents: push.DefaultPrefs.Agents}
			if len(notify.SourceID) == 16 {
				prefs.SourceID = notify.SourceID
			}
			if notify.Agentman != nil {
				prefs.Agentman = *notify.Agentman
			}
			if notify.Agents != nil {
				prefs.Agents = *notify.Agents
			}
		}
		if _, err := sender.Store.RegisterFor(req.PushToken, prefs, tokenOf(subscriberID)); err != nil {
			return protocol.Event{Type: protocol.EvtError, Error: err.Error()}
		}
		return protocol.Event{}

	case protocol.ReqSendMessage:
		d.mu.Lock()
		current, known := d.sessions[req.SessionID]
		d.mu.Unlock()
		if known && current.Question != nil {
			return protocol.Event{
				Type: protocol.EvtSendResult, SessionID: req.SessionID,
				ClientID: req.ClientID, Status: protocol.StatusFailed,
				Error: "daemon: answer the pending question before sending a message",
			}
		}
		cwd := current.Cwd
		if cwd == "" {
			if s, ok := d.resolveParentSession(ctx, req.SessionID); ok {
				cwd = s.Cwd
			}
		}
		text := d.appendMentionContext(ctx, cwd, req.Text, req.References)
		mode, err := d.deliver(ctx, req.SessionID, text, attachmentPaths)
		result := protocol.Event{
			Type:      protocol.EvtSendResult,
			SessionID: req.SessionID,
			ClientID:  req.ClientID,
			Status:    protocol.StatusDelivered,
		}
		switch {
		case err != nil:
			result.Status = protocol.StatusFailed
			result.Error = err.Error()
		case mode == protocol.InjectHook:
			// Not delivered — held until the current turn ends. The app must
			// show this distinctly rather than as a sent message.
			result.Status = protocol.StatusQueued
		}
		return result

	case protocol.ReqAnswer:
		answer := protocol.QuestionAnswer{
			QuestionID: req.QuestionID,
			OptionKey:  req.OptionKey,
			Options:    req.OptionKeys,
			Text:       req.AnswerText,
		}
		if err := d.registry.Answer(ctx, req.SessionID, answer); err != nil {
			return protocol.Event{
				Type: protocol.EvtSendResult, SessionID: req.SessionID,
				ClientID: req.ClientID, Status: protocol.StatusFailed, Error: err.Error(),
			}
		}
		d.managerAnswered(req)
		// The next discovery sweep clears the question and updates the state,
		// so nothing else has to be reported here.
		return protocol.Event{
			Type: protocol.EvtSendResult, SessionID: req.SessionID,
			ClientID: req.ClientID, Status: protocol.StatusDelivered,
		}

	case protocol.ReqMoveQuestion:
		if err := d.registry.MoveQuestion(ctx, req.SessionID, req.QuestionID, req.Step); err != nil {
			return protocol.Event{
				Type: protocol.EvtSendResult, SessionID: req.SessionID,
				ClientID: req.ClientID, Status: protocol.StatusFailed, Error: err.Error(),
			}
		}
		// The next sweep shows the question it moved to.
		return protocol.Event{
			Type: protocol.EvtSendResult, SessionID: req.SessionID,
			ClientID: req.ClientID, Status: protocol.StatusDelivered,
		}

	case protocol.ReqCloseQuestion:
		if err := d.registry.CloseQuestion(ctx, req.SessionID, req.QuestionID); err != nil {
			return protocol.Event{
				Type: protocol.EvtSendResult, SessionID: req.SessionID,
				ClientID: req.ClientID, Status: protocol.StatusFailed, Error: err.Error(),
			}
		}
		return protocol.Event{
			Type: protocol.EvtSendResult, SessionID: req.SessionID,
			ClientID: req.ClientID, Status: protocol.StatusDelivered,
		}

	case protocol.ReqInterrupt:
		if err := d.registry.Interrupt(ctx, req.SessionID); err != nil {
			return protocol.Event{
				Type: protocol.EvtSendResult, SessionID: req.SessionID,
				ClientID: req.ClientID, Status: protocol.StatusFailed, Error: err.Error(),
			}
		}
		return protocol.Event{
			Type: protocol.EvtSendResult, SessionID: req.SessionID,
			ClientID: req.ClientID, Status: protocol.StatusDelivered,
		}

	case protocol.ReqSendQueued:
		if err := d.registry.SendQueued(ctx, req.SessionID); err != nil {
			return protocol.Event{
				Type: protocol.EvtSendResult, SessionID: req.SessionID,
				ClientID: req.ClientID, Status: protocol.StatusFailed, Error: err.Error(),
			}
		}
		return protocol.Event{
			Type: protocol.EvtSendResult, SessionID: req.SessionID,
			ClientID: req.ClientID, Status: protocol.StatusDelivered,
		}

	case protocol.ReqOpenServer:
		return d.openServer(ctx, req.SessionID, req.Port)

	case protocol.ReqCloseServer:
		d.closeServer(req.SessionID, req.Port)
		return protocol.Event{}

	case protocol.ReqStopServer:
		return d.stopServer(ctx, req.SessionID, req.Port)

	case protocol.ReqListFiles, protocol.ReqReadFile, protocol.ReqListChanges, protocol.ReqFileDiff,
		protocol.ReqReadFileChunk:
		return d.workspace(ctx, req)

	case protocol.ReqListCommits, protocol.ReqCommitFiles, protocol.ReqCommitDiff,
		protocol.ReqListBranches:
		return d.history(ctx, req)

	case protocol.ReqGitStatus, protocol.ReqGitCommit, protocol.ReqGitPush, protocol.ReqGitCreatePR:
		return d.gitAction(ctx, req)

	case protocol.ReqUndoChange:
		return d.undoChange(req)

	case protocol.ReqUndoFile:
		return d.undoFile(ctx, req)

	case protocol.ReqReviewGuide:
		return d.reviewGuide(ctx, req)

	case protocol.ReqCreateWorktree, protocol.ReqListWorktrees, protocol.ReqRemoveWorktree:
		return d.worktrees(ctx, req)

	case protocol.ReqUsage:
		return d.usageSummary(ctx, req)

	case protocol.ReqLimits:
		return d.planLimits(ctx, req)

	case protocol.ReqSearch:
		return d.searchEvent(ctx, req)

	case protocol.ReqRenameSession:
		return d.renameSession(req)

	case protocol.ReqSetAgentAlerts:
		return d.setAgentAlerts(req)

	case protocol.ReqReadSeenFile:
		return d.readSeenFile(ctx, req)

	case protocol.ReqReadSeenFileChunk:
		return d.readSeenFileChunk(ctx, req)

	case protocol.ReqListArtifacts:
		return d.listArtifacts(ctx, req)

	case protocol.ReqReadArtifact:
		return d.readArtifact(ctx, req)

	case protocol.ReqReviewArtifact:
		return d.reviewArtifact(ctx, req)

	case protocol.ReqSetMode, protocol.ReqSetModel:
		return d.switchSession(ctx, req)

	case protocol.ReqListCommands:
		return d.listCommands(ctx, req)

	case protocol.ReqCommandPanel:
		return d.commandPanel(ctx, req)

	case protocol.ReqFindFiles:
		return d.findFiles(ctx, req)

	case protocol.ReqListPRs:
		return d.listPRs(ctx, req)

	case protocol.ReqAttachFile:
		return d.attachFile(req)

	case protocol.ReqStartSideChat:
		return withUploads(d.startRelatedSession(ctx, req, protocol.RelationSide, attachmentPaths), attachmentPaths)

	case protocol.ReqForkSession:
		return d.startRelatedSession(ctx, req, protocol.RelationFork, nil)

	case protocol.ReqSwitchAgent:
		return withUploads(d.switchAgentInPlace(ctx, req, attachmentPaths), attachmentPaths)

	default:
		return protocol.Event{Type: protocol.EvtError, Error: "unsupported request: " + string(req.Type)}
	}
}

func requestMutatesSession(kind protocol.RequestType) bool {
	return kind == protocol.ReqSendMessage || kind == protocol.ReqAnswer || kind == protocol.ReqMoveQuestion || kind == protocol.ReqCloseQuestion ||
		kind == protocol.ReqInterrupt || kind == protocol.ReqStartSession ||
		kind == protocol.ReqStartSideChat || kind == protocol.ReqForkSession || kind == protocol.ReqSwitchAgent ||
		// Resume and end start or stop a process. Run concurrently, two resumes
		// of one session each launched their own.
		kind == protocol.ReqResumeSession || kind == protocol.ReqEndSession || kind == protocol.ReqReleaseSession ||
		kind == protocol.ReqHandoffSession ||
		kind == protocol.ReqReviewArtifact || kind == protocol.ReqSetMode || kind == protocol.ReqSetModel ||
		// After a send, in order, so a message just sent is in the queue
		// before the keys that send the queue are pressed.
		kind == protocol.ReqSendQueued
}

func (d *Daemon) actionLock(sessionID string) *sync.Mutex {
	// FNV-1a, inlined to keep this hot path allocation-free.
	const (
		offset64 = uint64(14695981039346656037)
		prime64  = uint64(1099511628211)
	)
	hash := offset64
	for index := range len(sessionID) {
		hash ^= uint64(sessionID[index])
		hash *= prime64
	}
	return &d.actionLocks[hash%actionLockStripes]
}

const (
	maxSessionIDBytes = 512
	maxCursorBytes    = 4096
	maxMessageBytes   = 64 * 1024
	// Images one message may carry. The relay holds ten per account at a time,
	// so this is about what a single message can reasonably be about rather
	// than about capacity.
	maxUploadIDs      = 4
	maxUploadIDBytes  = 64
	maxOptionKeyBytes = 4096
	maxClientIDBytes  = 256
	// The relay accepts a 4 MiB websocket frame. Keep normalized events below
	// that ceiling with room for the envelope and JSON escaping. Without this,
	// one unusually long assistant response makes the relay close the daemon
	// connection and the phone appears to go mysteriously offline.
	maxEventBytes       = 3 << 20
	maxPageMessages     = 40
	maxWireMessageBytes = 256 << 10
	maxWireToolBytes    = 32 << 10
	maxWireSessions     = 512
	maxWireOptions      = 64
	// These caps also account for JSON's worst-case six-byte escaping of one
	// control byte. A single normalized session_update, including 64 full
	// options, must remain below maxEventBytes—not only aggregate lists.
	maxWireNameBytes    = 2 << 10
	maxWirePathBytes    = 8 << 10
	maxWirePromptBytes  = 8 << 10
	maxWireDetailBytes  = 16 << 10
	maxWireOptionBytes  = 1 << 10
	maxWirePreviewBytes = 2 << 10
	// A mode is a word or two from a footer. The app accepts 256 characters,
	// so this is well inside it in any script.
	maxWireModeBytes = 64
	// A limit's line is one sentence from the agent, about 80 bytes.
	maxWireLimitBytes = 240
	// The app accepts counts up to 100,000; nobody reviews more than this.
	maxWireArtifactCount = 10_000
)

const wireTruncation = "\n\n[output truncated by agentman]"

func validateRequest(req protocol.Request) error {
	requiresSession := req.Type == protocol.ReqSubscribe || req.Type == protocol.ReqUnsubscribe ||
		req.Type == protocol.ReqFetchMessages || req.Type == protocol.ReqFetchPrompts || req.Type == protocol.ReqSendMessage ||
		req.Type == protocol.ReqInterrupt || req.Type == protocol.ReqAnswer || req.Type == protocol.ReqMoveQuestion || req.Type == protocol.ReqCloseQuestion ||
		req.Type == protocol.ReqSendQueued ||
		req.Type == protocol.ReqOpenServer || req.Type == protocol.ReqCloseServer ||
		req.Type == protocol.ReqStopServer ||
		req.Type == protocol.ReqListFiles || req.Type == protocol.ReqReadFile ||
		req.Type == protocol.ReqListChanges || req.Type == protocol.ReqFileDiff ||
		req.Type == protocol.ReqReadSeenFile ||
		req.Type == protocol.ReqReadFileChunk || req.Type == protocol.ReqReadSeenFileChunk ||
		req.Type == protocol.ReqListArtifacts || req.Type == protocol.ReqReadArtifact ||
		req.Type == protocol.ReqReviewArtifact ||
		req.Type == protocol.ReqSetMode || req.Type == protocol.ReqSetModel ||
		req.Type == protocol.ReqListCommits || req.Type == protocol.ReqCommitFiles ||
		req.Type == protocol.ReqCommitDiff || req.Type == protocol.ReqListBranches ||
		req.Type == protocol.ReqRenameSession || req.Type == protocol.ReqSetAgentAlerts ||
		req.Type == protocol.ReqListCommands || req.Type == protocol.ReqCommandPanel ||
		// A new task's files/PRs/attachments are scoped by folder when there is no session yet.
		(req.Type == protocol.ReqFindFiles && req.Path == "") ||
		(req.Type == protocol.ReqListPRs && req.Path == "") ||
		(req.Type == protocol.ReqAttachFile && req.Path == "") ||
		req.Type == protocol.ReqStartSideChat || req.Type == protocol.ReqForkSession || req.Type == protocol.ReqSwitchAgent ||
		// Git runs in a folder named instead when no agent is in it, as the
		// editor's Changes asks.
		(isGitAction(req.Type) && req.Path == "") ||
		req.Type == protocol.ReqUndoChange || req.Type == protocol.ReqUndoFile ||
		req.Type == protocol.ReqReviewGuide
	if requiresSession && (req.SessionID == "" || len(req.SessionID) > maxSessionIDBytes) {
		return fmt.Errorf("daemon: invalid session id")
	}
	// The token is handed to a third-party API, so it is checked for shape here
	// rather than being forwarded on trust.
	if req.Type == protocol.ReqRegisterPush && !push.ValidToken(req.PushToken) {
		return fmt.Errorf("daemon: invalid push token")
	}
	if len(req.Before) > maxCursorBytes || len(req.ClientID) > maxClientIDBytes ||
		len(req.QuestionID) > maxClientIDBytes {
		return fmt.Errorf("daemon: request metadata is too large")
	}
	switch req.Type {
	case protocol.ReqListSessions, protocol.ReqSubscribe, protocol.ReqUnsubscribe,
		protocol.ReqFetchMessages, protocol.ReqFetchPrompts, protocol.ReqInterrupt, protocol.ReqSendQueued,
		protocol.ReqRegisterPush:
		return nil
	case protocol.ReqListDirectories:
		return validateLaunchPath(req.Path, true)
	case protocol.ReqReadPicture:
		return validatePicturePath(req.Path, req.Size)
	case protocol.ReqCreateDirectory:
		return validateLaunchPath(req.Path, false)
	case protocol.ReqListFolders:
		return nil
	case protocol.ReqDirectorySessions:
		return validateFolderPath(req.Path)
	case protocol.ReqResumeSession, protocol.ReqEndSession, protocol.ReqReleaseSession, protocol.ReqHandoffSession:
		if req.SessionID == "" || len(req.SessionID) > 512 {
			return fmt.Errorf("daemon: invalid session")
		}
		if req.Type != protocol.ReqResumeSession || (req.Text == "" && len(req.Images)+len(req.UploadIDs) == 0) {
			return nil
		}
		// A message to tell it as it reopens, held to what a message is.
		if req.ClientID == "" || len(req.ClientID) > maxClientIDBytes || len(req.Text) > maxMessageBytes ||
			containsTerminalControl(req.Text) || len(req.Images) > maxUploadIDs || len(req.UploadIDs) > maxUploadIDs {
			return fmt.Errorf("daemon: invalid message")
		}
		return validateMentionRefs(req.References)
	case protocol.ReqLibrary:
		return nil
	case protocol.ReqRemoveProject:
		if !filepath.IsAbs(req.Path) {
			return fmt.Errorf("daemon: invalid project")
		}
		return validateFolderPath(req.Path)
	case protocol.ReqStartSession:
		if req.ClientID == "" || validateLaunchPath(req.Path, false) != nil ||
			!isLaunchableKind(req.Kind) ||
			strings.TrimSpace(req.Text) == "" || len(req.Text) > maxMessageBytes ||
			containsTerminalControl(req.Text) {
			return fmt.Errorf("daemon: invalid session launch")
		}
		return validateMentionRefs(req.References)
	case protocol.ReqStartSideChat, protocol.ReqForkSession, protocol.ReqSwitchAgent:
		if req.ClientID == "" || len(req.Text) > maxMessageBytes || containsTerminalControl(req.Text) {
			return fmt.Errorf("daemon: invalid session launch")
		}
		if len(req.UploadIDs) > maxUploadIDs || len(req.UploadKeys) > maxUploadIDs {
			return fmt.Errorf("daemon: too many images on one message")
		}
		if req.Type == protocol.ReqSwitchAgent {
			if !isLaunchableKind(req.Kind) {
				return fmt.Errorf("daemon: choose an agent to switch to")
			}
			if len(req.Images) > maxUploadIDs {
				return fmt.Errorf("daemon: too many images on one message")
			}
			if req.Model != "" && !switchValue(req.Model, maxWireModelBytes) {
				return fmt.Errorf("daemon: invalid model")
			}
			return validateMentionRefs(req.References)
		} else if req.Kind != "" && !isLaunchableKind(req.Kind) {
			return fmt.Errorf("daemon: invalid agent kind")
		}
		return validateMentionRefs(req.References)
	case protocol.ReqOpenServer, protocol.ReqCloseServer, protocol.ReqStopServer:
		if req.Port < 1 || req.Port > 65535 {
			return fmt.Errorf("daemon: invalid server port")
		}
		return nil
	case protocol.ReqListFiles, protocol.ReqReadFile, protocol.ReqListChanges, protocol.ReqFileDiff,
		protocol.ReqReadFileChunk:
		if req.Offset < 0 || req.Offset > maxImageInput {
			return fmt.Errorf("daemon: invalid file offset")
		}
		if (req.Type == protocol.ReqListChanges || req.Type == protocol.ReqFileDiff) &&
			req.Scope != "" && req.Scope != "uncommitted" && req.Scope != "branch" {
			return fmt.Errorf("daemon: invalid diff scope")
		}
		_, err := workspacePath(req.Path, req.Type == protocol.ReqListFiles || req.Type == protocol.ReqListChanges)
		return err
	case protocol.ReqListCommits:
		if req.Offset < 0 || req.Offset > maxCommitOffset {
			return fmt.Errorf("daemon: invalid commit offset")
		}
		if req.Ref != "" && !validBranchRef(req.Ref) {
			return fmt.Errorf("daemon: that is not a branch")
		}
		return nil
	case protocol.ReqListBranches:
		return nil
	case protocol.ReqGitStatus, protocol.ReqGitCommit, protocol.ReqGitPush, protocol.ReqGitCreatePR:
		if req.SessionID == "" {
			if err := validateGitFolder(req.Path); err != nil {
				return err
			}
		}
		if req.Type == protocol.ReqGitCommit {
			return validateCommit(req.Text, req.Paths)
		}
		return nil
	case protocol.ReqUndoChange:
		return validateUndo(req)
	case protocol.ReqUndoFile:
		_, err := workspacePath(req.Path, false)
		return err
	case protocol.ReqReviewGuide:
		if req.Scope != "" && req.Scope != "uncommitted" && req.Scope != "branch" {
			return fmt.Errorf("daemon: invalid diff scope")
		}
		return nil
	case protocol.ReqCreateWorktree, protocol.ReqListWorktrees, protocol.ReqRemoveWorktree:
		return validateWorktree(req)
	case protocol.ReqUsage:
		return validateUsage(req)
	case protocol.ReqLimits:
		return nil
	case protocol.ReqSearch:
		return validateSearch(req)
	case protocol.ReqCommitFiles, protocol.ReqCommitDiff:
		if !commitHash.MatchString(req.Commit) {
			return fmt.Errorf("daemon: that is not a commit")
		}
		if req.Type == protocol.ReqCommitDiff {
			_, err := workspacePath(req.Path, false)
			return err
		}
		return nil
	case protocol.ReqReadSeenFile, protocol.ReqReadSeenFileChunk:
		if req.Offset < 0 || req.Offset > maxImageInput {
			return fmt.Errorf("daemon: invalid file offset")
		}
		if !strings.HasPrefix(req.Path, "/") || len(req.Path) > maxWirePathBytes {
			return fmt.Errorf("daemon: that is not an absolute path")
		}
		return nil
	case protocol.ReqSendMessage:
		// A message that is only images is a real message: "look at this".
		if strings.TrimSpace(req.Text) == "" && len(req.UploadIDs) == 0 && len(req.Images) == 0 {
			return fmt.Errorf("daemon: refusing to send an empty message")
		}
		if len(req.UploadIDs)+len(req.Images) > maxUploadIDs {
			return fmt.Errorf("daemon: too many images on one message")
		}
		for _, id := range req.UploadIDs {
			if id == "" || len(id) > maxUploadIDBytes {
				return fmt.Errorf("daemon: invalid image id")
			}
		}
		if len(req.Text) > maxMessageBytes {
			return fmt.Errorf("daemon: message exceeds %d bytes", maxMessageBytes)
		}
		if containsTerminalControl(req.Text) {
			return fmt.Errorf("daemon: message contains terminal control characters")
		}
		return validateMentionRefs(req.References)
	case protocol.ReqMoveQuestion:
		if req.QuestionID == "" || req.Step < 1 || req.Step > 16 {
			return fmt.Errorf("daemon: invalid question move")
		}
		return nil
	case protocol.ReqCloseQuestion:
		if req.QuestionID == "" {
			return fmt.Errorf("daemon: invalid question close")
		}
		return nil
	case protocol.ReqAnswer:
		if req.QuestionID == "" || len(req.OptionKeys) > 64 || len(req.AnswerText) > maxMessageBytes {
			return fmt.Errorf("daemon: invalid question answer")
		}
		total := len(req.OptionKey)
		for _, option := range req.OptionKeys {
			if option == "" || len(option) > maxOptionKeyBytes || containsTerminalControl(option) {
				return fmt.Errorf("daemon: invalid question answer")
			}
			total += len(option)
		}
		if len(req.OptionKey) > maxOptionKeyBytes || total > maxMessageBytes ||
			containsTerminalControl(req.OptionKey) || containsTerminalControl(req.AnswerText) ||
			(req.OptionKey == "" && len(req.OptionKeys) == 0 && strings.TrimSpace(req.AnswerText) == "") {
			return fmt.Errorf("daemon: invalid question answer")
		}
		return nil
	case protocol.ReqListArtifacts:
		return nil
	case protocol.ReqListCommands:
		return nil
	case protocol.ReqCommandPanel:
		return validCommandPanel(req)
	case protocol.ReqAttachFile:
		if req.SessionID == "" {
			if err := validateLaunchPath(req.Path, false); err != nil {
				return err
			}
		}
		return validFilePart(req)
	case protocol.ReqFindFiles, protocol.ReqListPRs:
		if len(req.Text) > maxMentionQueryBytes || containsTerminalControl(req.Text) {
			return fmt.Errorf("daemon: that is too long to look for")
		}
		if req.SessionID == "" {
			if err := validateLaunchPath(req.Path, false); err != nil {
				return err
			}
		}
		return nil
	case protocol.ReqRenameSession:
		if len(req.Text) > 4*maxSessionName {
			return fmt.Errorf("daemon: that name is too long")
		}
		return nil
	case protocol.ReqSetAgentAlerts:
		if req.Alerts == nil {
			return fmt.Errorf("daemon: say whether to turn the agent's alerts on or off")
		}
		return nil
	case protocol.ReqReadArtifact, protocol.ReqReviewArtifact:
		if !validArtifactName(req.Path) {
			return fmt.Errorf("daemon: that is not an artifact name")
		}
		if len(req.Text) > maxMessageBytes || containsTerminalControl(req.Text) {
			return fmt.Errorf("daemon: invalid review comment")
		}
		return nil
	case protocol.ReqSetMode:
		if !switchValue(req.Text, maxWireModeBytes) {
			return fmt.Errorf("daemon: invalid mode")
		}
		return nil
	case protocol.ReqSetModel:
		if !switchValue(req.Text, maxWireModelBytes) {
			return fmt.Errorf("daemon: invalid model")
		}
		return nil
	default:
		return fmt.Errorf("unsupported request: %s", req.Type)
	}
}

func isLaunchableKind(kind protocol.Kind) bool {
	return kind == protocol.KindClaude || kind == protocol.KindCodex ||
		kind == protocol.KindCursorCLI || kind == protocol.KindOpenCode ||
		kind == protocol.KindKiro || kind == protocol.KindAntigravity ||
		kind == protocol.KindMuse
}

func containsTerminalControl(text string) bool {
	for _, character := range text {
		if character == '\n' || character == '\t' {
			continue
		}
		if unicode.IsControl(character) || isBidiControl(character) {
			return true
		}
	}
	return false
}

// isBidiControl reports the bidirectional embeddings, overrides and isolates.
// They make text display in a different order from the bytes that are typed,
// so what the phone showed could differ from what the agent received.
// Unicode files them under Cf (format), which IsControl does not cover. The
// rest of Cf stays allowed on purpose: the joiners inside emoji sequences,
// the non-joiner Persian spelling needs, and the tags of subdivision flags
// are all Cf too.
func isBidiControl(character rune) bool {
	return (character >= '\u202A' && character <= '\u202E') ||
		(character >= '\u2066' && character <= '\u2069')
}

func (d *Daemon) snapshot() []protocol.Session {
	d.mu.Lock()
	defer d.mu.Unlock()
	// Always non-nil: Go marshals a nil slice as JSON null, which a client
	// expecting an array will crash on.
	out := make([]protocol.Session, 0, len(d.sessions))
	for _, session := range d.sessions {
		out = append(out, session)
	}
	source.SortSessions(out)
	return fitSessionList(out)
}

func normalizeDiscoveredSessions(found []protocol.Session) []protocol.Session {
	if len(found) > maxWireSessions {
		found = found[:maxWireSessions]
	}
	normalized := make([]protocol.Session, 0, len(found))
	for _, session := range found {
		if session.ID == "" || len(session.ID) > maxSessionIDBytes ||
			len(session.NativeID) > maxSessionIDBytes {
			continue
		}
		// Every app requires a native id, and rejects the whole list over one
		// session without it: one Antigravity pane sitting on its first-run
		// trust prompt, before agy has made a conversation, took every idle
		// agent off the phone's board. A session with no id of its own yet is
		// still a session; it gets the part of its agentman id after the kind.
		if session.NativeID == "" {
			session.NativeID = strings.TrimPrefix(session.ID, string(session.Kind)+":")
		}
		cleanedName := strings.TrimSpace(parser.StripAgentmanWrappers(session.Name))
		if cleanedName == "" && session.Name != "" {
			if base := filepath.Base(session.Cwd); base != "" && base != "." && base != string(filepath.Separator) {
				cleanedName = base
			} else {
				cleanedName = string(session.Kind)
			}
		}
		if cleanedName != "" {
			session.Name = cleanedName
		}
		if len(session.Queued) > 0 {
			cleanedQueued := make([]string, 0, len(session.Queued))
			for _, q := range session.Queued {
				stripped := strings.TrimSpace(parser.StripAgentmanWrappers(q))
				if stripped == "" {
					if strings.Contains(q, "<agentman-handoff") {
						stripped = "Handing off context…"
					} else {
						continue
					}
				}
				cleanedQueued = append(cleanedQueued, stripped)
			}
			session.Queued = cleanedQueued
		}
		session.Name = truncateWireText(session.Name, maxWireNameBytes)
		session.Cwd = truncateWireText(session.Cwd, maxWirePathBytes)
		session.Model = truncateWireText(session.Model, maxWireNameBytes)
		normalizeSessionStatus(&session)
		if question := session.Question; question != nil {
			copyQuestion := *question
			copyQuestion.Notice = macOSNotice(question)
			unsupportedReason := ""
			// Question IDs are round-trip concurrency tokens and cannot be
			// truncated without making every answer fail the adapter's stale
			// question check. A source that cannot produce a bounded token does
			// not get to expose an unsafe, unanswerable question on the wire.
			if copyQuestion.ID == "" || len(copyQuestion.ID) > maxClientIDBytes {
				session.Question = nil
				if session.State == protocol.StateWaitingInput {
					session.State = protocol.StateIdle
				}
				normalized = append(normalized, session)
				continue
			}
			copyQuestion.Title = truncateWireText(copyQuestion.Title, maxWireNameBytes)
			copyQuestion.Prompt = truncateWireText(copyQuestion.Prompt, maxWirePromptBytes)
			copyQuestion.Detail = truncateWireText(copyQuestion.Detail, maxWireDetailBytes)
			options := copyQuestion.Options
			if len(options) > maxWireOptions {
				options = nil
				unsupportedReason = "This question has too many options to answer safely from the app. Answer it in the terminal."
			}
			copyQuestion.Options = make([]protocol.QuestionOption, 0, len(options))
			for _, option := range options {
				// Keys are round-tripped to the adapter and cannot be truncated.
				if option.Key == "" || len(option.Key) > maxOptionKeyBytes ||
					containsTerminalControl(option.Key) {
					unsupportedReason = "This question contains an option that cannot be represented safely in the app. Answer it in the terminal."
					continue
				}
				option.Label = truncateWireText(option.Label, maxWireOptionBytes)
				option.Description = truncateWireText(option.Description, maxWireOptionBytes)
				option.Preview = truncateWireText(option.Preview, maxWirePreviewBytes)
				copyQuestion.Options = append(copyQuestion.Options, option)
			}
			if unsupportedReason != "" {
				// A partial decision is worse than no remote decision: hidden checked
				// options could be silently changed when the visible subset is sent.
				// Empty, not nil: the app requires the list and dropped the whole
				// frame a null one arrived in.
				copyQuestion.Options = []protocol.QuestionOption{}
				copyQuestion.Custom = false
				copyQuestion.Multiple = false
				copyQuestion.Detail = truncateWireText(
					strings.TrimSpace(copyQuestion.Detail)+"\n\n"+unsupportedReason,
					maxWireDetailBytes,
				)
			}
			if len(copyQuestion.Options) == 0 && !copyQuestion.Custom && unsupportedReason == "" {
				session.Question = nil
				if session.State == protocol.StateWaitingInput {
					session.State = protocol.StateIdle
				}
			} else {
				session.Question = &copyQuestion
			}
		}
		normalized = append(normalized, session)
	}
	return normalized
}

// normalizeSessionStatus holds an adapter's mode, context and artifact
// counts to what the app accepts. The app checks every session in a list and
// refuses the whole list over one bad field, so a parser reading 104% off a
// footer must not be able to blank the board.
func normalizeSessionStatus(session *protocol.Session) {
	session.Mode = truncateUTF8(strings.TrimSpace(session.Mode), maxWireModeBytes, "")
	if containsTerminalControl(session.Mode) {
		session.Mode = ""
	}
	session.ContextPercent = min(max(session.ContextPercent, 0), 100)
	if session.Limit != nil {
		limit := *session.Limit
		limit.Text = truncateUTF8(strings.TrimSpace(limit.Text), maxWireLimitBytes, "")
		if limit.Text == "" || containsTerminalControl(limit.Text) {
			limit.Text = "Out of usage"
		}
		limit.ResetsAt, limit.At = max(limit.ResetsAt, 0), max(limit.At, 0)
		session.Limit = &limit
	}
	session.Artifacts = min(max(session.Artifacts, 0), maxWireArtifactCount)
	session.ArtifactsToReview = min(max(session.ArtifactsToReview, 0), session.Artifacts)
	session.Modes = switchList(session.Modes, maxWireModes, maxWireModeBytes)
	session.Models = switchList(session.Models, maxWireModels, maxWireModelBytes)
	if session.ModelScope != protocol.ModelScopeSession && session.ModelScope != protocol.ModelScopeDefault {
		session.ModelScope = ""
	}
}

func fitSessionList(sessions []protocol.Session) []protocol.Session {
	fitted := make([]protocol.Session, 0, len(sessions))
	// Leave room for the surrounding event/envelope and JSON escaping variance.
	remaining := maxEventBytes - 4096
	for _, session := range sessions {
		encoded, err := json.Marshal(session)
		if err != nil || len(encoded)+1 > remaining {
			continue
		}
		fitted = append(fitted, session)
		remaining -= len(encoded) + 1
	}
	return fitted
}

// startFollow begins live-tailing a session, if it is not already followed.
func (d *Daemon) startFollow(subscriberID, sessionID string) error {
	if subscriberID == "" {
		subscriberID = "local"
	}
	d.mu.Lock()
	if _, exists := d.sessions[sessionID]; !exists {
		// Not running (yet): an ended session opened from a folder, which the
		// phone may be about to reopen. Its tail starts when a sweep sees it.
		waited := d.waitLocked(subscriberID, sessionID)
		d.mu.Unlock()
		if !waited {
			return fmt.Errorf("daemon: cannot subscribe to unknown session %q", sessionID)
		}
		return nil
	}
	if existing, exists := d.follows[sessionID]; exists {
		existing.subscribers[subscriberID] = struct{}{}
		d.mu.Unlock()
		return nil
	}
	ctx, cancel := context.WithCancel(context.Background())
	handle := &follow{
		cancel: cancel, subscribers: map[string]struct{}{subscriberID: {}},
	}
	d.follows[sessionID] = handle
	d.mu.Unlock()

	messages := make(chan []protocol.Message, 8)
	go func() {
		// Retire only this tail. Cancelling by session id would be a race:
		// an app that resubscribes (React remounting a screen, or the user
		// navigating back and forth) produces subscribe → unsubscribe →
		// subscribe, and the first tail's cleanup would then cancel the
		// second one — leaving the app subscribed to a stream that had
		// already been shut down, receiving nothing.
		defer d.retireFollow(sessionID, handle)
		if err := d.registry.Follow(ctx, sessionID, messages); err != nil && ctx.Err() == nil {
			_ = d.sink.Send(protocol.Event{
				Type: protocol.EvtError, SessionID: sessionID, Error: err.Error(),
			})
		}
	}()
	go func() {
		for {
			select {
			case <-ctx.Done():
				return
			case batch := <-messages:
				d.clampLiveHandoffMessages(sessionID, batch)
				d.seen.record(sessionID, batch)
				describeTools(batch)
				for len(batch) > 0 {
					take := min(len(batch), maxPageMessages)
					event := protocol.Event{
						Type:      protocol.EvtMessages,
						SessionID: sessionID,
						Messages:  batch[:take],
					}
					_ = d.sink.Send(fitMessageEvent(event))
					batch = batch[take:]
				}
			}
		}
	}()
	return nil
}

// stopFollow ends whatever tail is currently running for a session.
func (d *Daemon) stopFollow(subscriberID, sessionID string) {
	if subscriberID == "" {
		subscriberID = "local"
	}
	d.mu.Lock()
	d.unwaitLocked(subscriberID, sessionID)
	handle, exists := d.follows[sessionID]
	if exists {
		delete(handle.subscribers, subscriberID)
		if len(handle.subscribers) == 0 {
			delete(d.follows, sessionID)
		} else {
			exists = false
		}
	}
	d.mu.Unlock()
	if exists {
		handle.cancel()
	}
}

// stopFollowAll ends a session's tail for every subscriber. When the session
// has only ended, its subscribers keep waiting for it: one reopened from the
// phone they are still looking at comes back under the same id.
func (d *Daemon) stopFollowAll(sessionID string, keepWaiting bool) {
	d.mu.Lock()
	handle, exists := d.follows[sessionID]
	delete(d.follows, sessionID)
	if exists && keepWaiting {
		for subscriber := range handle.subscribers {
			d.waitLocked(subscriber, sessionID)
		}
	}
	d.mu.Unlock()
	if exists {
		handle.cancel()
	}
}

// DisconnectSubscriber releases every follow owned by one app connection.
// PaneFor reports the tmux session a session's agent runs in, if Agentman
// started it in one.
func (d *Daemon) PaneFor(sessionID string) (string, bool) {
	return d.registry.PaneFor(sessionID)
}

func (d *Daemon) DisconnectSubscriber(subscriberID string) {
	if subscriberID == "" {
		return
	}
	d.mu.Lock()
	for sessionID := range d.waiting {
		d.unwaitLocked(subscriberID, sessionID)
	}
	var cancel []context.CancelFunc
	for sessionID, handle := range d.follows {
		delete(handle.subscribers, subscriberID)
		if len(handle.subscribers) == 0 {
			delete(d.follows, sessionID)
			cancel = append(cancel, handle.cancel)
		}
	}
	d.mu.Unlock()
	for _, stop := range cancel {
		stop()
	}
}

// maxWaitingSubscriptions bounds subscriptions held for sessions that are not
// running. Each is one phone looking at an ended session, so a real count is a
// handful; the bound only stops a misbehaving client from growing the map.
const maxWaitingSubscriptions = 256

type waitingSubscription struct {
	session, subscriber string
}

// waitLocked records a subscriber waiting for a session to start, reporting
// false when the bound is reached. d.mu must be held.
func (d *Daemon) waitLocked(subscriberID, sessionID string) bool {
	if subscribers, ok := d.waiting[sessionID]; ok {
		if _, already := subscribers[subscriberID]; already {
			return true
		}
	}
	total := 0
	for _, subscribers := range d.waiting {
		total += len(subscribers)
	}
	if total >= maxWaitingSubscriptions {
		return false
	}
	if d.waiting[sessionID] == nil {
		d.waiting[sessionID] = map[string]struct{}{}
	}
	d.waiting[sessionID][subscriberID] = struct{}{}
	return true
}

// unwaitLocked forgets one waiting subscription. d.mu must be held.
func (d *Daemon) unwaitLocked(subscriberID, sessionID string) {
	subscribers, ok := d.waiting[sessionID]
	if !ok {
		return
	}
	delete(subscribers, subscriberID)
	if len(subscribers) == 0 {
		delete(d.waiting, sessionID)
	}
}

// retireFollow removes a tail only if it is still the current one.
func (d *Daemon) retireFollow(sessionID string, handle *follow) {
	d.mu.Lock()
	if current, ok := d.follows[sessionID]; ok && current == handle {
		delete(d.follows, sessionID)
	}
	d.mu.Unlock()
	handle.cancel()
}

func (d *Daemon) stopAllFollows() {
	d.mu.Lock()
	handles := make([]*follow, 0, len(d.follows))
	for _, handle := range d.follows {
		handles = append(handles, handle)
	}
	d.follows = map[string]*follow{}
	d.mu.Unlock()
	for _, handle := range handles {
		handle.cancel()
	}
}

// fitMessageEvent makes a private copy of message data and bounds it for the
// websocket protocol. It never drops a message: history cursors would then
// skip content the app had no way to request again. Instead, exceptionally
// large bodies are visibly truncated, while live batches are split by the
// caller before reaching this function.
func fitMessageEvent(event protocol.Event) protocol.Event {
	var messages []protocol.Message
	switch {
	case event.Page != nil:
		page := *event.Page
		page.Messages = cloneMessages(page.Messages)
		event.Page = &page
		messages = page.Messages
	case event.Messages != nil:
		event.Messages = cloneMessages(event.Messages)
		messages = event.Messages
	default:
		return event
	}

	for i := range messages {
		messages[i].Text = truncateWireText(messages[i].Text, maxWireMessageBytes)
		if messages[i].Tool != nil {
			tool := *messages[i].Tool
			tool.Name = truncateUTF8(tool.Name, maxOptionKeyBytes, "")
			tool.Summary = truncateUTF8(tool.Summary, maxWireToolBytes, wireTruncation)
			messages[i].Tool = &tool
		}
	}

	// JSON escaping can expand control-heavy strings, so raw byte caps alone
	// are not sufficient. Measure the actual event and progressively shrink the
	// largest body until it is safely below the on-wire ceiling.
	for {
		encoded, err := json.Marshal(event)
		if err != nil || len(encoded) <= maxEventBytes {
			return event
		}
		largest := -1
		for i := range messages {
			if largest < 0 || len(messages[i].Text) > len(messages[largest].Text) {
				largest = i
			}
		}
		if largest < 0 || messages[largest].Text == "" {
			return event
		}
		over := len(encoded) - maxEventBytes + 1024
		limit := len(messages[largest].Text) - over
		if limit < 0 {
			limit = 0
		}
		messages[largest].Text = truncateWireText(messages[largest].Text, limit)
	}
}

func cloneMessages(messages []protocol.Message) []protocol.Message {
	out := append([]protocol.Message(nil), messages...)
	return out
}

func truncateWireText(text string, maxBytes int) string {
	if len(text) <= maxBytes {
		return text
	}
	text = strings.TrimSuffix(text, wireTruncation)
	return truncateUTF8(text, maxBytes, wireTruncation)
}

func truncateUTF8(text string, maxBytes int, suffix string) string {
	if len(text) <= maxBytes {
		return text
	}
	if maxBytes <= 0 {
		return ""
	}
	if len(suffix) >= maxBytes {
		suffix = ""
	}
	cut := maxBytes - len(suffix)
	for cut > 0 && !utf8.ValidString(text[:cut]) {
		cut--
	}
	return text[:cut] + suffix
}

// DecodeRequest parses an app request from an envelope payload.
func DecodeRequest(payload json.RawMessage) (protocol.Request, error) {
	var req protocol.Request
	err := json.Unmarshal(payload, &req)
	return req, err
}
