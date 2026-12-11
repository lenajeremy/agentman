package source

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	"github.com/lenajeremy/agentman/internal/jsonl"
	"github.com/lenajeremy/agentman/internal/parser"
	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/tmux"
)

const maxClaudeRegistryBytes = 1 << 20

// Claude Code maintains a live registry at ~/.claude/sessions/<pid>.json, one
// file per running session, carrying the pid, session id, cwd, a friendly
// name, and — usefully — a busy/idle status. Watching those files is both
// cheaper and faster than shelling out to `claude agents --json`, which reports
// the same set but costs a process spawn.
//
// None of this is a published API. Everything that touches the layout is in
// this file so a CLI upgrade breaks in one place.
type ClaudeSource struct {
	// limits follows whether each session is out of usage; see limits.go.
	limits limitWatch
	// models remembers each session's model so the transcript tail is not
	// re-read on every one-second discovery sweep.
	models *modelCache
	// cwds remembers each session's live working directory from its transcript.
	cwds *cwdCache
	// processCwd reads a process's live OS working directory; injectable for tests.
	processCwd func(int) string
	// queue follows the messages each session's Claude is holding until its
	// current step ends.
	queue *claudeQueue

	home string
	// pending holds messages for sessions with no live input channel, handed
	// over at the next Stop hook.
	pending *PendingQueue
	// listPanes and snapshotProcesses are injectable so discovery's process
	// matching can be tested without a live tmux server or host process table.
	// Production takes exactly one process snapshot per discovery sweep.
	listPanes         func(context.Context) ([]tmux.Session, error)
	snapshotProcesses func(context.Context) (*tmux.ProcessTree, error)
	// capturePane is injectable for the last-moment send safety check.
	capturePane func(context.Context, string) (string, error)
	// answerWithNote is injectable so a note on "No" can be tested against
	// real pane captures without a terminal. See tmux.AnswerWithNote.
	answerWithNote func(ctx context.Context, name string, distance int, note string,
		focused, amending, typed func(string) bool) error
	// closeDialog presses Esc on a dialog Claude Code has open, and is
	// injectable for the same reason. See question.Question.Dialog.
	closeDialog func(ctx context.Context, name string) error
	// captureStyledPane captures a pane with its colours (see
	// placeClaudeFormStep); moveQuestion presses ← or → in a multi-question
	// form, and closeQuestion Esc on a question; injectable too.
	captureStyledPane func(ctx context.Context, name string) (string, error)
	moveQuestion      func(ctx context.Context, name string, distance int) error
	closeQuestion     func(ctx context.Context, name string) error
	// processArgs reads full command lines, which the process snapshot does
	// not carry; infra remembers what they said. See withoutInfra.
	processArgs func(context.Context, []int) map[int]string
	infraMu     sync.Mutex
	infra       map[claudeProcessKey]bool

	mu       sync.RWMutex
	sessions map[string]claudeSession

	// past holds transcripts of sessions that have already exited, found by
	// Past rather than by a sweep. See pastSessions.
	past pastSessions
	// pastRead is what history listings read from those transcripts.
	pastRead pastFacts[claudePastFacts]

	questionMu    sync.Mutex
	questionSpecs map[string]claudeQuestionSpecCache

	// switcher drives a pane to switch its mode or model; see claude_switch.go.
	switcher paneDriver
	// switchMu guards pickerLabels, the rows the model picker last showed,
	// and modelSwitches, the models sessions were switched to from the phone
	// that their transcripts do not show yet.
	switchMu      sync.Mutex
	pickerLabels  []string
	modelSwitches map[string]claudeModelSwitch
	// catalog is the list of models Claude Code itself reports; see
	// claude_models.go. It comes before pickerLabels.
	catalog *claudeModelCatalog

	// editor is the editing mode the user set for Claude's prompt.
	editor claudeEditorMode
	// panes serializes typing into a pane with reading a panel there: a
	// message typed while a panel is open lands in the panel.
	panes sync.Map // tmux name -> *sync.Mutex
	// previous is the conversation each one took over in its process, by
	// session id: /clear and /resume change a running Claude's session.
	previous map[string]string
}

type claudeSession struct {
	meta       protocol.Session
	transcript string
	// tmuxName is set when this session was launched through `am claude`, and
	// is what makes mid-turn delivery possible. Empty means the session was
	// started normally and can only be reached through the hook queue.
	tmuxName string
	pid      int
}

// claudeSessionFile is the subset of ~/.claude/sessions/<pid>.json we read.
type claudeSessionFile struct {
	PID       int    `json:"pid"`
	SessionID string `json:"sessionId"`
	Cwd       string `json:"cwd"`
	StartedAt int64  `json:"startedAt"`
	Name      string `json:"name"`
	Kind      string `json:"kind"`
	Status    string `json:"status"`
	UpdatedAt int64  `json:"updatedAt"`
}

// NewClaudeSource creates an adapter rooted at the given home directory.
// Passing an empty string uses the current user's home.
func NewClaudeSource(home string) (*ClaudeSource, error) {
	if home == "" {
		var err error
		home, err = os.UserHomeDir()
		if err != nil {
			return nil, err
		}
	}
	return &ClaudeSource{
		home:              home,
		models:            newModelCache(),
		cwds:              newCwdCache(),
		processCwd:        liveProcessCwd,
		queue:             newClaudeQueue(),
		sessions:          map[string]claudeSession{},
		questionSpecs:     map[string]claudeQuestionSpecCache{},
		listPanes:         tmux.List,
		snapshotProcesses: tmux.SnapshotProcessTree,
		capturePane:       tmux.Capture,
		answerWithNote:    tmux.AnswerWithNote,
		closeDialog:       tmux.Escape,
		captureStyledPane: tmux.CaptureStyled,
		moveQuestion:      tmux.MoveQuestion,
		closeQuestion:     tmux.Escape,
		switcher:          newPaneDriver(),
		processArgs:       claudeProcessArgs,
		infra:             map[claudeProcessKey]bool{},
		catalog:           newClaudeModelCatalog(home),
	}, nil
}

// Kind implements Source.
func (s *ClaudeSource) Kind() protocol.Kind { return protocol.KindClaude }

func (s *ClaudeSource) sessionsDir() string {
	return filepath.Join(s.home, ".claude", "sessions")
}

func (s *ClaudeSource) projectsDir() string {
	return filepath.Join(s.home, ".claude", "projects")
}

// Discover implements Source.
func (s *ClaudeSource) Discover(ctx context.Context) ([]protocol.Session, error) {
	if err := ctx.Err(); err != nil {
		return nil, err
	}
	// The models Claude Code offers, asked again in the background when due.
	s.catalog.refreshIfDue()
	entries, err := os.ReadDir(s.sessionsDir())
	if err != nil {
		// The CLI may have launched but not written its registry yet. Keep
		// looking for Agentman-owned panes so a fresh phone launch is visible.
		if !os.IsNotExist(err) {
			return nil, err
		}
		entries = nil
	}

	found := make([]protocol.Session, 0, len(entries))
	next := make(map[string]claudeSession, len(entries))

	// One tmux lookup per sweep, not per session: the process-ancestry walk
	// below is what maps an agent to the tmux session that can type into it.
	var panes []tmux.Session
	if s.listPanes != nil {
		panes, _ = s.listPanes(ctx)
		if err := ctx.Err(); err != nil {
			return nil, err
		}
	}
	var processes *tmux.ProcessTree
	if len(entries) > 0 && len(panes) > 0 && s.snapshotProcesses != nil {
		// One process-table command supports every session × pane comparison
		// below. The old implementation spawned `ps` once per ancestor for every
		// candidate pair, making discovery grow quadratically with open sessions.
		processes, _ = s.snapshotProcesses(ctx)
		if err := ctx.Err(); err != nil {
			return nil, err
		}
	}

	// Every live registry entry first, before any becomes a row: dropping
	// Claude Code's own workers and merging two processes on one conversation
	// both need all of them in view. See claude_infra.go.
	candidates := make([]claudeCandidate, 0, len(entries))
	for _, entry := range entries {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if entry.IsDir() || !strings.HasSuffix(entry.Name(), ".json") {
			continue
		}
		raw, err := readBoundedFile(filepath.Join(s.sessionsDir(), entry.Name()), maxClaudeRegistryBytes)
		if err != nil {
			continue // the session ended mid-read; it will be gone next sweep
		}

		var file claudeSessionFile
		if json.Unmarshal(raw, &file) != nil || !validClaudeSessionID(file.SessionID) {
			continue
		}
		// A registry file outlives a crashed session, so the pid is the real
		// source of truth for whether this session still exists.
		if !processAlive(file.PID) {
			continue
		}

		tmuxName := ""
		for _, pane := range panes {
			if processes.OwnsPID(pane.PanePID, file.PID) {
				tmuxName = pane.Name
				break
			}
		}
		candidates = append(candidates, claudeCandidate{file: file, tmuxName: tmuxName})
	}
	candidates = mergeClaudeCandidates(s.withoutInfra(ctx, candidates))
	if err := ctx.Err(); err != nil {
		return nil, err
	}

	paneCwds := make(map[string]string, len(panes))
	for _, pane := range panes {
		paneCwds[pane.Name] = pane.Cwd
	}

	for _, candidate := range candidates {
		file, tmuxName := candidate.file, candidate.tmuxName
		id := string(protocol.KindClaude) + ":" + file.SessionID

		// A session launched through the wrapper can be typed into at any
		// time, including mid-turn. Everything else falls back to the hook
		// queue, which only delivers between turns and can be dropped.
		inject := protocol.InjectHook
		if tmuxName != "" {
			inject = protocol.InjectTmux
		}

		transcript := s.transcriptPath(file.Cwd, file.SessionID)
		cwd := s.liveCwd(file.Cwd, file.PID, transcript, paneCwds[tmuxName])

		meta := protocol.Session{
			ID:             id,
			Kind:           protocol.KindClaude,
			NativeID:       file.SessionID,
			Name:           claudeName(file),
			Cwd:            cwd,
			State:          claudeState(file.Status),
			Inject:         inject,
			StartedAt:      file.StartedAt,
			LastActivityAt: file.UpdatedAt,
			// Claude's own registry names its process, so anything its tools
			// start — a dev server included — descends from this pid.
			AgentPID: file.PID,
		}

		// Older CLIs report a session blocked on a permission prompt as
		// "idle" (newer ones say "waiting"), and the registry never carries
		// the question itself — so its options are only visible by reading
		// the terminal. Finding one overrides the state, because "waiting on
		// you" is the truth and "idle" is not.
		if tmuxName != "" {
			if pane, err := s.capture(ctx, tmuxName); err == nil {
				s.applyPane(&meta, transcript, pane, s.styledCapture(ctx, tmuxName))
			}
		}
		if meta.LastActivityAt == 0 {
			meta.LastActivityAt = meta.StartedAt
		}

		model, cached := s.models.get(id)
		if !cached {
			model = modelFromTranscript(transcript, claudeModelOf)
			s.models.put(id, model)
		}
		meta.Model = model
		if switched, ok := s.switched(id, transcript); ok {
			meta.Model = switched
		}
		// Messages sent while it works wait in Claude Code's own queue until
		// the step ends; without this the phone showed nothing for them.
		working := meta.State == protocol.StateBusy || meta.State == protocol.StateWaitingInput
		meta.Queued = s.queue.pending(id, transcript, working)
		meta.CanSendQueued = tmuxName != "" && len(meta.Queued) > 0
		meta.Limit = s.limits.limit(ctx, id, transcript, meta.State, parser.ClaudeLimitLine)

		meta.Previous = s.previousOf(id, file.PID)
		found = append(found, meta)
		next[id] = claudeSession{
			meta:       meta,
			transcript: transcript,
			tmuxName:   tmuxName,
			pid:        file.PID,
		}
	}
	// A phone-launched Claude process has a known UUID before Claude creates
	// its registry. Publish the pane under that same ID so its first turn or a
	// trust prompt never makes the app navigate to an unknown session.
	for _, pane := range panes {
		uuid, ok := launchedClaudeUUID(pane.Name)
		if !ok || pane.Cwd == "" {
			continue
		}
		id := string(protocol.KindClaude) + ":" + uuid
		if _, registered := next[id]; registered {
			continue
		}
		started := pane.Created.UnixMilli()
		if pane.Created.IsZero() {
			started = time.Now().UnixMilli()
		}
		meta := protocol.Session{
			ID: id, Kind: protocol.KindClaude, NativeID: uuid,
			Name: filepath.Base(pane.Cwd), Cwd: pane.Cwd,
			State: protocol.StateIdle, Inject: protocol.InjectTmux,
			StartedAt: started, LastActivityAt: started, AgentPID: pane.PanePID,
		}
		transcript := s.transcriptPath(pane.Cwd, uuid)
		if screen, err := s.capture(ctx, pane.Name); err == nil {
			s.applyPane(&meta, transcript, screen, s.styledCapture(ctx, pane.Name))
		}
		found = append(found, meta)
		next[id] = claudeSession{meta: meta, transcript: transcript,
			tmuxName: pane.Name, pid: pane.PanePID}
	}

	live := make(map[string]bool, len(next))
	liveTranscripts := make(map[string]bool, len(next))
	for id, session := range next {
		live[id] = true
		if session.transcript != "" {
			liveTranscripts[session.transcript] = true
		}
	}
	s.models.forget(live)
	if s.cwds != nil {
		s.cwds.forget(liveTranscripts)
	}
	s.queue.forget(live)
	s.limits.forget(live)
	s.forgetClaudeQuestionSpecs(live)

	s.mu.Lock()
	s.sessions = next
	for id := range s.previous {
		if !live[id] {
			delete(s.previous, id)
		}
	}
	s.mu.Unlock()

	return found, nil
}

// previousOf is the conversation a session took over in its process: the
// last sweep saw the same process on another session. Remembered for as long
// as the session lives, so an app that connects later can still follow.
func (s *ClaudeSource) previousOf(id string, pid int) string {
	s.mu.Lock()
	defer s.mu.Unlock()
	if previous, ok := s.previous[id]; ok {
		return previous
	}
	if _, known := s.sessions[id]; known || pid <= 0 {
		return ""
	}
	for oldID, old := range s.sessions {
		if old.pid == pid && oldID != id {
			if s.previous == nil {
				s.previous = map[string]string{}
			}
			s.previous[id] = oldID
			return oldID
		}
	}
	return ""
}

func launchedClaudeUUID(name string) (string, bool) {
	const prefix = tmux.Prefix + "claude-"
	if !strings.HasPrefix(name, prefix) {
		return "", false
	}
	uuid := strings.TrimPrefix(name, prefix)
	if len(uuid) != 36 {
		return "", false
	}
	for i, character := range uuid {
		if i == 8 || i == 13 || i == 18 || i == 23 {
			if character != '-' {
				return "", false
			}
		} else if !((character >= '0' && character <= '9') || (character >= 'a' && character <= 'f')) {
			return "", false
		}
	}
	return uuid, true
}

func readBoundedFile(path string, limit int64) ([]byte, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	var body bytes.Buffer
	if _, err := body.ReadFrom(io.LimitReader(file, limit+1)); err != nil {
		return nil, err
	}
	if int64(body.Len()) > limit {
		return nil, fmt.Errorf("source: %s exceeds %d bytes", path, limit)
	}
	return body.Bytes(), nil
}

func validClaudeSessionID(id string) bool {
	if id == "" || len(id) > 256 {
		return false
	}
	for _, r := range id {
		if (r < 'a' || r > 'z') && (r < 'A' || r > 'Z') &&
			(r < '0' || r > '9') && r != '-' && r != '_' {
			return false
		}
	}
	return true
}

// transcriptPath resolves a session's JSONL file.
//
// Claude derives the directory by replacing both '/' and '.' in the cwd with
// '-', so /Users/me/.config/app becomes -Users-me--config-app. We compute that
// directly, then fall back to scanning for the session id — the rule is
// undocumented, and a wrong guess would silently show an empty feed.
func (s *ClaudeSource) transcriptPath(cwd, sessionID string) string {
	direct := filepath.Join(s.projectsDir(), claudeProjectSlug(cwd), sessionID+".jsonl")
	if _, err := os.Stat(direct); err == nil {
		return direct
	}

	matches, err := filepath.Glob(filepath.Join(s.projectsDir(), "*", sessionID+".jsonl"))
	if err == nil && len(matches) > 0 {
		return matches[0]
	}
	// Return the computed path anyway: the session may be new enough that the
	// transcript has not been created yet, and it will appear at this path.
	return direct
}

func claudeName(file claudeSessionFile) string {
	if file.Name != "" {
		return file.Name
	}
	if base := filepath.Base(file.Cwd); base != "." && base != string(filepath.Separator) {
		return base
	}
	return "claude"
}

// liveCwd returns the session's current working directory, tracking
// EnterWorktree / ExitWorktree, Bash `cd`, OS chdir, and sibling-worktree edits
// while preserving launchCwd when the session has not moved.
func (s *ClaudeSource) liveCwd(launchCwd string, pid int, transcript, paneCwd string) string {
	if s.cwds != nil {
		if c := s.cwds.lookup(transcript, launchCwd, claudeTranscriptLiveCwdRange); c != "" {
			if moved := preferLiveDir(launchCwd, c); moved != launchCwd {
				return moved
			}
		}
	}
	procFn := s.processCwd
	if procFn == nil {
		procFn = liveProcessCwd
	}
	if moved := preferLiveDir(launchCwd, procFn(pid)); moved != launchCwd {
		return moved
	}
	return preferLiveDir(launchCwd, paneCwd)
}

func claudeState(status string) protocol.State {
	switch status {
	case "busy":
		return protocol.StateBusy
	case "idle":
		return protocol.StateIdle
	case "waiting":
		// Newer CLIs (2.1.289 at least) report a session blocked on a
		// permission prompt, a question or any other dialog this way, with
		// what it waits for in waitingFor. Older ones said "idle".
		return protocol.StateWaitingInput
	default:
		// Older CLI versions omit the field; assume idle rather than inventing
		// activity the user would see as a spinning dot that never settles.
		return protocol.StateIdle
	}
}

// Page implements Source.
func (s *ClaudeSource) Page(ctx context.Context, sessionID, before string, limit int) (protocol.Page, error) {
	transcript, ok := s.transcriptFor(sessionID)
	if !ok {
		return protocol.Page{}, fmt.Errorf("source: unknown claude session %q", sessionID)
	}

	// A fresh parser per page is correct: reading backwards, a tool result
	// is met before its call, so pairing resolves within the page — as long as
	// the page does not stop between the two, which Unsettled prevents.
	p := parser.NewClaudeParser(sessionID)
	opts := jsonl.BackwardOptions{
		Want:         limit,
		MaxScanBytes: jsonl.DefaultScanBytes,
		Map:          p.Parse,
		Unsettled:    p.AwaitingCalls,
	}
	if before != "" {
		offset, err := strconv.ParseInt(before, 10, 64)
		if err != nil {
			return protocol.Page{}, fmt.Errorf("source: bad cursor %q: %w", before, err)
		}
		opts.Before = &offset
	}

	result, err := jsonl.CollectBackwardContext(ctx, transcript, opts)
	if err != nil {
		if os.IsNotExist(err) {
			// The session exists but has not written anything yet.
			return protocol.NewPage(sessionID, nil, "", false), nil
		}
		return protocol.Page{}, err
	}

	cursor := ""
	if result.HasMore {
		cursor = strconv.FormatInt(result.NextCursor, 10)
	}
	return protocol.NewPage(sessionID, result.Messages, cursor, result.HasMore), nil
}

// followInterval is how often a followed transcript is checked for new lines.
// Only the session the user currently has open is followed, so this is one
// stat call per tick, not one per session.
const followInterval = 250 * time.Millisecond

// Follow implements Source.
func (s *ClaudeSource) Follow(ctx context.Context, sessionID string, out chan<- []protocol.Message) error {
	s.mu.RLock()
	session, ok := s.sessions[sessionID]
	s.mu.RUnlock()
	if !ok {
		// An ended session read from the folder list has a transcript but no
		// live process. Nothing will append to it, so following is a no-op
		// rather than an error: the app subscribes on every session it opens,
		// and refusing here would surface as a failure on a screen that is
		// working exactly as intended.
		if _, past := s.pastTranscript(sessionID); past {
			<-ctx.Done()
			return ctx.Err()
		}
		return fmt.Errorf("source: unknown claude session %q", sessionID)
	}

	// One parser for the lifetime of the follow, so a tool call recorded now
	// can be settled by a result that arrives seconds later.
	p := parser.NewClaudeParser(sessionID)

	tail := jsonl.NewTail(session.transcript)
	// Start at the end: the backlog belongs to Page, which the app calls
	// separately. Streaming it here would duplicate the whole history. The
	// parser is primed with the stretch before it first, so a call already
	// running is settled when its result arrives. See primeFollow.
	if err := primeFollow(tail, p.Parse); err != nil && !os.IsNotExist(err) {
		return err
	}

	ticker := time.NewTicker(followInterval)
	defer ticker.Stop()

	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-ticker.C:
			lines, err := tail.Read()
			if err != nil {
				if os.IsNotExist(err) {
					continue // transcript not created yet
				}
				return err
			}
			var batch []protocol.Message
			for _, line := range lines {
				batch = append(batch, p.Parse(line.Text, line.Offset)...)
			}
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

// processAlive reports whether a pid is still running.
//
// Signal 0 performs the permission and existence checks without delivering
// anything. EPERM means the process exists but belongs to another user, which
// still counts as alive.
func processAlive(pid int) bool {
	if pid <= 0 {
		return false
	}
	proc, err := os.FindProcess(pid)
	if err != nil {
		return false
	}
	err = proc.Signal(syscall.Signal(0))
	return err == nil || err == syscall.EPERM
}
