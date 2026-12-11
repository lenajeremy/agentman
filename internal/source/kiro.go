package source

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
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

// Kiro CLI keeps each session as a family of files in ~/.kiro/sessions/cli:
//
//	<id>.json   metadata: cwd, title, created_at, model
//	<id>.jsonl  the conversation, one event per line
//	<id>.lock   {"pid":…,"started_at":…} while a process has the session open
//
// The lock is what makes Kiro nearly as tractable as Claude. It names the
// process that owns the session, and that process descends from the terminal
// running the Kiro interface — so a session is matched to its tmux pane by
// process ancestry, exactly, rather than by guessing from a directory.
//
// None of this is a published interface. Everything that depends on the layout
// is in this file and parser/kiro.go, so a CLI upgrade breaks in one place.

// kiroPanePrefix names the tmux sessions `am kiro` and the phone launch
// create. The name rather than the running command identifies them: the pane
// runs `kiro-cli`, but a bare pane has not written any session files yet.
const kiroPanePrefix = tmux.Prefix + "kiro-"

// maxKiroMetaBytes bounds the metadata file. It grows by a few kilobytes a
// turn, so this is room for a very long session, not a typical one.
const maxKiroMetaBytes = 32 << 20

// maxKiroTranscriptBytes bounds how much of a transcript a page or a follow
// parses. Kiro timestamps only prompts, so replies are ordered by carrying the
// last prompt's time forwards — which needs a forward read. Past this size
// only the most recent part is read, and the parser picks up at the first
// prompt inside it.
const maxKiroTranscriptBytes int64 = 64 << 20

// KiroSource observes Kiro CLI sessions.
type KiroSource struct {
	home string

	// Injectable so discovery can be tested without tmux or a process table.
	listPanes         func(context.Context) ([]tmux.Session, error)
	snapshotProcesses func(context.Context) (*tmux.ProcessTree, error)
	capturePane       func(context.Context, string) (string, error)
	captureScrollback func(context.Context, string, int) (string, error)
	// sendKeys presses named keys in a pane and sendText types a message and
	// submits it; injectable so answering can be tested against a pane that
	// is only a description.
	sendKeys func(context.Context, string, ...string) error
	sendText func(context.Context, string, string) error
	// killPane closes one of Agentman's panes, for a move into Agentman.
	killPane func(context.Context, string) error
	// models is Kiro's model list, fetched in the background; see kiro_switch.go.
	models *kiroModelCatalog
	// cwds tracks sibling-worktree edits for Kiro sessions; processCwd reads OS cwd.
	cwds       *cwdCache
	processCwd func(int) string
	// acp is the sessions run through Kiro's ACP server, and acpDial starts
	// one (kiroACPDial when nil); see kiro_acp.go.
	acp     kiroACP
	acpDial func(cwd string, handle func(acpEnvelope)) (*acpClient, error)

	// moves are the sessions being moved between a pane and ACP; see
	// kiro_handoff.go.
	movesMu sync.Mutex
	moves   map[string]kiroMove

	mu       sync.RWMutex
	sessions map[string]kiroSession
	// markerSeen holds the sessions whose turns have been seen to leave a
	// turn marker. Only for those does the absence of one mean idle: Kiro's
	// interface writes them, and a session some other program drives over
	// ACP may never have one.
	markerSeen map[string]bool

	// past holds transcripts of sessions that have already exited, found by
	// Past rather than by a sweep. See pastSessions.
	past pastSessions

	// cache keeps parsed metadata and each transcript's state keyed on file
	// size and time, so an unchanged session costs one stat per sweep.
	cacheMu sync.Mutex
	metas   map[string]kiroMetaEntry
	states  map[string]kiroStateEntry
	pages   map[string]kiroPageEntry
}

type kiroSession struct {
	meta       protocol.Session
	transcript string
	tmuxName   string
	status     kiroStatus
	// held says Kiro holds the chat's lock in this session's pane: it has
	// opened the chat there, rather than still starting.
	held bool
}

type kiroLock struct {
	PID       int    `json:"pid"`
	StartedAt string `json:"started_at"`
}

type kiroMeta struct {
	SessionID    string `json:"session_id"`
	Cwd          string `json:"cwd"`
	CreatedAt    string `json:"created_at"`
	Title        string `json:"title"`
	SessionState struct {
		// AgentName is the agent the session runs as. Kiro leaves it null in
		// the sessions it creates for subagents.
		AgentName     string `json:"agent_name"`
		RTSModelState struct {
			ModelInfo struct {
				ModelID string `json:"model_id"`
			} `json:"model_info"`
			ContextUsagePercentage *float64 `json:"context_usage_percentage"`
		} `json:"rts_model_state"`
	} `json:"session_state"`
}

type kiroMetaEntry struct {
	size  int64
	mtime time.Time
	meta  kiroMeta
}

type kiroStateEntry struct {
	size  int64
	mtime time.Time
	state protocol.State
}

type kiroPageEntry struct {
	size     int64
	mtime    time.Time
	messages []protocol.Message
	calls    []parser.KiroSubagentCall
}

// NewKiroSource creates an adapter rooted at the given home directory. An
// empty string uses the current user's home.
func NewKiroSource(home string) (*KiroSource, error) {
	if home == "" {
		var err error
		if home, err = os.UserHomeDir(); err != nil {
			return nil, err
		}
	}
	return &KiroSource{
		home:              home,
		listPanes:         tmux.List,
		snapshotProcesses: tmux.SnapshotProcessTree,
		capturePane:       tmux.Capture,
		captureScrollback: tmux.CaptureScrollback,
		sendKeys:          tmux.SendKeys,
		sendText:          tmux.Send,
		killPane:          tmux.Kill,
		models:            &kiroModelCatalog{fetch: kiroListModels},
		cwds:              newCwdCache(),
		processCwd:        liveProcessCwd,
		sessions:          map[string]kiroSession{},
		metas:             map[string]kiroMetaEntry{},
		states:            map[string]kiroStateEntry{},
		pages:             map[string]kiroPageEntry{},
	}, nil
}

// Kind implements Source.
func (s *KiroSource) Kind() protocol.Kind { return protocol.KindKiro }

func (s *KiroSource) sessionsDir() string {
	return filepath.Join(s.home, ".kiro", "sessions", "cli")
}

// Discover implements Source.
func (s *KiroSource) Discover(ctx context.Context) ([]protocol.Session, error) {
	entries, err := os.ReadDir(s.sessionsDir())
	if err != nil && !os.IsNotExist(err) {
		return nil, err
	}

	var panes []tmux.Session
	if s.listPanes != nil {
		all, _ := s.listPanes(ctx)
		for _, pane := range all {
			if strings.HasPrefix(pane.Name, kiroPanePrefix) {
				panes = append(panes, pane)
			}
		}
	}
	var locks []string
	for _, entry := range entries {
		if !entry.IsDir() && strings.HasSuffix(entry.Name(), ".lock") {
			locks = append(locks, strings.TrimSuffix(entry.Name(), ".lock"))
		}
	}
	var processes *tmux.ProcessTree
	var markers map[int]bool
	markersKnown := false
	if len(locks) > 0 {
		if s.snapshotProcesses != nil {
			processes, _ = s.snapshotProcesses(ctx)
		}
		markers, markersKnown = s.kiroTurnMarkers()
	}
	s.mu.RLock()
	markerSeen := s.markerSeen
	s.mu.RUnlock()
	nextSeen := map[string]bool{}
	if err := ctx.Err(); err != nil {
		return nil, err
	}

	found := []protocol.Session{}
	next := map[string]kiroSession{}
	claimed := map[string]bool{}

	for _, native := range locks {
		if !validClaudeSessionID(native) {
			continue
		}
		base := filepath.Join(s.sessionsDir(), native)
		raw, err := readBoundedFile(base+".lock", 4096)
		if err != nil {
			continue // released between the listing and the read
		}
		var lock kiroLock
		if json.Unmarshal(raw, &lock) != nil || !processAlive(lock.PID) {
			continue
		}
		// A crash leaves the lock behind, and in time the operating system
		// hands its pid to an unrelated program. When the snapshot says what
		// that pid runs now, require it to still be Kiro.
		if command := processes.Command(lock.PID); command != "" && !isKiroCommand(command) {
			continue
		}
		meta, ok := s.readMeta(base + ".json")
		if !ok {
			continue
		}

		id := string(protocol.KindKiro) + ":" + native
		tmuxName, previous, paneCwd := "", "", ""
		for _, pane := range panes {
			if !claimed[pane.Name] && processes.OwnsPID(pane.PanePID, lock.PID) {
				tmuxName = pane.Name
				paneCwd = pane.Cwd
				claimed[pane.Name] = true
				id, previous = kiroPaneSessionID(pane.Name, native)
				break
			}
		}

		transcript := base + ".jsonl"
		status := kiroMetaStatus(meta)
		cwd := s.liveCwd(meta.Cwd, lock.PID, transcript, paneCwd)
		session := protocol.Session{
			ID:        id,
			Kind:      protocol.KindKiro,
			NativeID:  native,
			Name:      kiroName(meta),
			Cwd:       cwd,
			State:     s.transcriptState(transcript),
			Inject:    protocol.InjectNone,
			Previous:  previous,
			StartedAt: parseRFC3339Millis(meta.CreatedAt, lock.StartedAt),
			// Kiro's shell tool runs commands under this process, so a dev
			// server started by the agent descends from it.
			AgentPID: lock.PID,
		}
		session.LastActivityAt = fileMillis(transcript, session.StartedAt)
		if markersKnown {
			busy := kiroMarkedBusy(markers, processes, lock.PID)
			if busy || markerSeen[native] {
				nextSeen[native] = true
				session.State = kiroMarkedState(session.State, busy,
					time.UnixMilli(session.LastActivityAt), time.Now())
			}
		}
		if tmuxName != "" {
			session.Inject = protocol.InjectTmux
			status = s.applyPane(ctx, &session, tmuxName, transcript, status)
		}
		status.apply(&session)
		s.offerSwitches(&session)
		found = append(found, session)
		next[id] = kiroSession{meta: session, transcript: transcript, tmuxName: tmuxName, status: status, held: tmuxName != ""}
	}

	// A pane with no session yet: Kiro is starting, or sitting at its first
	// prompt. It is still a session the user can type into.
	for _, pane := range panes {
		if claimed[pane.Name] {
			continue
		}
		id, _ := kiroPaneSessionID(pane.Name, "")
		chat := kiroPaneChat(pane.Name)
		if _, held := s.acpOwned(id); held || next[id].meta.ID != "" {
			// Its chat is open somewhere else, so Kiro will not open it here:
			// the pane is a pane of its own, not that chat.
			id, chat = string(protocol.KindKiro)+":"+tmuxID(pane.Name), ""
		}
		started := pane.Created.UnixMilli()
		if pane.Created.IsZero() {
			started = time.Now().UnixMilli()
		}
		session := protocol.Session{
			ID: id, Kind: protocol.KindKiro, Name: filepath.Base(pane.Cwd), Cwd: pane.Cwd,
			State: protocol.StateIdle, Inject: protocol.InjectTmux,
			StartedAt: started, LastActivityAt: started, AgentPID: pane.PanePID,
		}
		// A pane opened to carry on a chat is that chat while Kiro starts:
		// its thread keeps showing what was said.
		transcript := ""
		if chat != "" {
			base := filepath.Join(s.sessionsDir(), chat)
			session.NativeID, transcript = chat, base+".jsonl"
			if meta, ok := s.readMeta(base + ".json"); ok {
				session.Name = kiroName(meta)
			}
		}
		status := s.applyPane(ctx, &session, pane.Name, "", kiroStatus{})
		status.apply(&session)
		s.offerSwitches(&session)
		found = append(found, session)
		next[id] = kiroSession{meta: session, transcript: transcript, tmuxName: pane.Name, status: status}
	}

	// Sessions run through Kiro's ACP server are Agentman's to drive.
	found = s.applyACP(found, next)
	s.applyHandoff(found, next)
	found = s.applyMoves(found)

	s.mu.Lock()
	s.sessions = next
	s.markerSeen = nextSeen
	s.mu.Unlock()
	s.forgetCaches(next)
	return found, nil
}

// applyPane refines a session from its terminal, which knows more than the
// transcript: Kiro writes an event only once it is complete, so a reply being
// streamed, or a tool waiting on approval, looks the same on disk as a turn
// that has not started. Its status line also says the model and agent now,
// where the metadata says them as of the last turn; status is returned with
// whatever the pane added to it.
func (s *KiroSource) applyPane(
	ctx context.Context, session *protocol.Session, tmuxName, transcript string, status kiroStatus,
) kiroStatus {
	capture := s.capturePane
	if capture == nil {
		capture = tmux.Capture
	}
	pane, err := capture(ctx, tmuxName)
	if err != nil {
		return status
	}
	if live, ok := kiroPaneStatus(pane); ok {
		status = live
	}
	if found := s.detector(ctx, transcript, session.ID)(pane); found != nil {
		session.Question = kiroQuestion(found)
		session.State = protocol.StateWaitingInput
		return status
	}
	if state, ok := kiroPaneState(pane); ok {
		session.State = state
	}
	return status
}

// kiroPaneState reads Kiro's input line, which it redraws to say what the
// agent is doing. Only the last few lines are read: the same words could
// appear in the conversation above.
func kiroPaneState(pane string) (protocol.State, bool) {
	lines := strings.Split(strings.TrimRight(pane, "\n"), "\n")
	for i := len(lines) - 1; i >= 0 && i >= len(lines)-6; i-- {
		switch line := lines[i]; {
		case strings.Contains(line, "Kiro is working"):
			return protocol.StateBusy, true
		case strings.Contains(line, "ask a question or describe a task"):
			return protocol.StateIdle, true
		}
	}
	return "", false
}

// KiroReadyForInput reports whether a Kiro pane is idle at its prompt, with no
// menu open — the point at which a launch's first message can be typed in.
func KiroReadyForInput(pane string) bool {
	if question.DetectKiro(pane) != nil {
		return false
	}
	state, ok := kiroPaneState(pane)
	return ok && state == protocol.StateIdle
}

func isKiroCommand(command string) bool {
	return strings.HasPrefix(filepath.Base(command), "kiro-cli")
}

func kiroName(meta kiroMeta) string {
	if title := strings.Join(strings.Fields(meta.Title), " "); title != "" {
		if runes := []rune(title); len(runes) > 60 {
			return string(runes[:59]) + "…"
		}
		return title
	}
	if base := filepath.Base(meta.Cwd); base != "." && base != string(filepath.Separator) {
		return base
	}
	return "kiro"
}

// readMeta parses a session's metadata, reusing the last parse while the file
// is unchanged.
func (s *KiroSource) readMeta(path string) (kiroMeta, bool) {
	info, err := os.Stat(path)
	if err != nil {
		return kiroMeta{}, false
	}
	s.cacheMu.Lock()
	cached, ok := s.metas[path]
	s.cacheMu.Unlock()
	if ok && cached.size == info.Size() && cached.mtime.Equal(info.ModTime()) {
		return cached.meta, true
	}
	raw, err := readBoundedFile(path, maxKiroMetaBytes)
	if err != nil {
		return kiroMeta{}, false
	}
	var meta kiroMeta
	if json.Unmarshal(raw, &meta) != nil {
		return kiroMeta{}, false
	}
	s.cacheMu.Lock()
	s.metas[path] = kiroMetaEntry{size: info.Size(), mtime: info.ModTime(), meta: meta}
	s.cacheMu.Unlock()
	return meta, true
}

// transcriptState decides busy or idle from the last event on disk.
//
// A turn ends with an assistant message that makes no tool call — the reply,
// or Kiro's "Response was interrupted by the user". Anything else last means
// the turn is still going: a prompt awaiting a reply, a tool call awaiting its
// result, or a result awaiting the next step.
func (s *KiroSource) transcriptState(path string) protocol.State {
	info, err := os.Stat(path)
	if err != nil {
		return protocol.StateIdle
	}
	s.cacheMu.Lock()
	cached, ok := s.states[path]
	s.cacheMu.Unlock()
	if ok && cached.size == info.Size() && cached.mtime.Equal(info.ModTime()) {
		return cached.state
	}
	state := protocol.StateIdle
	if line, err := lastLine(path, 32<<20); err == nil && line != "" {
		state = kiroLineState(line)
	}
	s.cacheMu.Lock()
	s.states[path] = kiroStateEntry{size: info.Size(), mtime: info.ModTime(), state: state}
	s.cacheMu.Unlock()
	return state
}

func kiroLineState(line string) protocol.State {
	var event struct {
		Kind string `json:"kind"`
		Data struct {
			Content []struct {
				Kind string `json:"kind"`
			} `json:"content"`
		} `json:"data"`
	}
	if json.Unmarshal([]byte(line), &event) != nil {
		return protocol.StateIdle
	}
	switch event.Kind {
	case "Prompt", "ToolResults":
		return protocol.StateBusy
	case "AssistantMessage":
		for _, block := range event.Data.Content {
			if block.Kind == "toolUse" {
				return protocol.StateBusy
			}
		}
	}
	return protocol.StateIdle
}

func (s *KiroSource) forgetCaches(live map[string]kiroSession) {
	keep := map[string]bool{}
	for _, session := range live {
		if session.transcript != "" {
			keep[session.transcript] = true
			keep[strings.TrimSuffix(session.transcript, ".jsonl")+".json"] = true
		}
	}
	s.cacheMu.Lock()
	defer s.cacheMu.Unlock()
	for path := range s.metas {
		if !keep[path] {
			delete(s.metas, path)
		}
	}
	for path := range s.states {
		if !keep[path] {
			delete(s.states, path)
		}
	}
	for path := range s.pages {
		if !keep[path] {
			delete(s.pages, path)
		}
	}
	if s.cwds != nil {
		s.cwds.forget(keep)
	}
}

func (s *KiroSource) liveCwd(baseCwd string, pid int, transcript, paneCwd string) string {
	cwd := baseCwd
	procFn := s.processCwd
	if procFn == nil {
		procFn = liveProcessCwd
	}
	cwd = preferLiveDir(cwd, procFn(pid))
	if cwd == baseCwd {
		cwd = preferLiveDir(cwd, paneCwd)
	}
	if cwd == baseCwd && s.cwds != nil {
		if wt := s.cwds.lookup(transcript, baseCwd, kiroTranscriptWorktreeCwdRange); wt != "" {
			cwd = preferLiveDir(baseCwd, wt)
		}
	}
	return cwd
}

func (s *KiroSource) session(sessionID string) (kiroSession, error) {
	s.mu.RLock()
	session, ok := s.sessions[sessionID]
	s.mu.RUnlock()
	if ok {
		return session, nil
	}
	// A session Past found from the folder list has a transcript and no live
	// process, so it reads exactly like a live one with nothing appending.
	if past, isPast := s.pastKiroSession(sessionID); isPast {
		return past, nil
	}
	return kiroSession{}, fmt.Errorf("source: unknown kiro session %q", sessionID)
}

// Page implements Source.
//
// The cursor is the index of the oldest message already shown. Kiro only ever
// appends, and a settled tool call replaces its running row in place, so an
// index never shifts under a client paging backwards.
func (s *KiroSource) Page(ctx context.Context, sessionID, before string, limit int) (protocol.Page, error) {
	session, err := s.session(sessionID)
	if err != nil {
		return protocol.Page{}, err
	}
	if session.transcript == "" {
		return s.withFailure(protocol.NewPage(sessionID, nil, "", false), before), nil
	}
	messages, calls, err := s.readTranscriptCalls(ctx, session.transcript, sessionID)
	if err != nil {
		if os.IsNotExist(err) {
			// Refused before Kiro wrote anything: the notice is all there is.
			return s.withFailure(protocol.NewPage(sessionID, nil, "", false), before), nil
		}
		return protocol.Page{}, err
	}
	// Subagents keep their own transcripts, so their rows are placed fresh on
	// every page rather than cached with the parent's.
	messages = s.withSubagents(ctx, sessionID, session.transcript, messages, calls)
	end := len(messages)
	if before != "" {
		index, err := strconv.Atoi(before)
		if err != nil || index < 0 {
			return protocol.Page{}, fmt.Errorf("source: bad cursor %q", before)
		}
		end = min(index, len(messages))
	}
	if limit <= 0 {
		limit = 30
	}
	start := max(0, end-limit)
	page := append([]protocol.Message(nil), messages[start:end]...)
	cursor := ""
	if start > 0 {
		cursor = strconv.Itoa(start)
	}
	return s.withFailure(protocol.NewPage(sessionID, page, cursor, start > 0), before), nil
}

// withFailure ends the newest page with the notice for a turn Kiro refused,
// which its transcript has no record of.
func (s *KiroSource) withFailure(page protocol.Page, before string) protocol.Page {
	failed, ok := s.acpFailure(page.SessionID)
	if !ok || before != "" {
		return page
	}
	if n := len(page.Messages); n > 0 && page.Messages[n-1].Ts >= failed.Ts {
		failed.Ts = page.Messages[n-1].Ts + 1
	}
	page.Messages = append(page.Messages, failed)
	return page
}

// readTranscript parses a whole transcript into its feed, reusing the last
// parse while the file is unchanged.
func (s *KiroSource) readTranscript(ctx context.Context, path, sessionID string) ([]protocol.Message, error) {
	messages, _, err := s.readTranscriptCalls(ctx, path, sessionID)
	return messages, err
}

// readTranscriptCalls is readTranscript, with the subagent calls the
// transcript records.
func (s *KiroSource) readTranscriptCalls(
	ctx context.Context, path, sessionID string,
) ([]protocol.Message, []parser.KiroSubagentCall, error) {
	info, err := os.Stat(path)
	if err != nil {
		return nil, nil, err
	}
	s.cacheMu.Lock()
	cached, ok := s.pages[path]
	s.cacheMu.Unlock()
	if ok && cached.size == info.Size() && cached.mtime.Equal(info.ModTime()) {
		return cached.messages, cached.calls, nil
	}

	p := parser.NewKiroParser(sessionID)
	var messages []protocol.Message
	at := map[string]int{}
	_, err = kiroReadForward(ctx, path, info, p, func(batch []protocol.Message) {
		for _, message := range batch {
			// A tool result re-emits its call under the same id; replace the
			// running row where it stands rather than adding a second one.
			if index, seen := at[message.ID]; seen {
				messages[index] = message
				continue
			}
			at[message.ID] = len(messages)
			messages = append(messages, message)
		}
	})
	if err != nil {
		return nil, nil, err
	}
	calls := p.SubagentCalls()
	s.cacheMu.Lock()
	s.pages[path] = kiroPageEntry{size: info.Size(), mtime: info.ModTime(), messages: messages, calls: calls}
	s.cacheMu.Unlock()
	return messages, calls, nil
}

// kiroReadForward feeds a transcript to p from its start — or from the start of
// its last maxKiroTranscriptBytes — and returns the tail positioned at its end,
// ready to follow.
func kiroReadForward(
	ctx context.Context,
	path string,
	info os.FileInfo,
	p *parser.KiroParser,
	emit func([]protocol.Message),
) (*jsonl.Tail, error) {
	tail := jsonl.NewTail(path)
	skipPartial := false
	if info != nil && info.Size() > maxKiroTranscriptBytes {
		tail.SeekToOffset(info.Size() - maxKiroTranscriptBytes)
		skipPartial = true
	}
	for {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		lines, err := tail.Read()
		if err != nil {
			return nil, err
		}
		if len(lines) == 0 {
			return tail, nil
		}
		for _, line := range lines {
			if skipPartial {
				// The window starts mid-line; the first line is a fragment.
				skipPartial = false
				continue
			}
			if batch := p.Parse(line.Text, line.Offset); len(batch) > 0 {
				emit(batch)
			}
		}
	}
}

// Follow implements Source.
func (s *KiroSource) Follow(ctx context.Context, sessionID string, out chan<- []protocol.Message) error {
	session, err := s.session(sessionID)
	if err != nil {
		return err
	}

	var (
		path string
		tail *jsonl.Tail
		p    *parser.KiroParser
	)
	// attach reads the transcript up to its end without sending anything: the
	// backlog belongs to Page. What it builds is the parser's memory — the
	// current turn's time and the calls awaiting results — so the next line
	// appended is stamped and paired correctly.
	attach := func(transcript string) error {
		path, tail, p = transcript, nil, parser.NewKiroParser(sessionID)
		if transcript == "" {
			return nil
		}
		info, err := os.Stat(transcript)
		if err != nil {
			if os.IsNotExist(err) {
				tail = jsonl.NewTail(transcript)
				return nil
			}
			return err
		}
		tail, err = kiroReadForward(ctx, transcript, info, p, func([]protocol.Message) {})
		return err
	}
	if err := attach(session.transcript); err != nil {
		return err
	}
	// Subagents running under this session; see kiro_subagents.go.
	children := newKiroChildFollow(sessionID, path, p.SubagentCalls())

	// The reply being written, as last read off the pane; see kiro_stream.go.
	var stream kiroStreamPreview
	// The calls an ACP session is running; see kiro_acp.go.
	var calls kiroACPFollow
	// The refused turn's notice last sent, so each is sent once.
	sentFailure := ""
	if failed, ok := s.acpFailure(sessionID); ok {
		sentFailure = failed.ID
	}

	ticker := time.NewTicker(followInterval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-ticker.C:
		}
		// The pane can move to a different session — Kiro resumes one, or a
		// phone-launched pane writes its first files — and a follow held on
		// the old path would go quiet. Everything in a newly bound transcript
		// is new to this subscription, so it is read from the start.
		current, err := s.session(sessionID)
		if err != nil {
			return fmt.Errorf("source: kiro session %q ended", sessionID)
		}
		if current.transcript != path {
			path, tail, p = current.transcript, jsonl.NewTail(current.transcript), parser.NewKiroParser(sessionID)
			children = newKiroChildFollow(sessionID, path, nil)
		}
		if tail == nil {
			continue
		}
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
		batch = stream.update(batch, sessionID, func() (string, string, int64, bool) {
			return s.streamingReply(ctx, current, p)
		})
		if live := s.acpTools(sessionID); len(live) > 0 || len(calls.sent) > 0 {
			_, _, nextTs := p.TurnState()
			batch = calls.merge(batch, live, nextTs)
		}
		if path != "" {
			batch = append(batch, children.read(ctx, s, p.SubagentCalls(), time.Now())...)
		}
		if failed, ok := s.acpFailure(sessionID); ok && failed.ID != sentFailure {
			sentFailure = failed.ID
			batch = append(batch, failed)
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

// kiroStreamPreview is the reply a follow last read off the pane.
type kiroStreamPreview struct {
	id   string
	text string
	ts   int64
}

// update adds to a batch read from the transcript what the pane shows of the
// reply being written.
//
// A record that lands ends the preview. Usually it is the finished reply,
// under the preview's own id, and replaces it in place; if it is not — the
// message was a tool call after all — the preview is withdrawn with an empty
// text under its id. Otherwise the pane is read, and the preview sent again
// only when it has grown.
func (preview *kiroStreamPreview) update(
	batch []protocol.Message, sessionID string, read func() (string, string, int64, bool),
) []protocol.Message {
	if len(batch) > 0 && preview.id != "" {
		claimed := false
		for _, message := range batch {
			claimed = claimed || message.ID == preview.id
		}
		if !claimed {
			batch = append(batch, protocol.Message{
				ID: preview.id, SessionID: sessionID, Role: protocol.RoleAssistant, Ts: preview.ts,
			})
		}
		*preview = kiroStreamPreview{}
	}
	text, id, ts, ok := read()
	if !ok || (id == preview.id && text == preview.text) {
		return batch
	}
	*preview = kiroStreamPreview{id: id, text: text, ts: ts}
	return append(batch, protocol.Message{
		ID: id, SessionID: sessionID, Role: protocol.RoleAssistant, Ts: ts, Text: text,
	})
}

// Inject implements Injector.
func (s *KiroSource) Inject(ctx context.Context, sessionID, text string) (protocol.InjectMode, error) {
	if st, owned := s.acpOwned(sessionID); owned {
		if err := s.sendACP(ctx, st, text); err != nil {
			return protocol.InjectNone, err
		}
		return protocol.InjectAPI, nil
	}
	session, err := s.session(sessionID)
	if err != nil {
		return protocol.InjectNone, err
	}
	if session.tmuxName == "" {
		return protocol.InjectNone, errors.New(
			"source: this session cannot receive messages — start it with `am kiro` to enable sending")
	}
	if err := s.refuseSendIntoOverlay(ctx, session.tmuxName); err != nil {
		return protocol.InjectNone, err
	}
	// Mid-turn, Kiro reads typed text as steering for the running turn rather
	// than as a new prompt. That is the right behaviour for a message sent
	// while the agent works, so nothing needs to wait for the turn to end.
	send := tmux.Send
	if kiroMentions(text) {
		// An @word naming a file opens Kiro's file menu, and it stays open
		// to the end of the line: Enter would swap the rest of the message
		// for the file and send nothing.
		send = func(ctx context.Context, name, text string) error {
			return tmux.SendClosingMenu(ctx, name, text, kiroFileMenu)
		}
	}
	if err := send(ctx, session.tmuxName, text); err != nil {
		return protocol.InjectNone, err
	}
	return protocol.InjectTmux, nil
}

// kiroMentions is whether a message has an @word that can open Kiro's file
// menu: an @ at the start or after a space.
func kiroMentions(text string) bool {
	for _, word := range strings.Fields(text) {
		if strings.HasPrefix(word, "@") && len(word) > 1 {
			return true
		}
	}
	return false
}

// kiroFileMenu is whether Kiro's file menu shows under the prompt, by its
// footer (2.37): "esc to cancel · ↵ to select".
func kiroFileMenu(pane string) bool {
	return strings.Contains(pane, "esc to cancel · ↵ to select")
}

// Interrupt implements Interrupter.
func (s *KiroSource) Interrupt(ctx context.Context, sessionID string) error {
	if st, owned := s.acpOwned(sessionID); owned {
		return s.interruptACP(st)
	}
	session, err := s.session(sessionID)
	if err != nil {
		return err
	}
	if session.tmuxName == "" {
		return errors.New("source: only sessions started with `am kiro` can be stopped from the phone")
	}
	return tmux.Escape(ctx, session.tmuxName)
}

// Answer implements Answerer.
func (s *KiroSource) Answer(ctx context.Context, sessionID string, answer protocol.QuestionAnswer) error {
	if st, owned := s.acpOwned(sessionID); owned {
		return s.answerACP(st, answer)
	}
	session, err := s.session(sessionID)
	if err != nil {
		return err
	}
	detect := s.detector(ctx, session.transcript, sessionID)
	shown := session.meta.Question
	if shown != nil && strings.HasSuffix(shown.Prompt, question.KiroFeedbackLevel) {
		return s.answerFeedback(ctx, session.tmuxName, shown, answer, detect)
	}
	if shown != nil && strings.TrimSpace(answer.Text) != "" && len(answer.Options) == 0 {
		return s.answerWithReason(ctx, session.tmuxName, shown, answer, detect)
	}
	return answerMenu(ctx, s.capturePane, session.tmuxName, session.meta.Question, answer, detect)
}

// CurrentQuestion implements QuestionInspector.
func (s *KiroSource) CurrentQuestion(ctx context.Context, sessionID string) (*protocol.Question, error) {
	if st, owned := s.acpOwned(sessionID); owned {
		s.acp.mu.Lock()
		defer s.acp.mu.Unlock()
		if st.pending == nil {
			return nil, nil
		}
		return st.pending.question, nil
	}
	session, err := s.session(sessionID)
	if err != nil || session.tmuxName == "" {
		return nil, err
	}
	found, err := paneMenu(ctx, s.capturePane, session.tmuxName, s.detector(ctx, session.transcript, sessionID))
	if err != nil || found == nil {
		return nil, err
	}
	return kiroQuestion(found), nil
}

// parseRFC3339Millis returns the first of values that parses, in milliseconds.
func parseRFC3339Millis(values ...string) int64 {
	for _, value := range values {
		if t, err := time.Parse(time.RFC3339Nano, value); err == nil {
			return t.UnixMilli()
		}
	}
	return time.Now().UnixMilli()
}

// fileMillis is a file's modification time in milliseconds, or fallback.
func fileMillis(path string, fallback int64) int64 {
	if info, err := os.Stat(path); err == nil {
		return info.ModTime().UnixMilli()
	}
	return fallback
}

// lastLine returns the final complete line of a file, reading at most limit
// bytes from its end.
func lastLine(path string, limit int64) (string, error) {
	file, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return "", err
	}
	size := info.Size()
	window := int64(64 << 10)
	for {
		window = min(window, size, limit)
		buf := make([]byte, window)
		if _, err := file.ReadAt(buf, size-window); err != nil {
			return "", err
		}
		text := strings.TrimRight(string(buf), "\n")
		if cut := strings.LastIndexByte(text, '\n'); cut >= 0 {
			return text[cut+1:], nil
		}
		if window == size || window == limit {
			// One line fills the whole window: it is the whole file, or too
			// long to read. Either way this is as much as there is.
			if window == size {
				return text, nil
			}
			return "", fmt.Errorf("source: last line of %s exceeds %d bytes", path, limit)
		}
		window *= 4
	}
}
