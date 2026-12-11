package protocol

// Agentman, the manager: one conversation that reads every agent for the
// user. It lives in the daemon, and any connected app can talk to it with
// these requests and hears it through these events. All of it is additive:
// an older daemon rejects the request types, and an older app ignores the
// events.

const (
	// ReqManagerSend is the user saying something to Agentman, in Text,
	// with any images in Images.
	ReqManagerSend RequestType = "manager_send"
	// ReqManagerImage reads an image kept with the conversation, named by
	// Path as an entry's Images name it, into Workspace.
	ReqManagerImage RequestType = "manager_image"
	// ReqManagerHistory pages back through the conversation: Limit entries
	// before the one named by Before, newest last. Empty Before is the end.
	ReqManagerHistory RequestType = "manager_history"
	// ReqManagerOpenCards lists the cards still waiting on the user, as a
	// manager_history event, for an app that does not show the whole
	// conversation: the phone, for the notes Agentman suggests.
	ReqManagerOpenCards RequestType = "manager_open_cards"
	// ReqManagerStop cuts short the reply Agentman is writing.
	ReqManagerStop RequestType = "manager_stop"
	// ReqManagerReset starts a new conversation with Agentman. The one before
	// is archived, the cards still waiting carry over, and Agentman keeps
	// what lasts of it in its private notes. Answered with EvtManagerReset.
	ReqManagerReset RequestType = "manager_reset"
	// ReqManagerSettings reads the settings; ReqManagerSetSettings replaces
	// them with Request.Manager.
	ReqManagerSettings    RequestType = "manager_settings"
	ReqManagerSetSettings RequestType = "manager_set_settings"
	// ReqManagerSetKey stores an API key in Text, in the Keychain: the
	// Anthropic key, or the Gemini key when Kind is "gemini". Empty Text
	// removes it. A key is never sent back to any app.
	ReqManagerSetKey RequestType = "manager_set_key"
	// ReqManagerBriefs lists the latest brief for every agent.
	ReqManagerBriefs RequestType = "manager_briefs"
	// ReqManagerCardReply answers the card named by CardID: OptionKey (or
	// OptionKeys, with AnswerText) for a question, Text for a reply to an
	// agent. ReqManagerCardDismiss puts a card away unanswered.
	ReqManagerCardReply   RequestType = "manager_card_reply"
	ReqManagerCardDismiss RequestType = "manager_card_dismiss"
	// ReqManagerEntryClose takes the entry named by EntryID out of the
	// conversation, in every app: a brief, word from an agent, or a card,
	// which is put away unanswered first if it is still open. Answered with
	// the entry, closed.
	ReqManagerEntryClose RequestType = "manager_entry_close"
	// ReqManagerSchedules lists what Agentman has scheduled for itself;
	// ReqManagerScheduleCancel cancels the one named by ScheduleID.
	ReqManagerSchedules      RequestType = "manager_schedules"
	ReqManagerScheduleCancel RequestType = "manager_schedule_cancel"
	// ReqManagerCheckPermission asks what Agentman would do with a request,
	// as the Settings' "Try it" does: Kind ("command", "edit", "read" or
	// "network"), Text (the command, path or URL) and Path (the agent's
	// folder). It is answered with EvtManagerPermission.
	ReqManagerCheckPermission RequestType = "manager_check_permission"
	// ReqManagerViewing says which agents' threads are in front of the user
	// in one app (Viewing, empty for none; ClientID names the app). It lasts
	// two minutes unless said again, so an app keeps saying it while it
	// holds. Agentman puts up no card and pushes nothing for an agent the
	// user is looking at. Answered with EvtManagerViewing.
	ReqManagerViewing RequestType = "manager_viewing"

	// ReqManagerMissions asks for the teams Agentman has planned or is running.
	ReqManagerMissions RequestType = "manager_missions"

	// ReqManagerQueue lists the work queued for tonight; ReqManagerQueueAdd
	// adds Queue to it; ReqManagerQueueRemove takes out QueueID.
	ReqManagerQueue       RequestType = "manager_queue"
	ReqManagerQueueAdd    RequestType = "manager_queue_add"
	ReqManagerQueueRemove RequestType = "manager_queue_remove"

	// ReqManagerShip commits, pushes and opens pull requests for the agents
	// named in SessionIDs, one after another.
	ReqManagerShip RequestType = "manager_ship"

	// ReqManagerVerifications asks for what Agentman found checking each
	// agent's finished work.
	ReqManagerVerifications RequestType = "manager_verifications"
)

const (
	// EvtManagerEntry is a new or finished entry in the conversation.
	EvtManagerEntry EventType = "manager_entry"
	// EvtManagerDelta is more text for the entry named by EntryID while
	// Agentman is still writing it.
	EvtManagerDelta EventType = "manager_delta"
	// EvtManagerHistory answers ReqManagerHistory, in Entries.
	EvtManagerHistory EventType = "manager_history"
	// EvtManagerStatus says what Agentman is doing, and whether it can.
	// EvtManagerViewing acknowledges ReqManagerViewing.
	EvtManagerViewing EventType = "manager_viewing"
	EvtManagerStatus  EventType = "manager_status"
	// EvtManagerSettings answers the settings requests.
	EvtManagerSettings EventType = "manager_settings"
	// EvtManagerBrief is an agent's brief, new or updated; on
	// ReqManagerBriefs, Briefs holds them all.
	EvtManagerBrief EventType = "manager_brief"
	// EvtManagerMissions is every team, sent whenever one changes.
	EvtManagerMissions EventType = "manager_missions"
	// EvtManagerQueue is the work queued for tonight.
	EvtManagerQueue EventType = "manager_queue"
	// EvtManagerShip says how shipping is going.
	EvtManagerShip EventType = "manager_ship"
	// EvtManagerVerification says how a check of an agent's work went.
	EvtManagerVerification EventType = "manager_verification"
	// EvtManagerSchedules is everything Agentman has scheduled, in
	// Schedules, whenever that changes.
	EvtManagerSchedules EventType = "manager_schedules"
	// EvtManagerPermission answers ReqManagerCheckPermission, in Permission.
	EvtManagerPermission EventType = "manager_permission"
	// EvtManagerReset says a new conversation started: apps read the
	// conversation again.
	EvtManagerReset EventType = "manager_reset"
)

// Schedule kinds.
const (
	// ScheduleReminder wakes Agentman at a time, once or on a repeat, with
	// a message it left itself.
	ScheduleReminder = "reminder"
	// ScheduleWatch wakes Agentman when an agent reaches a state, with
	// what happened, or when it gives up waiting.
	ScheduleWatch = "watch"
)

// What a watch waits for.
const (
	WatchTurnEnd   = "turn_end"
	WatchNeedsUser = "needs_user"
	WatchIdle      = "idle"
	WatchEnded     = "ended"
)

// ManagerSchedule is something Agentman scheduled for itself: a reminder,
// or a watch on an agent whose result comes back to it.
type ManagerSchedule struct {
	ID   string `json:"id"`
	Kind string `json:"kind"`
	// Text is what Agentman will be told: the reminder it left itself, or
	// why it is watching.
	Text string `json:"text"`
	// Due is when a reminder next fires, or when a watch gives up, in
	// milliseconds.
	Due int64 `json:"due"`
	// Every is a repeating reminder's interval, in seconds.
	Every int `json:"every,omitempty"`
	// Times is how many times a repeat fires in all; Until is when it stops,
	// in milliseconds. Fired is how many times it has.
	Times int   `json:"times,omitempty"`
	Until int64 `json:"until,omitempty"`
	Fired int   `json:"fired,omitempty"`
	// SessionID, AgentName and Until are a watch's agent and what it waits
	// for.
	SessionID string `json:"sessionId,omitempty"`
	AgentName string `json:"agentName,omitempty"`
	Condition string `json:"condition,omitempty"`
	CreatedAt int64  `json:"createdAt"`
}

// ManagerEntry is one entry in the conversation with Agentman.
type ManagerEntry struct {
	ID string `json:"id"`
	// Role is who it is from: "user", "assistant", "activity" (something
	// Agentman did, such as reading an agent), "brief" (news from an agent),
	// "agent" (an agent telling Agentman something, through am mcp), "card",
	// "scheduled" (one of Agentman's own reminders or watches waking it),
	// "compacted" (the conversation before it was summarised, for the model;
	// apps show a divider) or "error".
	Role string `json:"role"`
	Text string `json:"text"`
	Ts   int64  `json:"ts"`
	// SessionID is the agent an activity or brief is about.
	SessionID string `json:"sessionId,omitempty"`
	// Tool names what an activity did, such as "read_messages".
	Tool string `json:"tool,omitempty"`
	// Streaming is set on an assistant entry Agentman is still writing; its
	// text arrives in deltas, and a final entry without it carries it all.
	Streaming bool `json:"streaming,omitempty"`
	// Path is an image an activity looked at, which the app shows too.
	Path string `json:"path,omitempty"`
	// Images names the images a user's message came with, kept beside the
	// conversation; ReqManagerImage reads one.
	Images []string `json:"images,omitempty"`
	// Card is set on a "card" entry: something only the user can decide,
	// put in front of them to answer on the spot. When it is settled, the
	// entry comes again with the card's new state.
	Card *ManagerCard `json:"card,omitempty"`
	// Approved says what Agentman approved, on an "approve" activity.
	Approved *ApprovedRequest `json:"approved,omitempty"`
	// Closed is set when the user closed the entry: apps leave it out of
	// the conversation they show.
	Closed bool `json:"closed,omitempty"`
}

// InlineImage is an image sent with a message: its type and its bytes, in
// base64.
type InlineImage struct {
	MIME string `json:"mime"`
	Data string `json:"data"`
}

// Card kinds.
const (
	// CardQuestion is an agent's question or permission request that
	// Agentman may not answer itself.
	CardQuestion = "question"
	// CardNeedsYou is an agent waiting on the user for something that is not
	// a question on screen: a decision, an approval, an answer in words.
	CardNeedsYou = "needs_you"
	// CardKey is a key an agent asked for, which its rule says to ask the
	// user about, or which needs .env added to .gitignore first.
	CardKey = "key"
	// CardNote is a note Agentman suggests keeping. Nothing is saved until
	// the user approves it, as it is or as they edited it.
	CardNote = "note"
	// CardOffer is something Agentman offers to do, with the options to take
	// it up or leave it. Offer says what, for the daemon to carry out.
	CardOffer = "offer"
)

// Card states.
const (
	CardOpen = "open"
	// CardAnswered: the user answered it here, on the card.
	CardAnswered = "answered"
	// CardSettled: it no longer needs the user. They answered the agent
	// directly, the agent moved on or ended, or Agentman put it away. Apps
	// take it out of the conversation.
	CardSettled = "settled"
	// CardDismissed: the user put it away unanswered.
	CardDismissed = "dismissed"
)

// ManagerCard is a decision put in front of the user: an agent's question,
// with its options, or its need in words, with a box to reply.
type ManagerCard struct {
	ID        string `json:"id"`
	Kind      string `json:"kind"`
	State     string `json:"state"`
	SessionID string `json:"sessionId"`
	AgentName string `json:"agentName"`
	// Title says what is asked, in a line: "wants to run `git push`".
	Title string `json:"title"`
	// Detail is the command, the file, or what the agent needs, in full.
	Detail string `json:"detail,omitempty"`
	// Reason is why Agentman did not answer it itself: "it pushes to a
	// remote".
	Reason string `json:"reason,omitempty"`
	// Context is Agentman's latest brief on the agent, for what it is
	// working on when it asks.
	Context string `json:"context,omitempty"`
	// QuestionID and Options are the agent's question, on a question card:
	// an answer is checked against QuestionID, so a card for a question
	// already answered cannot answer the next one.
	QuestionID string           `json:"questionId,omitempty"`
	Options    []QuestionOption `json:"options,omitempty"`
	Multiple   bool             `json:"multiple,omitempty"`
	Custom     bool             `json:"custom,omitempty"`
	// KeyName is the key a key card is about.
	KeyName string `json:"keyName,omitempty"`
	// Offer is what an offer card proposes, read back when it is answered.
	Offer map[string]string `json:"offer,omitempty"`
	// Suggested is the option Agentman would pick, when the user asked it to
	// answer and the answer needs their OK.
	Suggested string `json:"suggested,omitempty"`
	// Outcome says how it was settled: "You chose Yes", "Answered in the
	// agent".
	Outcome string `json:"outcome,omitempty"`
	// Note is the note a note card suggests.
	Note *Note `json:"note,omitempty"`
}

// ManagerSettings is how Agentman works, as the user set it.
type ManagerSettings struct {
	// ChatModel answers the user; BriefModel writes the per-agent briefs.
	ChatModel  string `json:"chatModel"`
	BriefModel string `json:"briefModel"`
	// Effort is how hard the chat model thinks: low, medium, high, xhigh or max.
	Effort string `json:"effort"`
	// Briefs turns the per-agent briefs on or off.
	Briefs bool `json:"briefs"`
	// AutoApprove lets Agentman answer low-risk requests itself: reading,
	// searching, tests and builds, "continue?", and changes to files in the
	// agent's own folder. Everything else becomes a card.
	AutoApprove bool `json:"autoApprove"`
	// Approve narrows which low-risk kinds AutoApprove covers; nil means
	// all of them. On a set, nil keeps what is stored.
	Approve *ApproveKinds `json:"approve,omitempty"`
	// Rules are the user's own, checked before the built-in ones: allow a
	// command or path, or always ask about it, everywhere or in one folder.
	// An "ask" rule wins over everything. On a set, nil keeps what is
	// stored and an empty list clears them.
	Rules []PermissionRule `json:"rules,omitempty"`
	// Trust sets how much Agentman does by itself in a folder, with the
	// folders inside it. The closest entry wins; where none applies,
	// AutoApprove decides. On a set, nil keeps what is stored and an empty
	// list clears them.
	Trust []FolderTrust `json:"trust,omitempty"`
	// Autopilot is what Agentman does by itself beyond approving requests.
	// All of it is off until the user turns it on. On a set, nil keeps what
	// is stored.
	Autopilot *Autopilot `json:"autopilot,omitempty"`
	// Style is how Agentman talks; Instructions is anything else it should
	// know or do. Both go into its prompt.
	Style        string `json:"style"`
	Instructions string `json:"instructions"`
	// KeySet reports whether Agentman has a working subscription or API key so
	// it can run. Read only.
	KeySet bool `json:"keySet"`
	// Provider is the chat model's engine, "anthropic" or "gemini"; the two
	// below report each engine's key. Read only.
	Provider        string `json:"provider,omitempty"`
	AnthropicKeySet bool   `json:"anthropicKeySet"`
	GeminiKeySet    bool   `json:"geminiKeySet"`
	// Subscription selects which local CLI subscription powers Agentman:
	// "" (auto — uses an available subscription if present, else API key),
	// "claude", "codex", "agy", "gemini", or "api_key".
	Subscription string `json:"subscription,omitempty"`
	// ActiveSubscription is the subscription currently powering Agentman
	// ("claude", "codex", "agy", "gemini"), or "" when running on an API key.
	// Read only.
	ActiveSubscription string `json:"activeSubscription,omitempty"`
	// Subscriptions lists the supported local agent subscriptions and whether
	// each CLI is installed on this Mac. Read only.
	Subscriptions []SubscriptionOption `json:"subscriptions,omitempty"`
}

// SubscriptionOption is one user CLI subscription that can run Agentman
// without requiring a separate API key.
type SubscriptionOption struct {
	ID        string `json:"id"`
	Name      string `json:"name"`
	Available bool   `json:"available"`
}

// How much Agentman does by itself in a folder.
const (
	// TrustWatch: it reports and asks, and acts on nothing.
	TrustWatch = "watch"
	// TrustSuggest: it marks the answer it would give and waits.
	TrustSuggest = "suggest"
	// TrustHandle: it answers what the policy allows.
	TrustHandle = "handle"
)

// FolderTrust is the user's trust level for a folder.
type FolderTrust struct {
	Folder string `json:"folder"`
	Level  string `json:"level"`
}

// ApprovedRequest is what Agentman approved by itself, so the user can look
// it over and have it ask next time.
type ApprovedRequest struct {
	Kind   string `json:"kind"`
	Target string `json:"target"`
	Folder string `json:"folder,omitempty"`
}

// Autopilot switches what Agentman does on its own. Each spends the user's
// API key or changes what agents do, so each is the user's to turn on.
type Autopilot struct {
	// Verify checks an agent's work when it finishes a turn that changed
	// something: runs the folder's tests and compares the changes with what
	// was asked.
	Verify bool `json:"verify"`
	// SendBack gives an agent the output of tests that failed, so it can fix
	// them, a limited number of times for one request.
	SendBack bool `json:"sendBack"`
	// LearnRules offers to make a rule of what the user keeps approving.
	LearnRules bool `json:"learnRules"`
	// Unstick notices agents that have stopped getting anywhere.
	Unstick bool `json:"unstick"`
	// Overlap notices agents working on the same files.
	Overlap bool `json:"overlap"`
	// LearnNotes suggests a note for what the user keeps telling agents.
	LearnNotes bool `json:"learnNotes"`
	// Overnight starts queued work between NightStart and NightEnd, "HH:MM"
	// on the 24-hour clock, NightAgents at a time; NightEnd is also when the
	// morning's report is written. Empty or zero take the defaults.
	Overnight   bool   `json:"overnight"`
	NightStart  string `json:"nightStart,omitempty"`
	NightEnd    string `json:"nightEnd,omitempty"`
	NightAgents int    `json:"nightAgents,omitempty"`
	// VerifyDaily is how many reviews by the model a day may cost; zero is
	// the default. Running the tests costs none.
	VerifyDaily int `json:"verifyDaily,omitempty"`
	// ReplyCommit and ReplyInstall answer yes, in folders on Handle, to an
	// agent asking only whether to commit finished work, or to install a
	// finished build on the user's own phone or Mac.
	ReplyCommit  bool `json:"replyCommit"`
	ReplyInstall bool `json:"replyInstall"`
}

// Where a team stands.
const (
	MissionProposed  = "proposed"
	MissionRunning   = "running"
	MissionDone      = "done"
	MissionDismissed = "dismissed"
)

// Where one member's part stands.
const (
	TaskPlanned = "planned"
	TaskRunning = "running"
	TaskDone    = "done"
	TaskFailed  = "failed"
)

// Mission is a goal the user gave Agentman, as a team of agents.
type Mission struct {
	ID        string        `json:"id"`
	Goal      string        `json:"goal"`
	State     string        `json:"state"`
	Tasks     []MissionTask `json:"tasks"`
	CreatedAt int64         `json:"createdAt"`
}

// MissionTask is one agent's part in a team.
type MissionTask struct {
	ID string `json:"id"`
	// Title is the part in a few words; Task is what the agent is told.
	Title string `json:"title"`
	Task  string `json:"task"`
	// Agent is which agent does it, by start_agent's name for it.
	Agent  string `json:"agent"`
	Folder string `json:"folder"`
	// Worktree, when set, gives it a worktree of its own by that name.
	Worktree  string   `json:"worktree,omitempty"`
	DependsOn []string `json:"dependsOn,omitempty"`
	State     string   `json:"state"`
	// SessionID is its agent, once started.
	SessionID   string `json:"sessionId,omitempty"`
	StartedAt   int64  `json:"startedAt,omitempty"`
	TurnEndedAt int64  `json:"turnEndedAt,omitempty"`
	Problem     string `json:"problem,omitempty"`
}

// Where a queued piece of work stands.
const (
	QueueWaiting = "waiting"
	QueueRunning = "running"
	QueueDone    = "done"
	QueueFailed  = "failed"
)

// QueueItem is work lined up for tonight.
type QueueItem struct {
	ID          string `json:"id"`
	Agent       string `json:"agent"`
	Folder      string `json:"folder"`
	Task        string `json:"task"`
	State       string `json:"state"`
	SessionID   string `json:"sessionId,omitempty"`
	Problem     string `json:"problem,omitempty"`
	CreatedAt   int64  `json:"createdAt"`
	StartedAt   int64  `json:"startedAt,omitempty"`
	TurnEndedAt int64  `json:"turnEndedAt,omitempty"`
	Reported    bool   `json:"reported,omitempty"`
}

// How shipping is going, for a run and for one agent in it.
const (
	ShipRunning = "running"
	ShipDone    = "done"

	ShipWaiting = "waiting"
	ShipWorking = "working"
	ShipShipped = "shipped"
	ShipSkipped = "skipped"
	ShipFailed  = "failed"
)

// ShipRun is several finished agents being shipped together.
type ShipRun struct {
	ID        string     `json:"id"`
	State     string     `json:"state"`
	Items     []ShipItem `json:"items"`
	StartedAt int64      `json:"startedAt"`
}

// ShipItem is one agent in a ShipRun.
type ShipItem struct {
	SessionID string `json:"sessionId"`
	Name      string `json:"name"`
	State     string `json:"state"`
	Note      string `json:"note,omitempty"`
	URL       string `json:"url,omitempty"`
}

// How a check of an agent's work came out.
const (
	VerifyChecking = "checking"
	// VerifyVerified: the change does what was asked, and tests pass if the
	// folder has any.
	VerifyVerified = "verified"
	// VerifyPassed: the tests pass, and the change wasn't reviewed.
	VerifyPassed = "passed"
	// VerifyConcerns: the review found something missing or wrong.
	VerifyConcerns = "concerns"
	// VerifyFailed: the tests fail.
	VerifyFailed = "failed"
	// VerifyNone: nothing to report; a card drops what it showed.
	VerifyNone = "none"
)

// Verification is what Agentman found checking one agent's latest work.
type Verification struct {
	SessionID string `json:"sessionId"`
	State     string `json:"state"`
	// Summary is the finding in a line.
	Summary string   `json:"summary,omitempty"`
	Issues  []string `json:"issues,omitempty"`
	// Command is the test command run, when the folder has one.
	Command string `json:"command,omitempty"`
	// Output is the end of what the tests printed, when they failed.
	Output string `json:"output,omitempty"`
	// MessageID is the last message of the turn that was checked.
	MessageID string `json:"messageId,omitempty"`
	// SentBack says the failure went to the agent to fix.
	SentBack  bool  `json:"sentBack,omitempty"`
	UpdatedAt int64 `json:"updatedAt"`
}

// ManagerStatus is what Agentman is doing.
type ManagerStatus struct {
	// State is "idle", "thinking", "needs_key" or "error".
	State string `json:"state"`
	Error string `json:"error,omitempty"`
	// KeySet reports whether a subscription or API key is ready.
	KeySet bool `json:"keySet"`
	// ActiveSubscription names the CLI subscription running Agentman, if any.
	ActiveSubscription string `json:"activeSubscription,omitempty"`
}

// Brief is Agentman's living summary of one agent: what it is doing, and
// what it needs, so neither Agentman nor the user has to read everything.
type Brief struct {
	SessionID string `json:"sessionId"`
	Name      string `json:"name"`
	// Summary is the brief in a sentence or two.
	Summary string   `json:"summary"`
	Goal    string   `json:"goal,omitempty"`
	Done    []string `json:"done,omitempty"`
	Now     string   `json:"now,omitempty"`
	Blocked string   `json:"blocked,omitempty"`
	// NeedsYou is what the agent wants from the user, if anything.
	NeedsYou string   `json:"needsYou,omitempty"`
	Files    []string `json:"files,omitempty"`
	// Notable marks a brief worth telling the user about now.
	Notable bool `json:"notable,omitempty"`
	// UpdatedAt is when it was written, in milliseconds.
	UpdatedAt int64 `json:"updatedAt"`
}

// ApproveKinds are the kinds of low-risk request Agentman may answer by
// itself, each the user's to switch off.
type ApproveKinds struct {
	// Reads is reading and searching files inside the agent's folder.
	Reads bool `json:"reads"`
	// Edits is changing files inside the agent's folder.
	Edits bool `json:"edits"`
	// Commands is read-only commands, tests, builds and linters.
	Commands bool `json:"commands"`
	// Continue is a bare "continue?".
	Continue bool `json:"continue"`
}

// PermissionRule is one of the user's own rules.
type PermissionRule struct {
	// Action is "allow" (Agentman may approve it) or "ask" (it always waits
	// for the user).
	Action string `json:"action"`
	// Kind is "command", "edit", "read", "network" or "any".
	Kind string `json:"kind"`
	// Pattern is matched against the command, or the path (inside the
	// agent's folder, or absolute) or URL: * stands for anything, ? for one
	// character.
	Pattern string `json:"pattern"`
	// Folder limits the rule to agents working in it, or below it; empty
	// for every agent.
	Folder string `json:"folder,omitempty"`
}

// PermissionCheck is what Agentman would do with one request.
type PermissionCheck struct {
	// Auto means Agentman would approve it by itself.
	Auto bool `json:"auto"`
	// Summary says what is asked; Reason why it would wait, when it would.
	Summary string `json:"summary"`
	Reason  string `json:"reason,omitempty"`
}
