package source

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/jsonl"
	"github.com/lenajeremy/agentman/internal/parser"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/question"
	"github.com/lenajeremy/agentman/internal/tmux"
)

// Codex keeps no live session registry — unlike Claude Code there is no
// per-pid file to read. What it does have is a dated rollout transcript at
// ~/.codex/sessions/YYYY/MM/DD/rollout-<ts>-<uuid>.jsonl whose first line
// carries the session id and cwd.
//
// Liveness therefore has to be inferred, from two signals together:
//
//   - at least one codex process is running, which rules out the whole class
//     of ghost sessions left behind after Codex exits; and
//   - the rollout was written within codexLiveWindow.
//
// Neither is sufficient alone — the process check cannot say *which* rollout
// is live, and recency alone keeps showing sessions long after Codex quits.
// This is the weakest part of Codex support and it is deliberately contained
// here. Codex's supported notifier reports turn completion but not a complete
// live-session registry, so polling still owns discovery and busy state.
const codexLiveWindow = idleListing

// processCheckTimeout bounds the liveness probe so a wedged pgrep cannot stall
// a discovery sweep.
const processCheckTimeout = 2 * time.Second

// codexActivityScanBytes bounds the search back through a rollout for its most
// recent turn boundary.
//
// This used to run on every sweep, so it had to stay small — and a megabyte is
// not enough: one 78MB rollout on this machine sat with its task_started a
// megabyte behind the end, and past that the scan found no boundary at all and
// the session was reported idle while it was plainly working.
//
// It now runs once per rollout, with a forward tail taking over afterwards, so
// the budget only has to cover a cold start landing in the middle of a long
// turn. The scan stops at the first boundary it meets, so a generous ceiling
// costs nothing in the ordinary case where one is near the end.
const codexActivityScanBytes int64 = 64 * 1024 * 1024

// codexRebindReplayBytes bounds how much of a newly bound rollout a live
// subscription will replay from its start.
//
// Codex copies the whole prior conversation into the rollout it opens when one
// is resumed or forked, so a rebind is not always the arrival of new material:
// past this budget it is almost certainly a transcript the app already holds.
// A megabyte is enough for the case the replay is there to serve — a pane that
// had no rollout when the subscription opened and has just written its first —
// while a 78MB resume attaches at the end instead of pushing a megabyte per
// tick for twenty seconds.
const codexRebindReplayBytes int64 = 1024 * 1024

// tmux reports session creation at whole-second precision while Codex records
// rollout timestamps with sub-second precision. Allow a small boundary margin,
// but never bind a clearly older conversation to a newly launched pane.
const codexPaneStartTolerance = 2 * time.Second

// How many days of rollout directories a sweep looks through.
//
// Reading a day's directory is one getdents on a handful of entries, so a
// fortnight costs microseconds — and it is what makes a session that has been
// open since last week visible at all on a freshly started daemon. Sessions
// older than this are still found once seen, through the cache; see scanDirs.
const codexScanDays = 14

// codexPanePrefix names the tmux sessions agentman launches for Codex.
//
// This, not the running program's name, is what identifies a Codex pane. tmux
// reports the foreground command, and that is only "codex" for an install
// whose executable is a real binary — Homebrew's, or a downloaded release. An
// npm install is a `#!/usr/bin/env node` script, so the pane reports `node`
// and a match on the command name misses it completely. The name is the
// stronger signal in any case: agentman chose it, and tmux.List returns
// nothing else.
const codexPanePrefix = tmux.Prefix + "codex-"

// codexArgvPattern matches codex as a path component or bare word in a process
// argument list: `codex`, `/opt/homebrew/bin/codex`, `node .../bin/codex.js`.
const codexArgvPattern = `(^|[/[:space:]])codex(\.[cm]?js)?([[:space:]]|$)`

// codexRunning reports whether any codex process is alive.
//
// A missing pgrep (or any other failure) returns true rather than false: it is
// far better to show a session that has ended than to hide one that is running.
func codexRunning(ctx context.Context) bool {
	// An exact name match is the cheap probe with no false positives, and it
	// finds an install whose executable is a binary, as well as the binary an
	// npm install's launcher starts. The process table the sweep has already
	// read answers it; `pgrep -x codex` used to, a process of its own every
	// second.
	if tree, err := tmux.SnapshotProcessTree(ctx); err == nil && codexInTree(tree) {
		return true
	}

	ctx, cancel := context.WithTimeout(ctx, processCheckTimeout)
	defer cancel()
	if _, err := exec.LookPath("pgrep"); err != nil {
		return true
	}
	// An npm install runs through Node, so the process is named `node` and the
	// exact match above cannot see it. Before this second probe existed, such
	// a machine failed the liveness check on every sweep and every Codex
	// session was cleared away — Codex was not merely reported idle there, it
	// was invisible. Matching the argument list can also match a process that
	// only mentions codex, which is the harmless direction: a rollout still
	// has to be recent before it surfaces as a session.
	err := exec.CommandContext(ctx, "pgrep", "-f", codexArgvPattern).Run()
	if err == nil {
		return true
	}
	// pgrep exits 1 when nothing matched, which is a real negative. Any other
	// failure is inconclusive, so assume it is running.
	var exitErr *exec.ExitError
	if errors.As(err, &exitErr) && exitErr.ExitCode() == 1 {
		return false
	}
	return true
}

// codexInTree reports whether a process in the table was run as codex.
func codexInTree(tree *tmux.ProcessTree) bool {
	for _, pid := range tree.PIDs() {
		if filepath.Base(tree.Command(pid)) == "codex" {
			return true
		}
	}
	return false
}

// isCodexPane reports whether a tmux session agentman owns is running Codex.
//
// The command name is still accepted so a pane launched under an older naming
// scheme keeps working, but the name alone is enough.
func isCodexPane(pane tmux.Session) bool {
	return strings.HasPrefix(pane.Name, codexPanePrefix) || pane.Command == "codex"
}

// anyCodexPane reports whether a Codex pane is open, which is direct proof
// Codex is running and does not depend on pgrep recognising the install.
func anyCodexPane(panes []tmux.Session) bool {
	for _, pane := range panes {
		if isCodexPane(pane) {
			return true
		}
	}
	return false
}

// CodexSource observes Codex rollout transcripts.
type CodexSource struct {
	home string
	// limits follows whether each session is out of usage; see limits.go.
	limits limitWatch
	// held follows messages the phone sent into a running turn until the
	// rollout shows Codex read them.
	held *heldSends
	// processCheck is injectable so discovery can be tested without depending
	// on whether the machine running the tests happens to have Codex open.
	processCheck func(context.Context) bool
	// listPanes is injectable for the same reason as processCheck: tmux is a
	// machine-wide server, so without this a test with its own fake home would
	// still discover whatever panes happen to be open on the host.
	listPanes func(context.Context) ([]tmux.Session, error)
	// capturePane is injectable for the last-moment send safety check.
	capturePane func(context.Context, string) (string, error)
	// revealQuestion reads a pane for a pending question, opening Codex's
	// collapsed question tray first if that is what is showing. Injectable so
	// discovery can be tested without touching a real tmux server: unlike a
	// capture, this can press a key.
	revealQuestion func(context.Context, string) (string, error)
	// refuseWithNote chooses "No, and tell Codex what to do differently" and
	// sends the note once the composer is back; see tmux.RefuseThenSend.
	refuseWithNote func(ctx context.Context, name, key, note string, composerBack func(string) bool) error
	// switcher drives a pane to switch its mode or model; see
	// codex_switch.go. switchMu guards the model list read from Codex's
	// own cache of it.
	switcher paneDriver
	switchMu sync.Mutex
	// panes serializes typing into a pane with reading what a command
	// printed there: a message typed meanwhile would land in the reading.
	panes         sync.Map // tmux name -> *sync.Mutex
	modelList     []codexModelEntry
	modelsReadAt  time.Time
	modelsModTime time.Time
	modelsSize    int64
	// models remembers each session's model; see modelCache.
	models *modelCache
	// cwds tracks each rollout's latest turn_context cwd or sibling worktree.
	cwds *cwdCache
	// processCwd reads a process's live OS cwd; injectable for tests.
	processCwd func(int) string
	// readMeta and readActivity are injectable for cache instrumentation tests.
	readMeta     func(string) (codexMeta, error)
	readActivity func(context.Context, string, time.Time) (protocol.State, int64, error)

	cacheMu      sync.Mutex
	rolloutCache map[string]codexRolloutCacheEntry
	// unpacked holds the compressed rollouts being read; see codex_packed.go.
	unpacked unpackedLogs

	mu       sync.RWMutex
	sessions map[string]codexSession

	// past holds rollouts of sessions that have already exited, found by
	// Past rather than by a sweep. See pastSessions.
	past pastSessions
	// pastRead is what history listings read from rollouts.
	pastRead pastFacts[codexPastFacts]

	// names and titled match a pane to the conversation its title names;
	// see codex_title.go.
	names   codexNames
	titleMu sync.Mutex
	titled  map[string]codexTitled

	// appServer is the connection to Codex's shared daemon and live what it
	// says about the threads it has open, once `am serve` has connected;
	// nil otherwise. See codex_appserver.go and codex_threads.go.
	appMu     sync.Mutex
	appServer *codexAppServer
	live      *codexLiveThreads
	appStop   context.CancelFunc
	// streams hands the live events of joined threads to follows; see
	// codex_stream.go.
	streams *codexStreams
	// asks are the questions Codex asked without waiting; see codex_asks.go.
	asks *codexAsks
	// requests are the approvals and questions threads wait on, and holds
	// the joins kept so the daemon sends them; see codex_requests.go.
	requests *codexRequests
	holdMu   sync.Mutex
	holds    map[string]*codexHold
}

type codexSession struct {
	meta       protocol.Session
	transcript string
	// tmuxName is set for sessions launched through `am codex`, which is what
	// allows a message to be typed in mid-turn.
	tmuxName string
}

type codexFileVersion struct {
	size    int64
	modTime time.Time
}

func codexVersion(info os.FileInfo) codexFileVersion {
	return codexFileVersion{size: info.Size(), modTime: info.ModTime()}
}

func (v codexFileVersion) matches(info os.FileInfo) bool {
	return v.size == info.Size() && v.modTime.Equal(info.ModTime())
}

type codexRolloutCacheEntry struct {
	identity os.FileInfo

	meta    codexMeta
	metaSet bool

	activityVersion codexFileVersion
	activityState   protocol.State
	activitySet     bool
	// tail follows the rollout forward from wherever state was last decided,
	// so a sweep reads only what was appended since. See cachedCodexActivity.
	tail *jsonl.Tail
}

// codexMeta is the session_meta record that opens every rollout file.
type codexMeta struct {
	Type    string `json:"type"`
	Payload struct {
		// Codex writes two identifiers and they are not the same thing. "id"
		// is this rollout's own; "session_id" is the conversation it descends
		// from, which a resumed or forked thread inherits from its ancestor.
		// On this machine they differ in 62% of rollouts.
		//
		// Reading session_id made every thread in a lineage report the same
		// id. Two rollouts then collided on one key, so one silently replaced
		// the other in the session map, and the id stopped naming the
		// transcript actually being read.
		ID         string          `json:"id"`
		SessionID  string          `json:"session_id"`
		Cwd        string          `json:"cwd"`
		Timestamp  string          `json:"timestamp"`
		Originator string          `json:"originator"`
		Source     json.RawMessage `json:"source"`
	} `json:"payload"`
}

func (m codexMeta) isSubagent() bool {
	var source map[string]json.RawMessage
	if json.Unmarshal(m.Payload.Source, &source) == nil {
		return source["subagent"] != nil || source["subAgent"] != nil
	}
	var kind string
	return json.Unmarshal(m.Payload.Source, &kind) == nil && strings.HasPrefix(strings.ToLower(kind), "subagent")
}

// threadID is what identifies one rollout. Older Codex versions wrote only
// session_id, so that remains the fallback rather than a hard requirement.
func (m codexMeta) threadID() string {
	if m.Payload.ID != "" {
		return m.Payload.ID
	}
	return m.Payload.SessionID
}

// NewCodexSource creates an adapter rooted at the given home directory.
// Passing an empty string uses the current user's home.
func NewCodexSource(home string) (*CodexSource, error) {
	if home == "" {
		var err error
		home, err = os.UserHomeDir()
		if err != nil {
			return nil, err
		}
	}
	return &CodexSource{
		home:           home,
		processCheck:   codexRunning,
		listPanes:      tmux.List,
		capturePane:    tmux.Capture,
		revealQuestion: tmux.RevealCodexQuestion,
		refuseWithNote: tmux.RefuseThenSend,
		switcher:       newPaneDriver(),
		models:         newModelCache(),
		cwds:           newCwdCache(),
		processCwd:     liveProcessCwd,
		held:           newHeldSends(func(line []byte) string { return parser.CodexUserText(string(line)) }),
		readMeta:       readCodexMeta,
		readActivity:   codexActivity,
		rolloutCache:   map[string]codexRolloutCacheEntry{},
		asks:           newCodexAsks(),
		sessions:       map[string]codexSession{},
	}, nil
}

// Kind implements Source.
func (s *CodexSource) Kind() protocol.Kind { return protocol.KindCodex }

// CurrentQuestion reads only this pane for Stop-hook reconciliation, including
// Codex's collapsed async question tray.
func (s *CodexSource) CurrentQuestion(ctx context.Context, sessionID string) (*protocol.Question, error) {
	s.mu.RLock()
	session, ok := s.sessions[sessionID]
	s.mu.RUnlock()
	if !ok {
		return nil, fmt.Errorf("source: unknown codex session %q", sessionID)
	}
	if asked := s.daemonQuestion(s.daemonThreadOf(session)); asked != nil {
		return asked, nil
	}
	if asked := s.askQuestion(session); asked != nil {
		return asked, nil
	}
	if session.tmuxName == "" {
		return session.meta.Question, nil
	}
	pane, err := s.revealQuestion(ctx, session.tmuxName)
	if err != nil {
		return nil, err
	}
	return protocolQuestionOrNil(question.Detect(pane)), nil
}

func (s *CodexSource) sessionsDir() string {
	return filepath.Join(s.home, ".codex", "sessions")
}

// keepsRollouts reports whether Codex has anywhere to have written one.
func (s *CodexSource) keepsRollouts() bool {
	info, err := os.Stat(s.sessionsDir())
	return err == nil && info.IsDir()
}

// Discover implements Source.
func (s *CodexSource) Discover(ctx context.Context) ([]protocol.Session, error) {
	// Codex writes no pid to its rollout, so a session is matched to a tmux
	// pane by working directory. That is weaker than Claude's pid ancestry —
	// two Codex sessions in one directory would be ambiguous — so a directory
	// running more than one is left unmatched rather than risking delivery to
	// the wrong agent.
	var panes []tmux.Session
	if s.listPanes != nil {
		panes, _ = s.listPanes(ctx)
	}

	// An open Codex pane is checked before the process probe, and not only to
	// save a subprocess. It is the better evidence: pgrep cannot recognise
	// every install, and this gate clears the whole session map when it says
	// no, so a probe that fails to see a running Codex does not report it idle
	// — it hides it. A pane agentman opened for Codex settles the question.
	// While connected to Codex's shared daemon, the daemon says which
	// threads are open; see codex_threads.go. Its own process always passes
	// the probe below, which then proves nothing.
	daemon, daemonReady := s.liveThreads()
	if daemonReady {
		s.holdWaiting(daemon)
	}

	// Without a pane or the daemon, a session can only come from a rollout:
	// with nowhere for rollouts to be, as where Codex was never run, there is
	// nothing for the probe to decide.
	if !daemonReady && !anyCodexPane(panes) &&
		(!s.keepsRollouts() || (s.processCheck != nil && !s.processCheck(ctx))) {
		s.mu.Lock()
		s.sessions = map[string]codexSession{}
		s.mu.Unlock()
		s.forgetCodexRollouts(nil)
		return nil, nil
	}

	now := time.Now()
	dirs := s.scanDirs(now)

	found := []protocol.Session{}
	next := map[string]codexSession{}
	cutoff := now.Add(-codexLiveWindow)

	// The rollout each tmux pane was reading last sweep. The live window exists
	// to stop a rollout nobody is running from lingering as a session, but a
	// pane that is still open is proof its session is alive — so a pause longer
	// than the window must not unbind it. Without this, stepping away for half
	// an hour turned a session into a bare pane with no history, and activity
	// then re-attached it from scratch.
	s.mu.RLock()
	boundToPane := map[string]string{}
	for _, previous := range s.sessions {
		if previous.tmuxName != "" && previous.transcript != "" {
			boundToPane[previous.transcript] = previous.tmuxName
		}
	}
	s.mu.RUnlock()

	// Codex panes by directory. A directory with one pane can be matched to
	// its newest rollout; one with several cannot, because nothing on disk
	// says which pane wrote which rollout, and showing a pane the wrong
	// conversation invites typing into the wrong agent.
	var codexPanes []tmux.Session
	panesByCwd := map[string][]tmux.Session{}
	// A pane the daemon opened to resume a thread names it, which settles
	// its rollout whatever the folder or timing say. See ResumedSession.
	resumedBy := map[string]tmux.Session{}
	for _, pane := range panes {
		if isCodexPane(pane) {
			codexPanes = append(codexPanes, pane)
			panesByCwd[pane.Cwd] = append(panesByCwd[pane.Cwd], pane)
			if thread, ok := codexResumedThread(pane.Name); ok {
				resumedBy[thread] = pane
			}
		}
	}
	// A pane whose title names its conversation is that conversation's, as
	// a pane reopened for a thread is, whatever the timing says: Codex goes
	// on with a resumed conversation in its old rollout. See codex_title.go.
	pinned := map[string]bool{}
	for _, pane := range resumedBy {
		pinned[pane.Name] = true
	}
	titledAt := map[string]string{}
	for _, pane := range codexPanes {
		if pinned[pane.Name] {
			continue
		}
		thread, path := s.titledThread(pane, dirs)
		if _, taken := resumedBy[thread]; thread == "" || taken {
			continue
		}
		resumedBy[thread] = pane
		titledAt[thread] = path
		pinned[pane.Name] = true
	}
	s.forgetTitles(codexPanes)

	// Rollouts are gathered before they are turned into sessions so they can be
	// walked newest first. Order decides which rollout gets to claim a tmux
	// pane, and only the newest one should: a directory accumulates a rollout
	// per Codex run, but the pane holds exactly one live session.
	type rollout struct {
		path    string
		modTime time.Time
		info    os.FileInfo
		// kept is true when the rollout is past the live window and is here
		// only because a still-open pane was reading it. Such a rollout may
		// keep its pane; it must never surface as a session of its own.
		kept bool
	}
	var rollouts []rollout
	for _, dir := range dirs {
		entries, err := os.ReadDir(dir)
		if err != nil {
			continue // no sessions that day, or Codex is not installed
		}
		for _, entry := range entries {
			if entry.IsDir() || !strings.HasPrefix(entry.Name(), "rollout-") {
				continue
			}
			info, err := entry.Info()
			if err != nil {
				continue
			}
			path := filepath.Join(dir, entry.Name())
			kept := false
			if info.ModTime().Before(cutoff) {
				pane, wasBound := boundToPane[path]
				if !wasBound || !paneStillOpen(panes, pane) {
					continue
				}
				kept = true
			}
			rollouts = append(rollouts, rollout{
				path:    path,
				modTime: info.ModTime(),
				info:    info,
				kept:    kept,
			})
		}
	}
	// A resumed thread whose rollout is older than the live window, because
	// no new turn has been written yet: folder history already found it.
	listed := make(map[string]bool, len(rollouts))
	for _, entry := range rollouts {
		listed[entry.path] = true
	}
	for thread := range resumedBy {
		path, ok := titledAt[thread]
		if !ok {
			path, ok = s.pastRollout(string(protocol.KindCodex) + ":" + thread)
		}
		// Codex writes a compressed rollout out again before it adds to it.
		path = strings.TrimSuffix(path, packedSuffix)
		if !ok || listed[path] {
			continue
		}
		if info, err := os.Stat(path); err == nil {
			rollouts = append(rollouts, rollout{path: path, modTime: info.ModTime(), info: info, kept: true})
			listed[path] = true
		}
	}
	// A thread the daemon has open is live however long it has sat idle.
	for _, thread := range daemon {
		if !thread.session() || thread.Path == "" || listed[thread.Path] {
			continue
		}
		if info, err := os.Stat(thread.Path); err == nil {
			rollouts = append(rollouts, rollout{path: thread.Path, modTime: info.ModTime(), info: info})
			listed[thread.Path] = true
		}
	}
	sort.Slice(rollouts, func(i, j int) bool {
		return rollouts[i].modTime.After(rollouts[j].modTime)
	})

	// Panes already spoken for. Without this, two rollouts in one directory
	// both key themselves on the same pane and the session is reported twice
	// under one id — which the app keys its rows by, so the row renders twice
	// with conflicting states and becomes unreachable.
	claimed := map[string]bool{}
	liveRollouts := make(map[string]bool, len(rollouts))

	{
		for _, entry := range rollouts {
			path := entry.path
			liveRollouts[path] = true
			meta, err := s.cachedCodexMeta(path, entry.info)
			if err != nil {
				continue
			}
			if meta.isSubagent() {
				continue
			}

			id := string(protocol.KindCodex) + ":" + meta.threadID()
			state, lastActivity, err := s.cachedCodexActivity(ctx, path, entry.info)
			if err != nil {
				return nil, err
			}

			tmuxName := ""
			inject := protocol.InjectNone
			var pane tmux.Session
			hasPane := false
			resumer, resumed := resumedBy[meta.threadID()]
			switch candidates := panesByCwd[meta.Payload.Cwd]; {
			case resumed:
				pane, hasPane = resumer, true
			case len(candidates) == 1:
				pane = candidates[0]
				// A pane reopened for a thread, or titled with one, is that
				// thread's alone, even when another conversation in the
				// folder is newer.
				hasPane = !pinned[pane.Name] && codexRolloutCanClaimPane(meta, pane)
			case len(candidates) > 1:
				// Shared directory: a pane keeps only the rollout it already
				// held while it was alone there. A second Codex opening beside
				// it does not make that match any less certain.
				for _, candidate := range candidates {
					if boundToPane[path] == candidate.Name && !pinned[candidate.Name] {
						pane, hasPane = candidate, true
					}
				}
			}
			if hasPane && !claimed[pane.Name] {
				claimed[pane.Name] = true
				tmuxName = pane.Name
				inject = protocol.InjectTmux
				// Key a tmux-backed session on the pane rather than the
				// rollout. The pane exists from launch and the rollout does
				// not, so this keeps one stable id across the moment the
				// rollout appears — otherwise the session would vanish and
				// return under a new id on the user's first prompt.
				id = string(protocol.KindCodex) + ":" + tmuxID(pane.Name)
			}
			// Kept only for its pane, and it lost the pane to a newer rollout:
			// an old conversation nobody is running, so not a session.
			if entry.kept && tmuxName == "" {
				continue
			}
			// A terminal Codex running through the shared daemon is open
			// exactly while the daemon has its thread loaded. One the daemon
			// has closed is not a session, however recent its rollout,
			// unless a pane still vouches for it.
			thread, onDaemon := daemon[meta.threadID()]
			onDaemon = onDaemon && thread.session()
			if daemonReady && !onDaemon && tmuxName == "" && codexOnSharedDaemon(meta) {
				continue
			}

			baseCwd := meta.Payload.Cwd
			if onDaemon && thread.Cwd != "" {
				baseCwd = preferLiveDir(baseCwd, thread.Cwd)
			}
			cwd := baseCwd
			if s.cwds != nil {
				if c := s.cwds.lookup(path, baseCwd, codexTranscriptLiveCwdRange); c != "" {
					cwd = preferLiveDir(baseCwd, c)
				}
			}
			if cwd == baseCwd && hasPane {
				cwd = preferLiveDir(baseCwd, pane.Cwd)
			}
			if cwd == baseCwd && hasPane && pane.PanePID > 0 {
				procFn := s.processCwd
				if procFn == nil {
					procFn = liveProcessCwd
				}
				cwd = preferLiveDir(baseCwd, procFn(pane.PanePID))
			}

			session := protocol.Session{
				ID:             id,
				Kind:           protocol.KindCodex,
				NativeID:       meta.threadID(),
				Name:           filepath.Base(meta.Payload.Cwd),
				Cwd:            cwd,
				State:          state,
				Inject:         inject,
				StartedAt:      parseCodexTime(meta.Payload.Timestamp),
				LastActivityAt: lastActivity,
			}
			if onDaemon {
				session.State = thread.state()
				// Messages reach it through the daemon, pane or not; see
				// codex_daemon_send.go.
				if tmuxName == "" {
					session.Inject = protocol.InjectAPI
				}
			}
			var screen string
			var read bool
			if tmuxName != "" {
				// The pane's process is the root of everything codex runs, so
				// servers it starts can be traced back to this session.
				session.AgentPID = pane.PanePID
				screen, read = s.readPane(ctx, tmuxName)
				if q := codexQuestionIn(screen); read && q != nil {
					session.Question = q
					session.State = protocol.StateWaitingInput
				}
			}

			model, cached := s.models.get(id)
			if !cached {
				model = codexModel(path)
				s.models.put(id, model)
			}
			if onDaemon && thread.Model != "" {
				model = thread.Model
			}
			session.Model = model
			// The daemon's request is the question exactly as Codex asks it,
			// for a session in a pane or not; see codex_requests.go.
			if onDaemon {
				asked := s.daemonQuestion(thread.ID)
				if asked == nil {
					asked = s.askQuestion(codexSession{meta: session, transcript: path})
				}
				if asked != nil {
					session.Question = asked
					session.State = protocol.StateWaitingInput
				}
			}
			if read {
				s.applyFooter(&session, screen)
			}
			// With no footer to read, the daemon says the mode and model,
			// and switches them; see codex_daemon_switch.go.
			if onDaemon && len(session.Modes) == 0 {
				session.Modes = append([]string(nil), codexModes...)
				session.Mode = thread.Mode
				for _, model := range s.codexModels() {
					session.Models = append(session.Models, model.slug)
				}
				if len(session.Models) > 0 {
					session.ModelScope = protocol.ModelScopeSession
				}
			}

			session.Limit = s.limits.limit(ctx, id, path, session.State, parser.CodexLimitLine)

			found = append(found, session)
			next[id] = codexSession{meta: session, transcript: path, tmuxName: tmuxName}
		}
	}

	// A pane with no rollout of its own is still a real session the user may
	// need to reach: Codex writes nothing to disk until its first turn, so one
	// sitting on its trust dialog, or idle before the first prompt, has none
	// yet; and a pane sharing its directory with another cannot be matched to
	// one. Without this such panes were invisible: 14 Codex panes in one
	// directory showed on the phone as nothing.
	for _, pane := range codexPanes {
		if claimed[pane.Name] {
			continue
		}
		cwd := pane.Cwd
		id := string(protocol.KindCodex) + ":" + tmuxID(pane.Name)
		// Timestamps come from tmux, not the clock. Using the current time
		// made every sweep look like a change, so an idle session emitted a
		// session_update every second — defeating the point of sending only
		// differences, and to a phone on cell data at that.
		started := pane.Created
		if started.IsZero() {
			started = now
		}
		session := protocol.Session{
			ID:             id,
			Kind:           protocol.KindCodex,
			NativeID:       pane.Name,
			Name:           filepath.Base(cwd),
			Cwd:            cwd,
			State:          protocol.StateIdle,
			Inject:         protocol.InjectTmux,
			StartedAt:      started.UnixMilli(),
			LastActivityAt: started.UnixMilli(),
			AgentPID:       pane.PanePID,
		}
		if screen, read := s.readPane(ctx, pane.Name); read {
			if q := codexQuestionIn(screen); q != nil {
				session.Question = q
				session.State = protocol.StateWaitingInput
			}
			s.applyFooter(&session, screen)
		}
		found = append(found, session)
		// No transcript yet: Page returns an empty feed rather than failing.
		next[id] = codexSession{meta: session, transcript: "", tmuxName: pane.Name}
	}

	// A message the phone sent into a running turn waits until the tool call
	// under way finishes; show it as waiting until the rollout has it.
	for i := range found {
		session := next[found[i].ID]
		working := found[i].State == protocol.StateBusy || found[i].State == protocol.StateWaitingInput
		found[i].Queued = s.held.pending(found[i].ID, session.transcript, working)
		session.meta.Queued = found[i].Queued
		next[found[i].ID] = session
	}

	// Newest first, so the caller's ordering does not depend on readdir order.
	sort.Slice(found, func(i, j int) bool {
		return found[i].LastActivityAt > found[j].LastActivityAt
	})

	live := make(map[string]bool, len(next))
	for id := range next {
		live[id] = true
	}
	s.models.forget(live)
	if s.cwds != nil {
		s.cwds.forget(liveRollouts)
	}
	s.held.forget(live)
	s.limits.forget(live)
	s.forgetCodexRollouts(liveRollouts)
	s.asks.forget(liveRollouts)

	s.mu.Lock()
	s.sessions = next
	s.mu.Unlock()

	return found, nil
}

// codexOnSharedDaemon reports whether a rollout was written by a terminal
// Codex running through the shared daemon, the one kind of session the daemon
// speaks for. The TUI reaches the daemon as an app-server client, which Codex
// records as source "vscode"; a TUI from before the daemon recorded "cli".
// codex exec, the ChatGPT app and other apps run app-servers of their own,
// so their sessions keep to the rollout path.
func codexOnSharedDaemon(meta codexMeta) bool {
	var source string
	return meta.Payload.Originator == "codex-tui" &&
		json.Unmarshal(meta.Payload.Source, &source) == nil && source == "vscode"
}

// tmuxID derives a stable session identifier from a tmux session name.
func tmuxID(tmuxName string) string {
	return "tmux-" + tmuxName
}

// paneStillOpen reports whether a tmux session of that name is still running
// codex. A pane that has been closed, or has gone back to a shell, no longer
// vouches for the rollout it was reading.
func paneStillOpen(panes []tmux.Session, name string) bool {
	for _, pane := range panes {
		if pane.Name == name && isCodexPane(pane) {
			return true
		}
	}
	return false
}

// scanDirs lists the day directories a live rollout could be sitting in.
//
// A rollout is filed under the date its session *started* and appended to for
// as long as that session lives, so "today and yesterday" — which is what this
// scanned before — silently loses any conversation older than a day. Worse
// than losing it: a finished rollout from a later day, in a directory that is
// still scanned, then claims the same tmux pane and reports the session idle
// forever. Injection keeps working, because that goes through the pane, which
// is exactly the shape of the bug that prompted this: a Codex session visibly
// working, reported idle, accepting messages and returning nothing.
//
// Two windows, because neither alone is both correct and cheap. A fixed span
// of recent days catches ordinary long sessions on a cold start, and the
// directories of rollouts already seen live are kept regardless of age, so a
// session running for months keeps working once it has been observed once.
func (s *CodexSource) scanDirs(now time.Time) []string {
	seen := map[string]bool{}
	dirs := make([]string, 0, codexScanDays+4)
	add := func(dir string) {
		if dir != "" && !seen[dir] {
			seen[dir] = true
			dirs = append(dirs, dir)
		}
	}
	for day := 0; day < codexScanDays; day++ {
		add(s.dayDir(now.AddDate(0, 0, -day)))
	}

	s.cacheMu.Lock()
	for path := range s.rolloutCache {
		add(filepath.Dir(path))
	}
	s.cacheMu.Unlock()
	return dirs
}

func (s *CodexSource) dayDir(t time.Time) string {
	return filepath.Join(s.sessionsDir(),
		t.Format("2006"), t.Format("01"), t.Format("02"))
}

// cachedCodexMeta reads a rollout header once per path and underlying file.
// Appends change size and mtime but never the first record, so invalidating on
// every write would defeat the cache. Atomic path replacement changes file
// identity and correctly forces a fresh header read.
func (s *CodexSource) cachedCodexMeta(path string, info os.FileInfo) (codexMeta, error) {
	s.cacheMu.Lock()
	defer s.cacheMu.Unlock()

	entry := s.rolloutEntryLocked(path, info)
	if entry.metaSet {
		return entry.meta, nil
	}
	read := s.readMeta
	if read == nil {
		read = readCodexMeta
	}
	meta, err := read(path)
	if err != nil {
		return codexMeta{}, err
	}
	entry.meta = meta
	entry.metaSet = true
	s.rolloutCache[path] = entry
	return meta, nil
}

// cachedCodexActivity reuses the last state scan only while file identity,
// size, and modification time all match. Any append invalidates it; an atomic
// replacement invalidates both activity and immutable metadata.
func (s *CodexSource) cachedCodexActivity(
	ctx context.Context, path string, info os.FileInfo,
) (protocol.State, int64, error) {
	s.cacheMu.Lock()
	defer s.cacheMu.Unlock()

	entry := s.rolloutEntryLocked(path, info)
	if entry.activitySet && entry.activityVersion.matches(info) {
		return entry.activityState, info.ModTime().UnixMilli(), nil
	}

	// Once a rollout's state is known, keep it by reading forward over what was
	// appended rather than searching back from the end again.
	//
	// The backward search is bounded, and a long turn outruns it: on this
	// machine a 78MB rollout had its task_started a megabyte behind the end,
	// and the budget is a megabyte. Past that the scan finds no boundary at
	// all, which used to be reported as idle — a session plainly working,
	// shown as finished. Reading only the new bytes cannot outrun anything,
	// because a sweep sees exactly what one second of writing produced.
	if entry.activitySet && entry.tail != nil && s.readActivity == nil {
		lines, err := entry.tail.Read()
		if err == nil {
			for _, line := range lines {
				if state, ok := parser.CodexStateFromLine(line.Text); ok {
					entry.activityState = state
				}
			}
			entry.activityVersion = codexVersion(info)
			s.rolloutCache[path] = entry
			return entry.activityState, info.ModTime().UnixMilli(), nil
		}
		// A replaced or truncated file: fall through and start again.
		entry.tail = nil
	}

	read := s.readActivity
	if read == nil {
		read = codexActivity
	}
	state, lastActivity, err := read(ctx, path, info.ModTime())
	if state == "" && err == nil {
		// No boundary within the budget. A busy turn writes steadily — one
		// long one on this machine put its task_started a megabyte behind the
		// end of a 78MB rollout — so treating silence as idle is how a session
		// that is plainly working gets reported as finished. Keep what was
		// last known instead, and fall back to idle only when nothing is.
		if entry.activitySet {
			state = entry.activityState
		} else {
			state = protocol.StateIdle
		}
	}
	if err != nil {
		if ctx.Err() != nil {
			return protocol.StateIdle, info.ModTime().UnixMilli(), ctx.Err()
		}
		// A rollout can be caught between an append and a complete record. Keep
		// the last known state when possible and retry on the next sweep;
		// otherwise preserve the historical conservative idle fallback.
		if entry.activitySet {
			return entry.activityState, info.ModTime().UnixMilli(), nil
		}
		return protocol.StateIdle, info.ModTime().UnixMilli(), nil
	}
	entry.activityVersion = codexVersion(info)
	entry.activityState = state
	entry.activitySet = true
	// Follow from the end of what was just examined — info, not the file's
	// end now. Codex appends while this runs, and seeking to a fresh end would
	// step over whatever landed in between, including the task_complete that
	// says the turn is over. Only real reads get a tail; an injected
	// readActivity is a test double with no file behind it.
	if s.readActivity == nil {
		tail := jsonl.NewTail(path)
		tail.SeekTo(info)
		entry.tail = tail
	}
	s.rolloutCache[path] = entry
	return state, lastActivity, nil
}

func (s *CodexSource) rolloutEntryLocked(path string, info os.FileInfo) codexRolloutCacheEntry {
	if s.rolloutCache == nil {
		s.rolloutCache = map[string]codexRolloutCacheEntry{}
	}
	entry, ok := s.rolloutCache[path]
	if !ok || entry.identity == nil || !os.SameFile(entry.identity, info) {
		return codexRolloutCacheEntry{identity: info}
	}
	// Refresh the retained FileInfo snapshot. Identity is stable, while this
	// keeps diagnostics and future comparisons tied to the newest observation.
	entry.identity = info
	return entry
}

func (s *CodexSource) forgetCodexRollouts(live map[string]bool) {
	s.cacheMu.Lock()
	defer s.cacheMu.Unlock()
	for path := range s.rolloutCache {
		if !live[path] {
			delete(s.rolloutCache, path)
		}
	}
}

// readCodexMeta reads just the first line of a rollout, which is the
// session_meta record. Rollouts reach hundreds of megabytes, so this must
// never read the whole file.
func readCodexMeta(path string) (codexMeta, error) {
	f, err := openTranscript(path)
	if err != nil {
		return codexMeta{}, err
	}
	defer f.Close()

	// The first record carries a full system prompt, so allow generous room
	// while still bounding the read.
	buf := make([]byte, 256*1024)
	n, err := io.ReadFull(f, buf)
	if n == 0 && err != nil {
		return codexMeta{}, err
	}
	line, _, found := strings.Cut(string(buf[:n]), "\n")
	if !found {
		return codexMeta{}, fmt.Errorf("source: %s: no complete first line", path)
	}

	var meta codexMeta
	if err := json.Unmarshal([]byte(line), &meta); err != nil {
		return codexMeta{}, err
	}
	if meta.Type != "session_meta" || meta.threadID() == "" {
		return codexMeta{}, fmt.Errorf("source: %s: not a rollout header", path)
	}
	return meta, nil
}

// codexActivity determines busy/idle by reading the tail for the most recent
// turn boundary. Without hooks this is the only signal available, and reading
// a bounded tail is cheap enough to do whenever the rollout changes.
func codexActivity(ctx context.Context, path string, modTime time.Time) (protocol.State, int64, error) {
	// Empty, not idle. A scan that reaches its budget without meeting a turn
	// boundary has learned nothing, and the caller is the one that knows what
	// to fall back on.
	state := protocol.State("")

	result, err := jsonl.CollectBackwardContext(ctx, path, jsonl.BackwardOptions{
		Want:         1,
		ChunkSize:    32 * 1024,
		MaxScanBytes: codexActivityScanBytes,
		Map: func(line string, offset int64) []protocol.Message {
			s, ok := parser.CodexStateFromLine(line)
			if !ok {
				return nil
			}
			// Smuggle the state out through a throwaway message: CollectBackward
			// stops at the first match, which is the latest transition.
			return []protocol.Message{{ID: string(s)}}
		},
	})
	if err != nil {
		if ctx.Err() != nil {
			return state, modTime.UnixMilli(), ctx.Err()
		}
		return state, modTime.UnixMilli(), err
	}
	if len(result.Messages) == 1 {
		state = protocol.State(result.Messages[0].ID)
	}
	return state, modTime.UnixMilli(), nil
}

func parseCodexTime(value string) int64 {
	if value == "" {
		return 0
	}
	t, err := time.Parse(time.RFC3339Nano, value)
	if err != nil {
		return 0
	}
	return t.UnixMilli()
}

func codexRolloutCanClaimPane(meta codexMeta, pane tmux.Session) bool {
	if pane.Created.IsZero() {
		// Older tmux versions/configurations may not expose session_created. Keep
		// the previous newest-rollout behavior when there is no timing evidence.
		return true
	}
	started, err := time.Parse(time.RFC3339Nano, meta.Payload.Timestamp)
	if err != nil {
		// Working directory alone is ambiguous. When pane timing is available,
		// declining injection is safer than typing into the wrong conversation.
		return false
	}
	return !started.Before(pane.Created.Add(-codexPaneStartTolerance))
}

// Page implements Source.
func (s *CodexSource) Page(ctx context.Context, sessionID, before string, limit int) (protocol.Page, error) {
	transcript, ok := s.rolloutFor(sessionID)
	if !ok {
		return protocol.Page{}, fmt.Errorf("source: unknown codex session %q", sessionID)
	}

	// A pane discovered before its first turn has no rollout to read.
	if transcript == "" {
		return protocol.NewPage(sessionID, nil, "", false), nil
	}

	// A fresh parser per page: reading backwards, a question's answer is met
	// before the question, and Unsettled keeps the page from stopping between
	// the two.
	p := parser.NewCodexParser(sessionID)
	opts := jsonl.BackwardOptions{
		Want:         limit,
		Map:          p.Parse,
		MaxScanBytes: jsonl.DefaultScanBytes,
		Unsettled:    p.AwaitingCalls,
	}
	if before != "" {
		offset, err := strconv.ParseInt(before, 10, 64)
		if err != nil {
			return protocol.Page{}, fmt.Errorf("source: bad cursor %q: %w", before, err)
		}
		opts.Before = &offset
	}

	result, err := s.collectRollout(ctx, transcript, opts)
	if err != nil {
		return protocol.Page{}, err
	}

	cursor := ""
	if result.HasMore {
		cursor = strconv.FormatInt(result.NextCursor, 10)
	}
	return protocol.NewPage(sessionID, result.Messages, cursor, result.HasMore), nil
}

// Follow implements Source.
func (s *CodexSource) Follow(ctx context.Context, sessionID string, out chan<- []protocol.Message) error {
	s.mu.RLock()
	session, ok := s.sessions[sessionID]
	s.mu.RUnlock()
	if !ok {
		// An ended rollout has nothing left to append. The app subscribes to
		// every session it opens, so waiting quietly is the honest answer;
		// an error would report a failure on a screen that is working.
		if _, past := s.pastRollout(sessionID); past {
			<-ctx.Done()
			return ctx.Err()
		}
		return fmt.Errorf("source: unknown codex session %q", sessionID)
	}

	startedWithoutTranscript := session.transcript == ""
	if startedWithoutTranscript {
		// A wrapped Codex pane exists before its first rollout. Keep this same
		// subscription alive until discovery attaches the rollout to the stable
		// tmux-backed id; otherwise the app remains subscribed to a tail that can
		// never emit anything after the first prompt.
		wait := time.NewTicker(followInterval)
		defer wait.Stop()
		for session.transcript == "" {
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-wait.C:
				s.mu.RLock()
				updated, stillLive := s.sessions[sessionID]
				s.mu.RUnlock()
				if !stillLive {
					return fmt.Errorf("source: codex session %q ended", sessionID)
				}
				session = updated
			}
		}
	}

	tail := jsonl.NewTail(session.transcript)
	p := parser.NewCodexParser(sessionID)
	// The turn as it happens, from the shared daemon; see codex_stream.go.
	live := s.newFollowLive(sessionID)
	defer live.stop()
	live.track(ctx, session)
	if !startedWithoutTranscript {
		// From the end, with the parser primed so a question or call already
		// open is settled when it finishes. See primeFollow.
		if err := primeFollow(tail, p.Parse); err != nil && !os.IsNotExist(err) {
			return err
		}
	}

	ticker := time.NewTicker(followInterval)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case msg := <-live.events():
			applyCodexLive(live.rows, msg)
		case <-ticker.C:
			// The rollout a session is reading can change under it. Codex opens
			// a new file when a conversation is resumed or forked, and
			// discovery rebinds the pane to it — at which point a tail held on
			// the old path is following a file nobody writes to again, and the
			// phone simply stops receiving anything. Follow the rebinding.
			s.mu.RLock()
			current, stillLive := s.sessions[sessionID]
			s.mu.RUnlock()
			if !stillLive {
				return fmt.Errorf("source: codex session %q ended", sessionID)
			}
			if current.transcript != "" && current.transcript != tail.Path() {
				tail = jsonl.NewTail(current.transcript)
				// A short rollout is read from its start: everything in it
				// belongs to this session and has never been sent, and the app
				// upserts by id so a record seen twice costs nothing. A long
				// one is a resumed conversation carrying its own history, and
				// replaying that pushes a transcript the app already holds
				// back to the phone a megabyte at a time. Attach at the end
				// and let the app pull the backlog on demand, as a first
				// attach to a running session already does.
				if info, err := os.Stat(current.transcript); err == nil && info.Size() > codexRebindReplayBytes {
					// Seeking to the size just observed rather than to wherever
					// the end is by now keeps whatever Codex appends in between
					// from being stepped over and never reported.
					tail.SeekTo(info)
				}
			}
			live.track(ctx, current)

			lines, err := tail.Read()
			if err != nil {
				if os.IsNotExist(err) {
					continue
				}
				return err
			}
			var batch []protocol.Message
			for _, line := range lines {
				batch = append(batch, p.Parse(line.Text, line.Offset)...)
			}
			batch = live.merge(batch)
			if len(batch) == 0 {
				continue
			}
			select {
			case out <- batch:
			case <-ctx.Done():
				return ctx.Err()
			}
		}
	}
}
