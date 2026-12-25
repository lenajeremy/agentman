package source

import (
	"context"
	"errors"
	"fmt"
	"os"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/lenajeremy/agentman/internal/protocol"
	"github.com/lenajeremy/agentman/internal/tmux"
)

// Registry fans discovery out across every adapter and routes per-session
// calls back to whichever adapter owns that session.
//
// Session IDs are prefixed with their kind ("claude:...", "codex:..."), so
// routing is a string split rather than a lookup table that could drift out of
// sync with what was discovered.
type Registry struct {
	mu      sync.RWMutex
	sources map[protocol.Kind]Source
	// last keeps the most recent successful snapshot per adapter. A transient
	// API/read error must not announce every session of that kind as ended and
	// tear down its live follows; the next successful empty snapshot is what
	// confirms they are genuinely gone.
	last map[protocol.Kind][]protocol.Session

	// folderIndex caches the scan of every agent's store behind folderIndexTTL.
	// See folders.go.
	folderMu      sync.Mutex
	folderIndex   *FolderIndex
	folderBuiltAt time.Time
	// pastByDir caches one directory's finished sessions; see pastListingTTL.
	pastByDir map[string]pastListing
	// ended is the sessions the user ended that have no pane to close.
	ended *endedSessions
}

// MaxPageMessages bounds a direct history request. The relay-facing daemon
// uses a smaller wire-oriented page size, while the terminal can reasonably
// print more at once. Keeping the source boundary finite prevents any caller
// from turning a user-controlled limit into a large allocation or API request.
const MaxPageMessages = 100

// ValidatePageLimit rejects invalid pagination before it reaches an adapter.
func ValidatePageLimit(limit int) error {
	if limit <= 0 || limit > MaxPageMessages {
		return fmt.Errorf("message limit must be between 1 and %d", MaxPageMessages)
	}
	return nil
}

// NewRegistry creates an empty registry.
func NewRegistry() *Registry {
	return &Registry{
		sources: map[protocol.Kind]Source{},
		last:    map[protocol.Kind][]protocol.Session{},
		ended:   newEndedSessions(""),
	}
}

// Add registers an adapter.
func (r *Registry) Add(s Source) {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.sources[s.Kind()] = s
	delete(r.last, s.Kind())
}

// Kinds lists the registered adapter kinds, sorted for stable output.
func (r *Registry) Kinds() []protocol.Kind {
	r.mu.RLock()
	defer r.mu.RUnlock()
	kinds := make([]protocol.Kind, 0, len(r.sources))
	for kind := range r.sources {
		kinds = append(kinds, kind)
	}
	slices.Sort(kinds)
	return kinds
}

// Discover queries every adapter and returns the combined session list.
//
// One adapter failing must not blank the whole list — a broken Codex install
// should not hide running Claude sessions — so errors are collected and
// returned alongside whatever did succeed.
func (r *Registry) Discover(ctx context.Context) ([]protocol.Session, error) {
	r.mu.RLock()
	sources := make([]Source, 0, len(r.sources))
	for _, s := range r.sources {
		sources = append(sources, s)
	}
	r.mu.RUnlock()

	// The adapters run side by side, and most of them list the tmux panes,
	// read the process table and capture panes. One sweep asks each of those
	// once; see tmux.WithSweep. The memory ends with the sweep.
	ctx, sweepDone := tmux.WithSweep(ctx)
	defer sweepDone()

	var (
		mu       sync.Mutex
		all      []protocol.Session
		failures []string
		wg       sync.WaitGroup
	)

	for _, s := range sources {
		wg.Add(1)
		go func(s Source) {
			defer wg.Done()
			sessions, err := s.Discover(ctx)
			if err != nil && sessions == nil {
				r.mu.RLock()
				sessions = append([]protocol.Session(nil), r.last[s.Kind()]...)
				r.mu.RUnlock()
			} else {
				// A non-nil slice alongside an error is an adapter-owned partial
				// snapshot. OpenCode uses this to merge the last known routes from
				// one failed local server with fresh data from the others.
				r.mu.Lock()
				r.last[s.Kind()] = append([]protocol.Session(nil), sessions...)
				r.mu.Unlock()
			}
			mu.Lock()
			defer mu.Unlock()
			if err != nil {
				failures = append(failures, fmt.Sprintf("%s: %v", s.Kind(), err))
			}
			all = append(all, sessions...)
		}(s)
	}
	wg.Wait()

	// The next sweep reads every pane no terminal shows at a size an agent's
	// question fits in. From the sweep's listing: no tmux run unless a
	// window is too small.
	tmux.MakeRoom(ctx)

	all = r.ended.without(all)
	all = slices.DeleteFunc(all, func(s protocol.Session) bool {
		return IsHelperFolder(s.Cwd)
	})
	SortSessions(all)

	if len(failures) > 0 {
		sort.Strings(failures)
		return all, fmt.Errorf("source: %s", strings.Join(failures, "; "))
	}
	return all, nil
}

// SortSessions puts the list in the order the app's agent screen relies on:
// sessions blocked on the user first (they are the ones going nowhere without
// attention), then busy ones, then everything else by recency.
func SortSessions(sessions []protocol.Session) {
	// Insertion keeps equal sessions in their discovery order without relying
	// on the standard library's comparator implementation details.
	for i := 1; i < len(sessions); i++ {
		for j := i; j > 0 && sessionBefore(sessions[j], sessions[j-1]); j-- {
			sessions[j], sessions[j-1] = sessions[j-1], sessions[j]
		}
	}
}

func sessionBefore(left, right protocol.Session) bool {
	if lp, rp := statePriority(left.State), statePriority(right.State); lp != rp {
		return lp < rp
	}
	return left.LastActivityAt > right.LastActivityAt
}

func statePriority(s protocol.State) int {
	switch s {
	case protocol.StateWaitingInput:
		return 0
	case protocol.StateBusy:
		return 1
	case protocol.StateIdle:
		return 2
	default:
		return 3
	}
}

// Page routes a scrollback request to the owning adapter.
func (r *Registry) Page(ctx context.Context, sessionID, before string, limit int) (protocol.Page, error) {
	if err := ValidatePageLimit(limit); err != nil {
		return protocol.Page{}, err
	}
	s, err := r.forSession(sessionID)
	if err != nil {
		return protocol.Page{}, err
	}
	return s.Page(ctx, sessionID, before, limit)
}

// Follow routes a live-tail request to the owning adapter.
func (r *Registry) Follow(ctx context.Context, sessionID string, out chan<- []protocol.Message) error {
	s, err := r.forSession(sessionID)
	if err != nil {
		return err
	}
	return s.Follow(ctx, sessionID, out)
}

// Inject routes a message to the owning adapter, reporting InjectNone when
// that adapter has no delivery channel.
func (r *Registry) Inject(ctx context.Context, sessionID, text string) (protocol.InjectMode, error) {
	s, err := r.forSession(sessionID)
	if err != nil {
		return protocol.InjectNone, err
	}
	injector, ok := s.(Injector)
	if !ok {
		return protocol.InjectNone, fmt.Errorf("source: %s sessions cannot receive messages yet", s.Kind())
	}
	return injector.Inject(ctx, sessionID, text)
}

// Answerer is implemented by adapters that can resolve a pending question.
type Answerer interface {
	Answer(ctx context.Context, sessionID string, answer protocol.QuestionAnswer) error
}

// QuestionMover is implemented by adapters whose forms ask several questions
// that can be moved between without answering.
type QuestionMover interface {
	MoveQuestion(ctx context.Context, sessionID, questionID string, step int) error
}

// QuestionCloser is implemented by adapters whose agents' questions can be
// closed unanswered, leaving the agent waiting for a message.
type QuestionCloser interface {
	CloseQuestion(ctx context.Context, sessionID, questionID string) error
}

// QuestionInspector is implemented by terminal adapters that can cheaply
// re-read one live pane. It lets a Stop hook distinguish a real completion
// from an agent that stopped only to ask the user something, without waiting
// for an unrelated slow adapter in the next whole-registry discovery sweep.
type QuestionInspector interface {
	CurrentQuestion(ctx context.Context, sessionID string) (*protocol.Question, error)
}

// Interrupter is implemented by adapters that can stop an active turn.
type Interrupter interface {
	Interrupt(ctx context.Context, sessionID string) error
}

// QueueSender is implemented by adapters whose agent holds messages sent
// while it works and can be told to read them now.
type QueueSender interface {
	SendQueued(ctx context.Context, sessionID string) error
}

// SendQueued tells a session's agent to read the messages it is holding now,
// rather than when its current step ends.
func (r *Registry) SendQueued(ctx context.Context, sessionID string) error {
	s, err := r.forSession(sessionID)
	if err != nil {
		return err
	}
	sender, ok := s.(QueueSender)
	if !ok {
		return fmt.Errorf("source: %s sessions cannot send queued messages early", s.Kind())
	}
	return sender.SendQueued(ctx, sessionID)
}

// LaunchCursor starts a new managed Cursor conversation through the adapter's
// structured streaming channel. Terminal-launched chats stay on tmux.
func (r *Registry) LaunchCursor(ctx context.Context, cwd, prompt string, images []string) (string, error) {
	r.mu.RLock()
	s := r.sources[protocol.KindCursorCLI]
	r.mu.RUnlock()
	launcher, ok := s.(interface {
		Launch(context.Context, string, string, []string) (string, error)
	})
	if !ok {
		return "", fmt.Errorf("source: managed Cursor launch is unavailable")
	}
	return launcher.Launch(ctx, cwd, prompt, images)
}

// ResumeQueued starts durable managed-agent follow-ups after daemon startup.
func (r *Registry) ResumeQueued() {
	r.mu.RLock()
	s := r.sources[protocol.KindCursorCLI]
	r.mu.RUnlock()
	if resumable, ok := s.(interface{ ResumeQueued() }); ok {
		resumable.ResumeQueued()
	}
}

// ConnectCodex connects the Codex adapter to Codex's shared daemon, which
// says exactly which terminal Codex sessions are open. Only the long-running
// daemon does this; see CodexSource.ConnectAppServer.
func (r *Registry) ConnectCodex(version string) {
	r.mu.RLock()
	s := r.sources[protocol.KindCodex]
	r.mu.RUnlock()
	if connector, ok := s.(interface{ ConnectAppServer(string) }); ok {
		connector.ConnectAppServer(version)
	}
}

// Release stops driving a session, for an adapter that drives sessions only
// while it works (Muse); others have nothing to let go of.
func (r *Registry) Release(ctx context.Context, sessionID string, stop bool) error {
	s, err := r.forSession(sessionID)
	if err != nil {
		return err
	}
	if releaser, ok := s.(interface {
		Release(context.Context, string, bool) error
	}); ok {
		return releaser.Release(ctx, sessionID, stop)
	}
	return nil
}

// Reopen lists an ended session again in place, for an adapter whose
// sessions take a message without anything being started (Muse): it reports
// false when the session's adapter has no such thing, and the daemon reopens
// it the usual way instead.
func (r *Registry) Reopen(ctx context.Context, sessionID string) (bool, error) {
	r.ForgetEnded(sessionID)
	s, err := r.forSession(sessionID)
	if err != nil {
		return false, nil
	}
	reopener, ok := s.(interface {
		Reopen(context.Context, string) error
	})
	if !ok {
		return false, nil
	}
	return true, reopener.Reopen(ctx, sessionID)
}

// LaunchMuse starts a Muse session through Muse itself; see
// MuseSource.Launch.
func (r *Registry) LaunchMuse(ctx context.Context, dir, prompt string) (string, error) {
	r.mu.RLock()
	s := r.sources[protocol.KindMuse]
	r.mu.RUnlock()
	launcher, ok := s.(interface {
		Launch(context.Context, string, string) (string, error)
	})
	if !ok {
		return "", errors.New("source: Muse is not available")
	}
	return launcher.Launch(ctx, dir, prompt)
}

// ConnectMuse starts the Muse adapter's connection to Muse. Only the
// long-running daemon does this; see MuseSource.Connect.
func (r *Registry) ConnectMuse() {
	r.mu.RLock()
	s := r.sources[protocol.KindMuse]
	r.mu.RUnlock()
	if connector, ok := s.(interface{ Connect() }); ok {
		connector.Connect()
	}
}

// StartKiroACP starts a Kiro session through Kiro's ACP server; ErrNoKiroACP
// when it cannot, and Kiro starts in a pane as before. See kiro_acp.go.
func (r *Registry) StartKiroACP(ctx context.Context, dir, prompt string) (string, error) {
	kiro, ok := r.kiro()
	if !ok {
		return "", ErrNoKiroACP
	}
	return kiro.StartACPSession(ctx, dir, prompt)
}

// ResumeKiroACP carries an ended Kiro session on through Kiro's ACP server;
// ErrNoKiroACP when it cannot, and it reopens in a pane as before.
func (r *Registry) ResumeKiroACP(ctx context.Context, sessionID, cwd string) (string, error) {
	kiro, ok := r.kiro()
	if !ok {
		return "", ErrNoKiroACP
	}
	return kiro.ResumeACPSession(ctx, sessionID, cwd)
}

// Handoff is an adapter's side of moving a live session between a pane
// Agentman started and the agent Agentman runs itself (over Kiro's ACP
// server); see Session.Handoff. The daemon opens the other side in between.
type Handoff interface {
	// ReleaseDirect closes a session Agentman runs itself, between turns,
	// and waits until its agent has let go of the conversation. It returns
	// the folder the session ran in.
	ReleaseDirect(ctx context.Context, sessionID string) (string, error)
	// ReleasePane closes the pane Agentman started for a session, between
	// turns, and waits likewise.
	ReleasePane(ctx context.Context, sessionID string) (string, error)
	// ResumeDirect carries a session on in Agentman after its pane closed;
	// native is the agent's own id for the conversation. It returns the id
	// the session goes by now.
	ResumeDirect(ctx context.Context, sessionID, native, cwd string) (string, error)
}

// Handoff returns the adapter's side of moving a kind's sessions, when it
// can move them.
func (r *Registry) Handoff(kind protocol.Kind) (Handoff, bool) {
	r.mu.RLock()
	s := r.sources[kind]
	r.mu.RUnlock()
	handoff, ok := s.(Handoff)
	return handoff, ok
}

func (r *Registry) kiro() (*KiroSource, bool) {
	r.mu.RLock()
	defer r.mu.RUnlock()
	kiro, ok := r.sources[protocol.KindKiro].(*KiroSource)
	return kiro, ok
}

// StartCodexThread starts a Codex conversation on Codex's shared daemon, for
// the daemon to open a terminal on; ErrNoCodexDaemon when it cannot, and the
// launch opens Codex in a pane as before. See CodexSource.StartThread.
func (r *Registry) StartCodexThread(ctx context.Context, dir, prompt string, images []string) (string, error) {
	r.mu.RLock()
	s := r.sources[protocol.KindCodex]
	r.mu.RUnlock()
	starter, ok := s.(interface {
		StartThread(context.Context, string, string, []string) (string, error)
	})
	if !ok {
		return "", ErrNoCodexDaemon
	}
	return starter.StartThread(ctx, dir, prompt, images)
}

// EnableAsyncCursor makes daemon sends acknowledge once ACP accepts the turn.
// Standalone CLI sends remain attached until their child process finishes.
func (r *Registry) EnableAsyncCursor() {
	r.mu.RLock()
	s := r.sources[protocol.KindCursorCLI]
	r.mu.RUnlock()
	if async, ok := s.(interface{ EnableAsync() }); ok {
		async.EnableAsync()
	}
}

func (r *Registry) Close() {
	r.mu.RLock()
	defer r.mu.RUnlock()
	for _, s := range r.sources {
		if closer, ok := s.(interface{ Close() }); ok {
			closer.Close()
		}
	}
}

// Answer routes a decision to the adapter owning the session.
func (r *Registry) Answer(ctx context.Context, sessionID string, answer protocol.QuestionAnswer) error {
	s, err := r.forSession(sessionID)
	if err != nil {
		return err
	}
	answerer, ok := s.(Answerer)
	if !ok {
		return fmt.Errorf("source: %s questions cannot be answered remotely", s.Kind())
	}
	return answerer.Answer(ctx, sessionID, answer)
}

// MoveQuestion goes to another question of the form a session shows.
func (r *Registry) MoveQuestion(ctx context.Context, sessionID, questionID string, step int) error {
	s, err := r.forSession(sessionID)
	if err != nil {
		return err
	}
	mover, ok := s.(QuestionMover)
	if !ok {
		return fmt.Errorf("source: %s forms can't be moved through from here", s.Kind())
	}
	return mover.MoveQuestion(ctx, sessionID, questionID, step)
}

// CloseQuestion closes the question a session shows without answering it.
func (r *Registry) CloseQuestion(ctx context.Context, sessionID, questionID string) error {
	s, err := r.forSession(sessionID)
	if err != nil {
		return err
	}
	closer, ok := s.(QuestionCloser)
	if !ok {
		return fmt.Errorf("source: %s questions can't be closed from here", s.Kind())
	}
	return closer.CloseQuestion(ctx, sessionID, questionID)
}

// CurrentQuestion performs a targeted live check when the owning adapter
// supports one. A nil question with a nil error means the pane is not blocked.
func (r *Registry) CurrentQuestion(
	ctx context.Context,
	sessionID string,
) (*protocol.Question, error) {
	s, err := r.forSession(sessionID)
	if err != nil {
		return nil, err
	}
	inspector, ok := s.(QuestionInspector)
	if !ok {
		return nil, nil
	}
	return inspector.CurrentQuestion(ctx, sessionID)
}

// Interrupt routes cancellation to the adapter owning the session.
func (r *Registry) Interrupt(ctx context.Context, sessionID string) error {
	s, err := r.forSession(sessionID)
	if err != nil {
		return err
	}
	interrupter, ok := s.(Interrupter)
	if !ok {
		return fmt.Errorf("source: %s sessions cannot be interrupted remotely", s.Kind())
	}
	return interrupter.Interrupt(ctx, sessionID)
}

// ArtifactSource is implemented by adapters whose agent writes documents for
// the user apart from the conversation: Antigravity's implementation plan,
// task list and walkthrough, a screenshot it took, Kiro's specs.
//
// Names are the adapter's to mint and to confine. The daemon refuses a name
// from the phone that holds a separator or "..", but only the adapter knows
// where its artifacts live, so OpenArtifact must open nothing outside that
// place: no subdirectory, and no symlink (check with Lstat, not Stat).
type ArtifactSource interface {
	// Artifacts lists a session's artifacts, newest first.
	Artifacts(ctx context.Context, sessionID string) ([]protocol.Artifact, error)
	// OpenArtifact opens one for reading. The caller closes the file.
	OpenArtifact(ctx context.Context, sessionID, name string) (*os.File, os.FileInfo, error)
	// ReviewArtifact answers the agent's request to approve one, in whatever
	// form the CLI itself takes that answer — usually a message typed into
	// the session. comment is the user's request for changes, and is empty
	// when approving.
	ReviewArtifact(ctx context.Context, sessionID, name string, approve bool, comment string) error
}

// CommandSource is an adapter whose agent takes slash commands: it lists
// them, and runs the ones that answer in a panel of the terminal. The rest
// are sent like any message.
type CommandSource interface {
	Commands(ctx context.Context, sessionID string) ([]protocol.Command, error)
	CommandPanel(ctx context.Context, sessionID, command string) (protocol.CommandPanel, error)
}

// Commands lists a session's slash commands; an agent without them has none.
func (r *Registry) Commands(ctx context.Context, sessionID string) ([]protocol.Command, error) {
	s, err := r.forSession(sessionID)
	if err != nil {
		return nil, err
	}
	commands, ok := s.(CommandSource)
	if !ok {
		return []protocol.Command{}, nil
	}
	return commands.Commands(ctx, sessionID)
}

// CommandPanel routes a panel command to the adapter owning the session.
func (r *Registry) CommandPanel(ctx context.Context, sessionID, command string) (protocol.CommandPanel, error) {
	s, err := r.forSession(sessionID)
	if err != nil {
		return protocol.CommandPanel{}, err
	}
	commands, ok := s.(CommandSource)
	if !ok {
		return protocol.CommandPanel{}, fmt.Errorf("source: %s sessions have no commands", s.Kind())
	}
	return commands.CommandPanel(ctx, sessionID, command)
}

// Artifacts lists a session's artifacts. A session whose adapter keeps none
// has an empty list rather than an error, because that is the true answer.
func (r *Registry) Artifacts(ctx context.Context, sessionID string) ([]protocol.Artifact, error) {
	s, err := r.forSession(sessionID)
	if err != nil {
		return nil, err
	}
	artifacts, ok := s.(ArtifactSource)
	if !ok {
		return []protocol.Artifact{}, nil
	}
	return artifacts.Artifacts(ctx, sessionID)
}

// OpenArtifact routes an artifact read to the adapter owning the session.
func (r *Registry) OpenArtifact(ctx context.Context, sessionID, name string) (*os.File, os.FileInfo, error) {
	s, err := r.forSession(sessionID)
	if err != nil {
		return nil, nil, err
	}
	artifacts, ok := s.(ArtifactSource)
	if !ok {
		return nil, nil, fmt.Errorf("source: %s sessions have no artifacts", s.Kind())
	}
	return artifacts.OpenArtifact(ctx, sessionID, name)
}

// ReviewArtifact routes a review to the adapter owning the session.
func (r *Registry) ReviewArtifact(
	ctx context.Context, sessionID, name string, approve bool, comment string,
) error {
	s, err := r.forSession(sessionID)
	if err != nil {
		return err
	}
	artifacts, ok := s.(ArtifactSource)
	if !ok {
		return fmt.Errorf("source: %s sessions have no artifacts to review", s.Kind())
	}
	return artifacts.ReviewArtifact(ctx, sessionID, name, approve, comment)
}

// AttachmentPlacer is implemented by adapters whose agent reads a user's
// images from a place of its own rather than from wherever they were saved.
// Antigravity, for one, keeps them in its conversation's .user_uploaded
// directory.
type AttachmentPlacer interface {
	// PlaceAttachment returns the path to give the agent for an image saved
	// at path: usually a copy made where the agent looks. On an error the
	// daemon gives the agent the original path instead, so a failure here
	// costs the agent's preferred form and never the image.
	PlaceAttachment(ctx context.Context, sessionID, path string) (string, error)
}

// PlaceAttachment maps one saved image to the path the session's agent should
// be given. An adapter with no preference gets the path unchanged.
func (r *Registry) PlaceAttachment(ctx context.Context, sessionID, path string) (string, error) {
	s, err := r.forSession(sessionID)
	if err != nil {
		return path, err
	}
	placer, ok := s.(AttachmentPlacer)
	if !ok {
		return path, nil
	}
	return placer.PlaceAttachment(ctx, sessionID, path)
}

// AttachmentInjector is implemented by adapters that can hand images to the
// agent as attachments rather than as paths typed into a prompt: Cursor over
// ACP sends image blocks, and Codex is pasted each path, which its composer
// makes an attachment. The daemon prefers it to typing paths, and does not
// ask an adapter that delivers this way to place them.
type AttachmentInjector interface {
	// InjectWithAttachments delivers text and the images saved at paths
	// together. A session with no structured channel — a terminal chat of
	// the same agent — returns ErrAttachmentsAsPaths, and the daemon types
	// the paths into it instead.
	InjectWithAttachments(ctx context.Context, sessionID, text string, paths []string) (protocol.InjectMode, error)
}

// ErrAttachmentsAsPaths is what an AttachmentInjector returns for a session
// it cannot send structured images to, having delivered nothing.
var ErrAttachmentsAsPaths = errors.New("source: this session takes images as paths")

// SkillInjector is an agent that takes the skills a message names beside
// it, rather than read from its words: OpenCode's service.
type SkillInjector interface {
	InjectWithSkills(ctx context.Context, sessionID, text string, skills []string) (protocol.InjectMode, error)
}

// InjectWithSkills delivers a message with the ids of the skills it names
// through an adapter that takes them; handled is false for one that
// doesn't, and the caller sends the words alone.
func (r *Registry) InjectWithSkills(
	ctx context.Context, sessionID, text string, skills []string,
) (mode protocol.InjectMode, handled bool, err error) {
	s, err := r.forSession(sessionID)
	if err != nil {
		return protocol.InjectNone, false, err
	}
	injector, ok := s.(SkillInjector)
	if !ok {
		return protocol.InjectNone, false, nil
	}
	mode, err = injector.InjectWithSkills(ctx, sessionID, text, skills)
	return mode, true, err
}

// InjectWithAttachments delivers a message with images through the owning
// adapter's structured channel. handled is false when there is none — the
// adapter does not implement AttachmentInjector, or declined this session
// with ErrAttachmentsAsPaths — and the caller types the paths instead.
func (r *Registry) InjectWithAttachments(
	ctx context.Context, sessionID, text string, paths []string,
) (mode protocol.InjectMode, handled bool, err error) {
	s, err := r.forSession(sessionID)
	if err != nil {
		return protocol.InjectNone, false, err
	}
	injector, ok := s.(AttachmentInjector)
	if !ok {
		return protocol.InjectNone, false, nil
	}
	mode, err = injector.InjectWithAttachments(ctx, sessionID, text, paths)
	if errors.Is(err, ErrAttachmentsAsPaths) {
		return protocol.InjectNone, false, nil
	}
	return mode, true, err
}

// ResumeNamer is implemented by adapters that choose what a reopened session
// is called. Reopening starts the agent in a new tmux pane, and the phone is
// sent to the id discovery will publish for it; an adapter that keys a live
// session on its pane, or puts its own id in the pane's name, is the only
// place that knows what that id will be.
type ResumeNamer interface {
	// ResumedSession names the pane a resume of the native session opens,
	// and the session id discovery will give it. defaultPane is the name the
	// daemon would otherwise use; return it unchanged to keep it. An empty
	// sessionID keeps the daemon's own naming for both.
	//
	// A pane must start with tmux.Prefix and hold only letters, digits, "-"
	// and "_", or the daemon ignores the answer.
	ResumedSession(native, defaultPane string) (pane, sessionID string)
}

// ResumedSession asks the adapter owning sessionID how to name its resume. Both
// results are empty when the adapter leaves naming to the daemon.
func (r *Registry) ResumedSession(sessionID, native, defaultPane string) (pane, id string) {
	s, err := r.forSession(sessionID)
	if err != nil {
		return "", ""
	}
	namer, ok := s.(ResumeNamer)
	if !ok {
		return "", ""
	}
	return namer.ResumedSession(native, defaultPane)
}

// ModeSetter is implemented by adapters that can switch a live session's
// mode: Claude's and Antigravity's shift+tab cycle, Kiro's agent swap, an ACP
// session/set_mode.
//
// Advertise what can be switched to in Session.Modes, and switch only to the
// mode asked for: press the key, read the mode back from the pane, and
// repeat a bounded number of times until it matches. Return an error when it
// never does, or when a picker that is not the expected one is open; never
// type into one unverified. The daemon calls this only with a mode the
// session advertised, never while a question is pending, and under the
// session's action lock.
type ModeSetter interface {
	SetMode(ctx context.Context, sessionID, mode string) error
}

// ModelSetter is implemented by adapters that can switch a live session's
// model.
//
// Advertise the models in Session.Models and what a switch touches in
// Session.ModelScope: protocol.ModelScopeSession when it changes this
// session alone, protocol.ModelScopeDefault when the CLI also saves it as
// the default for new sessions, which the phone confirms with the user
// first. The daemon's guarantees are the same as for SetMode.
type ModelSetter interface {
	SetModel(ctx context.Context, sessionID, model string) error
}

// SetMode routes a mode switch to the adapter owning the session.
func (r *Registry) SetMode(ctx context.Context, sessionID, mode string) error {
	s, err := r.forSession(sessionID)
	if err != nil {
		return err
	}
	setter, ok := s.(ModeSetter)
	if !ok {
		return fmt.Errorf("source: %s sessions cannot switch modes from the phone", s.Kind())
	}
	return setter.SetMode(ctx, sessionID, mode)
}

// SetModel routes a model switch to the adapter owning the session.
func (r *Registry) SetModel(ctx context.Context, sessionID, model string) error {
	s, err := r.forSession(sessionID)
	if err != nil {
		return err
	}
	setter, ok := s.(ModelSetter)
	if !ok {
		return fmt.Errorf("source: %s sessions cannot switch models from the phone", s.Kind())
	}
	return setter.SetModel(ctx, sessionID, model)
}

func (r *Registry) forSession(sessionID string) (Source, error) {
	kind, _, ok := strings.Cut(sessionID, ":")
	if !ok {
		return nil, fmt.Errorf("source: malformed session id %q", sessionID)
	}
	r.mu.RLock()
	s, exists := r.sources[protocol.Kind(kind)]
	r.mu.RUnlock()
	if !exists {
		return nil, fmt.Errorf("source: no adapter for %q", kind)
	}
	return s, nil
}

// EachSource calls fn for every registered adapter.
//
// Used to hand shared state (such as the pending-message queue) to whichever
// adapters support it, without the registry needing to know which those are.
func (r *Registry) EachSource(fn func(Source)) {
	r.mu.RLock()
	sources := make([]Source, 0, len(r.sources))
	for _, s := range r.sources {
		sources = append(sources, s)
	}
	r.mu.RUnlock()
	for _, s := range sources {
		fn(s)
	}
}
