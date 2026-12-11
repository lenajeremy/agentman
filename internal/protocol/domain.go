// Package protocol defines the wire contract shared by the daemon, the relay,
// and the mobile app.
//
// The Go types here are the source of truth; the app consumes the same shapes
// as JSON. Everything an agent produces is normalized into Session and Message
// so the app never has to know which CLI it is looking at.
package protocol

import "slices"

// Kind identifies an agent CLI we know how to observe. Adding one means
// writing a source adapter — nothing outside the adapter should branch on this
// beyond presentation (glyph, colour).
type Kind string

const (
	KindClaude      Kind = "claude"
	KindCodex       Kind = "codex"
	KindOpenCode    Kind = "opencode"
	KindCursor      Kind = "cursor"
	KindCursorCLI   Kind = "cursor-cli"
	KindKiro        Kind = "kiro"
	KindAntigravity Kind = "antigravity"
	KindMuse        Kind = "muse"
)

// State is a session's current disposition.
//
// StateWaitingInput means the agent is blocked on a permission prompt and is
// going nowhere until a human answers. It is the most actionable state, so the
// app sorts it above everything else.
type State string

const (
	StateBusy         State = "busy"
	StateIdle         State = "idle"
	StateWaitingInput State = "waiting_input"
	StateEnded        State = "ended"
)

// InjectMode is how (and whether) we can deliver a message into a running
// session. It is surfaced in the UI as a badge so the user knows what to
// expect before hitting send.
//
//	InjectAPI  — a real API on the agent itself. Instant, works mid-turn.
//	InjectTmux — session runs under our tmux wrapper; we type into it. Mid-turn.
//	InjectHook — no live channel. Queued, delivered when the current turn ends.
//	             Best-effort: the CLI can discard the injection.
//	InjectNone — read-only. The composer is disabled.
type InjectMode string

const (
	InjectAPI  InjectMode = "api"
	InjectTmux InjectMode = "tmux"
	InjectHook InjectMode = "hook"
	InjectNone InjectMode = "none"
)

// Session is one running agent, as the app sees it.
type Session struct {
	// ID is a stable composite, "<kind>:<nativeID>", unique across kinds.
	ID   string `json:"id"`
	Kind Kind   `json:"kind"`
	// NativeID is the agent's own session identifier, as it appears on disk
	// or in its API.
	NativeID string `json:"nativeId"`
	// Name is a human label. Claude supplies one; otherwise we derive it from
	// the working directory.
	Name string `json:"name"`
	// OriginalName is the agent's own name for a session the user renamed;
	// Name is then the user's. Empty when it was never renamed. A display
	// name only: ID stays the agent's.
	OriginalName string `json:"originalName,omitempty"`
	// Alerts is set when the user asked to hear from this agent itself.
	// While Agentman is on it speaks for the agents, and their own alerts
	// reach only the devices that asked for every agent, or for this one.
	Alerts         bool       `json:"alerts,omitempty"`
	Cwd            string     `json:"cwd"`
	State          State      `json:"state"`
	Inject         InjectMode `json:"inject"`
	StartedAt      int64      `json:"startedAt"`
	LastActivityAt int64      `json:"lastActivityAt"`
	// Model is what the agent is actually running — "claude-opus-5",
	// "gpt-5.6-sol", "big-pickle". Empty until the agent has replied once,
	// because none of the three record it before then.
	//
	// Worth surfacing because Kind does not answer the question people ask.
	// "Codex" says which CLI is open, not which model is doing the work, and
	// those diverge constantly.
	Model string `json:"model,omitempty"`
	// Mode is the agent's own name for the mode it is in — "plan",
	// "accept-edits", "ask" — as its footer or transcript spells it. Empty
	// means the agent's default, or an adapter that cannot tell.
	//
	// The phone switches it only to one of Modes, below.
	Mode string `json:"mode,omitempty"`
	// ContextPercent is how full the model's context window is, in whole
	// percent from 0 to 100. Zero is also "unknown": no adapter can tell
	// before the first reply.
	//
	// Whole percent rather than a fraction, so a long reply does not produce
	// a session update for every few tokens the window gains.
	ContextPercent int `json:"contextPercent,omitempty"`
	// Artifacts counts the documents this session's agent has written for
	// the user apart from the conversation — a plan, a task list, a
	// screenshot — which list_artifacts returns. ArtifactsToReview is how
	// many of them the agent is waiting on the user to approve.
	Artifacts         int `json:"artifacts,omitempty"`
	ArtifactsToReview int `json:"artifactsToReview,omitempty"`
	// Modes are the modes the phone may switch this session to, in the CLI's
	// own names; set_mode takes one of them. Models are the model ids it may
	// switch to with set_model, and ModelScope says what that switch touches:
	// ModelScopeSession for this session alone, ModelScopeDefault when the
	// CLI also saves it as the default for new sessions, which the phone
	// confirms first. An empty ModelScope means models are not switched from
	// the phone at all.
	//
	// The daemon accepts a switch only to a value listed here, so an adapter
	// lists exactly what it can verify it switched to.
	Modes      []string `json:"modes,omitempty"`
	Models     []string `json:"models,omitempty"`
	ModelScope string   `json:"modelScope,omitempty"`
	// Question is set when the agent is blocked on a decision. Its presence
	// is what makes StateWaitingInput actionable rather than merely visible:
	// the app renders the choices and the user taps one.
	Question *Question `json:"question,omitempty"`
	// Servers are the local web servers this agent has started, found by
	// watching which listening ports belong to its processes. The phone lists
	// them so the user can open one without touching the laptop.
	Servers []Server `json:"servers,omitempty"`
	// Queued are messages the user sent while the agent was working that it
	// has not read yet, oldest first. The agent holds them until its current
	// step ends, so the phone shows them as waiting rather than as nothing at
	// all. Each one leaves this list when the agent takes it, and arrives in
	// the conversation as an ordinary user message.
	Queued []string `json:"queued,omitempty"`
	// QueuedMessageIDs are the feed rows of those messages, for an agent that
	// writes a message to its history the moment it is sent and reads it
	// later (OpenCode). The phone shows those rows as waiting rather than as
	// read. Empty where waiting messages are not in the feed yet.
	QueuedMessageIDs []string `json:"queuedMessageIds,omitempty"`
	// CanSendQueued says send_queued would work now: the agent offers a key
	// that sends what it is holding at once, and the Mac can press it.
	CanSendQueued bool `json:"canSendQueued,omitempty"`
	// Previous is the conversation this one took over in the same terminal:
	// Claude's /clear starts a new one there, and /resume switches to
	// another. The apps follow from the old conversation's thread to this.
	Previous string `json:"previous,omitempty"`
	// Handoff is where handoff_session would move this live session, when it
	// can be moved: HandoffTerminal for one Agentman runs itself (over Kiro's
	// ACP server) into a terminal pane ("Open in terminal"), HandoffAgentman
	// for one in a pane Agentman started back into Agentman ("Take over").
	// One process holds a conversation at a time, so a move closes this side
	// first, and is refused mid-turn.
	Handoff string `json:"handoff,omitempty"`
	// FolderIcon is the picture the agent's folder is known by — its
	// favicon, logo.png or icon.png — relative to Cwd, for the apps to show
	// in place of the folder's initials. Empty when the folder has none.
	FolderIcon string `json:"folderIcon,omitempty"`
	// Project is the repository the agent works in: the folder of its main
	// checkout, the same from any of its worktrees or subfolders, so the
	// apps group a project's agents together. Empty outside a repository.
	Project string `json:"project,omitempty"`
	// Limit is set while the agent is out of usage: its last turn ended at
	// its plan's limit, no turn has started since, and the time the plan
	// said it resets, when it said one, has not come. The apps mark the
	// agent so a quiet thread isn't taken for one still thinking.
	Limit *Limit `json:"limit,omitempty"`
	// ParentSessionID names the session this one branched from: a side chat
	// (/btw), a forked thread, or a cross-provider handoff.
	ParentSessionID string `json:"parentSessionId,omitempty"`
	// Relation describes how this session relates to ParentSessionID:
	// RelationSide, RelationFork, or RelationHandoff. Empty for normal threads.
	Relation string `json:"relation,omitempty"`
	// SupersededBy names the active session that took over this conversation
	// via an in-place cross-provider handoff. Apps hide superseded sessions
	// from top-level lists so the thread stays one row in the sidebar.
	SupersededBy string `json:"supersededBy,omitempty"`

	// AgentPID is the agent's own process, when the adapter knows it. It
	// never leaves the machine: it is only how the daemon tells which
	// listening ports that agent's commands opened.
	AgentPID int `json:"-"`
}

// How a session relates to Session.ParentSessionID.
const (
	RelationSide    = "side"
	RelationFork    = "fork"
	RelationHandoff = "handoff"
)

// Where a session can be handed off to; see Session.Handoff.
const (
	HandoffTerminal = "terminal"
	HandoffAgentman = "agentman"
)

// Model scopes: what switching a session's model touches.
const (
	// ModelScopeSession changes this session's model and nothing else.
	ModelScopeSession = "session"
	// ModelScopeDefault also makes it the CLI's default for new sessions,
	// because the CLI saves the choice globally.
	ModelScopeDefault = "default"
)

// Server is a local web server an agent started.
type Server struct {
	Port int `json:"port"`
	// Command is the listening program ("node", "python3").
	Command string `json:"command,omitempty"`
	// Title is the page's <title>, when it serves HTML, so the list can say
	// "Vite + React" rather than only a number.
	Title string `json:"title,omitempty"`
	// Link is the public preview link while the server is being shared.
	Link string `json:"link,omitempty"`
}

// Artifact is a document an agent wrote for the user to read apart from the
// conversation: Antigravity's implementation plan, task list and walkthrough,
// a screenshot it took, a spec. Plans in particular are what people approve
// away from the desk, so the phone lists them, opens them, and answers a
// request for review.
type Artifact struct {
	// Name identifies the artifact within its session and is what
	// read_artifact and review_artifact take as Path. A plain file name,
	// never a path: no "/" and no "..".
	Name string `json:"name"`
	// Kind is what the artifact is for: "plan", "task", "walkthrough",
	// "spec", "image", "video" or "file". Open-ended, so the app shows a
	// kind it does not know with a generic icon rather than refusing the list.
	Kind string `json:"kind"`
	// Title is the agent's own heading for it, when it gave one.
	Title string `json:"title,omitempty"`
	// Summary is the agent's short description of what it holds.
	Summary   string `json:"summary,omitempty"`
	UpdatedAt int64  `json:"updatedAt"`
	Size      int64  `json:"size"`
	MIME      string `json:"mime,omitempty"`
	// Review means the agent asked the user to approve this artifact and has
	// had no answer since it last changed.
	Review bool `json:"review,omitempty"`
}

// Folder is one directory agents have run in.
//
// Counts are for the whole subtree, because that is what selecting a folder
// gives you: a repository's bin/ or mobile/ is the same project as its root,
// and a count that excluded them would not match the list it leads to.
type Folder struct {
	// Path is absolute. The phone only ever displays it, and hands it back as
	// an opaque token, so a folder outside the Mac user's home — a dot
	// directory, a temp checkout — stays reachable.
	Path string `json:"path"`
	// Agents is every session ever recorded under Path, running or long gone.
	Agents int `json:"agents"`
	// Running is how many of them are alive now, so the list can say which
	// folder is worth opening first.
	Running int `json:"running,omitempty"`
	// LastActivityAt orders the list: the folder you touched last is the one
	// you most likely want.
	LastActivityAt int64 `json:"lastActivityAt,omitempty"`
}

// SameAs reports whether two snapshots of a session are equivalent.
//
// Deliberately not ==. Session holds a *Question, so the compiler compares
// pointer identity, and discovery builds a fresh Question from the pane on
// every sweep — two readings of one unchanged prompt therefore compare unequal
// forever. That made a session blocked on a permission prompt emit an update
// every second, which is the exact state where the user is most likely to be
// watching their phone on cell data.
func (s Session) SameAs(other Session) bool {
	// Field by field, because Servers makes the struct incomparable with !=.
	// TestSameAsCoversEveryField fails if a new field is left out here.
	return s.ID == other.ID && s.Kind == other.Kind && s.NativeID == other.NativeID &&
		s.Name == other.Name && s.OriginalName == other.OriginalName && s.Alerts == other.Alerts &&
		s.Cwd == other.Cwd && s.State == other.State &&
		s.Inject == other.Inject && s.StartedAt == other.StartedAt &&
		s.LastActivityAt == other.LastActivityAt && s.Model == other.Model &&
		s.Mode == other.Mode && s.ContextPercent == other.ContextPercent &&
		s.Artifacts == other.Artifacts && s.ArtifactsToReview == other.ArtifactsToReview &&
		slices.Equal(s.Modes, other.Modes) && slices.Equal(s.Models, other.Models) &&
		s.ModelScope == other.ModelScope &&
		s.AgentPID == other.AgentPID &&
		s.Question.sameAs(other.Question) && SameServers(s.Servers, other.Servers) &&
		slices.Equal(s.Queued, other.Queued) && slices.Equal(s.QueuedMessageIDs, other.QueuedMessageIDs) &&
		s.CanSendQueued == other.CanSendQueued && s.Previous == other.Previous &&
		s.Handoff == other.Handoff && s.FolderIcon == other.FolderIcon &&
		s.Project == other.Project && s.Limit.sameAs(other.Limit) &&
		s.ParentSessionID == other.ParentSessionID && s.Relation == other.Relation &&
		s.SupersededBy == other.SupersededBy
}

// Limit is an agent's plan running out: what the agent said, and when it
// said its usage comes back.
type Limit struct {
	// Text is the agent's own line for it, tidied to one sentence:
	// "You've hit your session limit · resets 5:20pm (Europe/Dublin)".
	Text string `json:"text"`
	// ResetsAt is when the agent said the limit resets, in Unix
	// milliseconds; 0 when it didn't say or the time couldn't be read.
	ResetsAt int64 `json:"resetsAt,omitempty"`
	// At is when the agent hit it, in Unix milliseconds.
	At int64 `json:"at"`
}

func (l *Limit) sameAs(other *Limit) bool {
	if l == nil || other == nil {
		return l == other
	}
	return *l == *other
}

// SameServers reports whether two server lists are identical, in order.
func SameServers(a, b []Server) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func (q *Question) sameAs(other *Question) bool {
	if q == nil || other == nil {
		return q == other
	}
	if q.Prompt != other.Prompt || q.Title != other.Title || q.Detail != other.Detail ||
		q.ID != other.ID || q.Multiple != other.Multiple || q.Custom != other.Custom {
		return false
	}
	if len(q.Options) != len(other.Options) {
		return false
	}
	for i := range q.Options {
		if q.Options[i] != other.Options[i] {
			return false
		}
	}
	return true
}

// Question is a pending decision an agent is waiting on.
type Question struct {
	// ID is an opaque revision for the exact pending decision. Returning it with
	// an answer lets the daemon reject a stale tap after another device has
	// already advanced the agent to a different question.
	ID      string           `json:"id,omitempty"`
	Prompt  string           `json:"prompt"`
	Title   string           `json:"title,omitempty"`
	Detail  string           `json:"detail,omitempty"`
	Options []QuestionOption `json:"options"`
	// Multiple means the agent accepts more than one listed choice. Custom
	// means the user may supply their own text instead of a listed choice.
	Multiple bool `json:"multiple,omitempty"`
	Custom   bool `json:"custom,omitempty"`
	// Notice says what macOS itself will ask the user if this is agreed to.
	Notice string `json:"notice,omitempty"`
	// Steps are the questions of a multi-question form, in order, and Step
	// the one on screen, from 1; one past the last is the form's review, and
	// zero means it is not known. ReqMoveQuestion moves to another.
	Steps []QuestionStep `json:"steps,omitempty"`
	Step  int            `json:"step,omitempty"`
	// ReviewStep means the form has a review after its last question, step
	// len(Steps)+1, as Claude's does; Antigravity's submits from its last.
	ReviewStep bool `json:"reviewStep,omitempty"`
	// Closable means ReqCloseQuestion can close it unanswered: a question
	// the agent asked, which then waits for a message.
	Closable bool `json:"closable,omitempty"`
}

// QuestionStep is one question of a multi-question form.
type QuestionStep struct {
	Title    string `json:"title"`
	Answered bool   `json:"answered,omitempty"`
}

// QuestionOption is one choice. Key is what gets sent to select it.
type QuestionOption struct {
	Key         string `json:"key"`
	Label       string `json:"label"`
	Description string `json:"description,omitempty"`
	Preview     string `json:"preview,omitempty"`
	Selected    bool   `json:"selected,omitempty"`
	Checked     bool   `json:"checked,omitempty"`
	// WithText means choosing this option may carry a short note, which the
	// adapter delivers with it the way the CLI takes one: Claude's "No, and
	// tell Claude what to do differently", Kiro's reason editor behind Tab on
	// "No", Cursor's free-text box after "n". The answer is OptionKey plus
	// Text; an empty Text is the plain choice. Every other option stays one
	// tap, which marking the whole question Custom would lose.
	WithText bool `json:"withText,omitempty"`
}

// QuestionAnswer is the complete user response to one displayed question.
// Terminal menus use OptionKey; API-backed agents may accept several choices
// and/or custom text.
type QuestionAnswer struct {
	QuestionID string
	OptionKey  string
	Options    []string
	Text       string
}

// Role is who produced a message.
type Role string

const (
	RoleUser      Role = "user"
	RoleAssistant Role = "assistant"
	RoleTool      Role = "tool"
	RoleSystem    Role = "system"
)

// ToolStatus is the outcome of a tool invocation.
type ToolStatus string

const (
	ToolRunning ToolStatus = "running"
	ToolOK      ToolStatus = "ok"
	ToolError   ToolStatus = "error"
)

// Tool describes a tool call, reduced to what is readable at a glance.
type Tool struct {
	Name    string     `json:"name"`
	Summary string     `json:"summary,omitempty"`
	Status  ToolStatus `json:"status,omitempty"`
	// Title says in plain words what the step did ("Ran the Go tests",
	// "Edited tools.go"), for the apps to show first; Summary is the raw
	// command or path behind it.
	Title string `json:"title,omitempty"`
}

// Message is one normalized entry in a session's feed.
type Message struct {
	// ID is stable and idempotent across re-reads, which is what lets the app
	// dedupe when a live-tailed message also arrives inside a history page.
	// Derived from the transcript's own identifier where one exists, otherwise
	// from the record's byte offset.
	ID        string `json:"id"`
	SessionID string `json:"sessionId"`
	Role      Role   `json:"role"`
	Ts        int64  `json:"ts"`
	Text      string `json:"text,omitempty"`
	Tool      *Tool  `json:"tool,omitempty"`
	// Images are the pictures attached to a user's message, as paths on the
	// Mac, in order. They come from how the agent recorded the message, never
	// from its words, so a path someone only typed is not among them. The
	// apps show them over the words.
	Images []string `json:"images,omitempty"`
	// IsSidechain marks subagent output, collapsed behind a chip in the UI
	// rather than inlined with the main conversation.
	IsSidechain bool `json:"isSidechain,omitempty"`
	// Notice says what a system row is about, for the apps to style it:
	// NoticeLimit for a turn that ended at the plan's usage limit,
	// NoticeError for one that ended with any other error,
	// NoticeHandoff for an inline mid-thread provider switch divider. Empty
	// for every other row; an app that doesn't know a notice shows its Text as
	// a plain system row.
	Notice string `json:"notice,omitempty"`
	// Handoff carries provider metadata for NoticeHandoff timeline dividers.
	Handoff *HandoffNotice `json:"handoff,omitempty"`
}

// HandoffNotice describes a mid-thread provider switch rendered as an inline
// divider inside a unified conversation timeline.
type HandoffNotice struct {
	FromKind Kind   `json:"fromKind"`
	ToKind   Kind   `json:"toKind"`
	ToModel  string `json:"toModel,omitempty"`
	// Mode is "full" for a fresh provider handoff or "delta" when resuming an
	// earlier provider session in the same thread with intervening turns only.
	Mode string `json:"mode,omitempty"`
}

// Notices; see Message.Notice.
const (
	NoticeLimit   = "limit"
	NoticeError   = "error"
	NoticeHandoff = "handoff"
)

// Page is one screenful of scrollback.
//
// Cursors are opaque to the app, which only echoes them back. For file-backed
// agents a cursor encodes a byte offset; for OpenCode it wraps that API's own
// pagination. That indirection is what lets three very different agents page
// through a single call.
type Page struct {
	SessionID string `json:"sessionId"`
	// Messages are chronological (oldest first) regardless of read direction.
	Messages []Message `json:"messages"`
	// NextCursor is passed back as "before" to fetch further into the past.
	NextCursor string `json:"nextCursor,omitempty"`
	HasMore    bool   `json:"hasMore"`
}

// NewPage builds a page with a guaranteed non-nil message slice.
func NewPage(sessionID string, messages []Message, nextCursor string, hasMore bool) Page {
	if messages == nil {
		messages = []Message{}
	}
	return Page{
		SessionID:  sessionID,
		Messages:   messages,
		NextCursor: nextCursor,
		HasMore:    hasMore,
	}
}
