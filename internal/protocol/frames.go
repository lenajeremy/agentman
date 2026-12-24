package protocol

import "encoding/json"

// Version is the wire protocol version. Bumped only on a breaking change, so
// an old app talking to a new relay fails loudly rather than subtly.
const Version = 2

// APILevel counts what apps can rely on a daemon for. Unlike Version it
// never breaks anything: it goes up by one whenever an app comes to need a
// daemon feature that older daemons lack, so an app can tell a daemon too
// old for it, and upgrade it, from one that is merely older. A newer daemon
// works with an older app, which ignores what it doesn't know. A daemon
// that reports no level is level 0.
//
//  1. The daemon reports its API level and how it was installed
//     (DaemonInfo), am version --json says both of any am, and am setup
//     sets everything up, the daemon's copy at ~/.agentman/bin/am included.
const APILevel = 1

// Peer names a routing destination.
type Peer string

const (
	PeerDaemon Peer = "daemon"
	PeerApp    Peer = "app"
	// PeerRelay marks a control frame the relay handles itself — pairing and
	// connection status. Everything else it forwards without looking inside.
	PeerRelay Peer = "relay"
)

// Envelope wraps every frame on the wire.
//
// The relay routes on this and does not interpret Payload for daemon/app
// traffic. Between a Mac and a phone that have opened a session (see
// package e2e) the body travels in Sealed instead, which the relay can
// neither read nor change. Relay control frames necessarily remain
// relay-readable.
type Envelope struct {
	V  int    `json:"v"`
	ID string `json:"id"`
	// From is assigned by the relay for app-originated requests. Clients must
	// not trust a value they supplied themselves; the relay overwrites it
	// before forwarding so daemon subscription ownership cannot be spoofed.
	From string `json:"from,omitempty"`
	// ReplyTo echoes the ID of the request this answers.
	ReplyTo string          `json:"replyTo,omitempty"`
	To      Peer            `json:"to"`
	Payload json.RawMessage `json:"payload"`
	// Sealed is the body sealed end to end, in place of Payload.
	Sealed *Sealed `json:"sealed,omitempty"`
}

/* ----------------------------- app → daemon ------------------------------ */

// RequestType discriminates an app request.
type RequestType string

const (
	ReqListSessions  RequestType = "list_sessions"
	ReqSubscribe     RequestType = "subscribe"
	ReqUnsubscribe   RequestType = "unsubscribe"
	ReqFetchMessages RequestType = "fetch_messages"
	ReqSendMessage   RequestType = "send_message"
	ReqInterrupt     RequestType = "interrupt"
	// ReqFetchPrompts pages back through what the user said to the session
	// named by SessionID, for ↑ in a message box: from Before, a cursor of
	// fetch_messages or of an earlier fetch_prompts, up to about Limit of
	// the user's own messages, and nothing else of the conversation.
	// Answered with EvtPage. Additive: an older daemon rejects it, and the
	// app goes back only as far as the thread it has.
	ReqFetchPrompts RequestType = "fetch_prompts"
	// ReqSendQueued tells the agent to read the messages it is holding now,
	// rather than when its current step ends: Ctrl-X Ctrl-S in Claude Code.
	// Answered with a send_result, like interrupt.
	ReqSendQueued RequestType = "send_queued"
	// ReqAnswer selects an option in a pending question.
	ReqAnswer RequestType = "answer_question"
	// ReqMoveQuestion goes to another question of a multi-question form,
	// Step (from 1; one past the last is its review), without answering.
	ReqMoveQuestion RequestType = "move_question"
	// ReqCloseQuestion closes a Closable question without answering it.
	ReqCloseQuestion RequestType = "close_question"
	// ReqRegisterPush hands the daemon an Expo push token so it can reach the
	// phone once iOS has suspended the app and the websocket is gone. Additive:
	// a daemon that predates it rejects the type and the app carries on with
	// local notifications, so this needs no protocol version bump.
	ReqRegisterPush RequestType = "register_push"
	// ReqOpenServer shares one of a session's servers as a preview link, and
	// ReqCloseServer stops sharing it. Additive, like register_push: an older
	// daemon rejects the type and the app says the Mac needs updating.
	ReqOpenServer  RequestType = "open_server"
	ReqCloseServer RequestType = "close_server"
	// ReqStopServer ends the process listening on a port. Unlike close_server,
	// which only withdraws the public link, this one is not undoable from the
	// phone: nothing here can start a dev server again.
	ReqStopServer  RequestType = "stop_server"
	ReqListFiles   RequestType = "list_files"
	ReqReadFile    RequestType = "read_file"
	ReqListChanges RequestType = "list_changes"
	ReqFileDiff    RequestType = "file_diff"
	// ReqReadSeenFile reads one absolute path, and only one the session's
	// agent already opened. It is what lets a screenshot written to a temp
	// directory be looked at, without the daemon serving the whole disk.
	ReqReadSeenFile RequestType = "read_seen_file"
	// ReqReadFileChunk and ReqReadSeenFileChunk read one piece of an image the
	// matching request above can preview, from Offset.
	//
	// A preview is resized to fit a phone and the relay. The file itself is
	// fetched a piece at a time, each piece asked for after the last arrived,
	// so the whole of it never has to fit in one frame and a slow phone is
	// never sent more than it has asked for. Additive: an older daemon rejects
	// the type and the app keeps the preview it has.
	ReqReadFileChunk     RequestType = "read_file_chunk"
	ReqReadSeenFileChunk RequestType = "read_seen_file_chunk"
	// A paired phone can browse launchable folders beneath the Mac user's home
	// and start a new local agent process in one of them.
	ReqListDirectories RequestType = "list_directories"
	// ReqReadPicture asks for a picture in a folder ReqListDirectories may
	// browse (Path), shrunk to Size pixels across, for choosing a project's
	// picture from the Mac's files. Answered with an EvtPicture.
	ReqReadPicture  RequestType = "read_picture"
	ReqStartSession RequestType = "start_session"
	// ReqListFolders names every directory an agent has ever run in, with a
	// count. It is what the folder filter's Recent list shows, and the only
	// route to a directory the browser cannot reach: that one skips
	// dot-directories and stops at the Mac user's home.
	ReqListFolders RequestType = "list_folders"
	// ReqDirectorySessions lists the sessions recorded under one directory,
	// ended ones included. Discovery answers "what is running"; this answers
	// "what have I run here", which no sweep can, because a session stops
	// being discoverable the moment its process exits.
	ReqDirectorySessions RequestType = "directory_sessions"
	// ReqResumeSession reopens a session in a tmux pane so it can be typed
	// into. Most of what a folder holds is read-only — the process is gone —
	// but every CLI can reopen one of its own sessions by id, so read-only is
	// a state to leave rather than a fact to live with.
	ReqResumeSession RequestType = "resume_session"
	// ReqEndSession closes the pane a session runs in.
	//
	// Not "stop the agent": the transcript survives and the session reappears
	// in its folder's history. What ends is the cost of leaving it open,
	// which is what made panes pile up once opening them became easy.
	ReqEndSession RequestType = "end_session"
	// ReqHandoffSession moves a live session to the other side of
	// Session.Handoff: one Agentman runs itself into a terminal pane, or one
	// in Agentman's pane back into Agentman. The same conversation carries
	// on there; answered with EvtSessionStarted and the id it goes by now.
	// Only between turns.
	ReqHandoffSession RequestType = "handoff_session"
	// ReqReleaseSession asks the daemon to stop driving a session, so a
	// terminal can open it: Muse lets one connection drive a session at a
	// time, and `am muse resume` sends this before it opens one. Muse will not
	// let go mid-turn; with Stop the turn is ended first, otherwise the reply
	// is an error saying the turn is still running.
	ReqReleaseSession RequestType = "release_session"
	// ReqCreateDirectory makes one folder for a new session to start in.
	// Starting an agent somewhere new should not need a trip to the Mac.
	ReqCreateDirectory RequestType = "create_directory"
	// ReqListArtifacts lists the documents a session's agent wrote for the
	// user (see Artifact), answered with EvtArtifacts. ReqReadArtifact reads
	// one, named by Path, and is answered with EvtWorkspace of kind
	// "artifact": text, or an image preview, under the same limits as a
	// workspace file.
	//
	// ReqReviewArtifact answers the agent's request to approve one: Path names
	// it, Approve says which way, and Text carries the user's comment when
	// they ask for changes. It delivers a message to the agent, so it is
	// answered like a send, with EvtSendResult for ClientID.
	//
	// Additive: an older daemon rejects the types, and the app only offers
	// them for a session that reports artifacts at all.
	ReqListArtifacts  RequestType = "list_artifacts"
	ReqReadArtifact   RequestType = "read_artifact"
	ReqReviewArtifact RequestType = "review_artifact"
	// ReqSetMode and ReqSetModel switch a session's mode or model to Text,
	// which must be one of the session's Modes or Models. Each is a terminal
	// action like a send — under the session's lock, in order, refused while
	// a question is pending — and is answered with EvtSendResult for
	// ClientID once the adapter has seen the switch take.
	ReqSetMode  RequestType = "set_mode"
	ReqSetModel RequestType = "set_model"
	// ReqListCommits pages through the commits that touched a session's
	// directory, newest first, starting Offset commits in. ReqCommitFiles
	// lists the files one Commit changed, and ReqCommitDiff is one of them,
	// named by Path, as a diff against the commit's first parent. Each is
	// answered with EvtWorkspace, of kind "commits", "commit" and "diff".
	//
	// Additive: an older daemon rejects the types and the app says the Mac
	// needs updating.
	ReqListCommits RequestType = "list_commits"
	ReqCommitFiles RequestType = "commit_files"
	ReqCommitDiff  RequestType = "commit_diff"
	// ReqListBranches names the repository's local and remote-tracking
	// branches, newest first, answered with EvtWorkspace of kind "branches".
	// A branch is shown by passing its Ref to ReqListCommits, which reads its
	// history without checking it out: the working tree, the index and HEAD
	// stay as the agent left them.
	ReqListBranches RequestType = "list_branches"
	// ReqRenameSession gives the session named by SessionID the display
	// name in Text, everywhere it shows; an empty Text gives it back the
	// agent's own name. The session's ID never changes.
	ReqRenameSession RequestType = "rename_session"
	// ReqSetAgentAlerts turns the session named by SessionID's own alerts on
	// or off, as Alerts says: while Agentman is on, the user hears from that
	// agent itself as well as through Agentman. Answered with
	// EvtSessionUpdate.
	ReqSetAgentAlerts RequestType = "set_agent_alerts"
	// ReqToolsTitle asks Agentman for a plain line saying what a run of tool
	// calls did and why. Steps are the run's calls, with their titles; Text
	// is what the agent said just before them.
	ReqToolsTitle RequestType = "tools_title"
	// ReqChangeTitles asks Agentman for a plain sentence over each change in
	// a file's diff, for the person reviewing it: Path is the file, Text its
	// unified diff. Answered with EvtChangeTitles, Titles one per hunk in
	// order ("" for one it couldn't title).
	ReqChangeTitles RequestType = "change_titles"
	// The right panel's git actions, in the folder of the session named by
	// SessionID, or with no session in the folder at Path (absolute), as the
	// Mac's editor asks. ReqGitStatus reads the branch and how it stands against its
	// upstream and the default branch. ReqGitCommit commits the files in
	// Paths with the message in Text; an empty Text has Agentman write one.
	// ReqGitPush pushes the branch, setting its upstream the first time.
	// ReqGitCreatePR pushes what isn't pushed and opens a pull request with
	// the GitHub CLI. Each is answered with EvtGit, the branch as it stands
	// after, and what was done.
	// ReqUndoChange puts one change in a file back as it was, in the folder
	// of the session named by SessionID: Path is the file, Undo the change's
	// lines. Answered with EvtChangeUndone, or an error when the file no
	// longer has the change where it was.
	ReqUndoChange RequestType = "undo_change"
	// ReqUndoFile discards all uncommitted changes to Path in the session's
	// folder (checkout HEAD for tracked files, remove for untracked files).
	ReqUndoFile RequestType = "undo_file"
	// ReqReviewGuide returns a structured Guided Review walkthrough for the
	// session's uncommitted or branch changes, cached by diff hash.
	ReqReviewGuide RequestType = "review_guide"
	ReqGitStatus   RequestType = "git_status"
	ReqGitCommit   RequestType = "git_commit"
	ReqGitPush     RequestType = "git_push"
	ReqGitCreatePR RequestType = "git_create_pr"
	// Worktrees, so several agents can work in one repository at once, each
	// on a branch of its own in a folder of its own. ReqCreateWorktree makes
	// one named Text from the repository at Path (relative to home) or of
	// the session named by SessionID, on a new branch from what that folder
	// has checked out, under ~/Agentman/Worktrees/<repo>/<name>, with the
	// repository's .env files copied in; answered with EvtWorktree.
	// ReqListWorktrees lists a repository's worktrees, answered with
	// EvtWorktrees. ReqRemoveWorktree removes one Agentman made, at Path; it
	// refuses one with uncommitted changes or a running agent unless Force.
	ReqCreateWorktree RequestType = "create_worktree"
	ReqListWorktrees  RequestType = "list_worktrees"
	ReqRemoveWorktree RequestType = "remove_worktree"
	// Related sessions branched from an existing conversation:
	// ReqStartSideChat starts an isolated side chat (/btw) with the parent's
	// budgeted context; ReqForkSession forks a thread to try another approach;
	// ReqSwitchAgent hands an active thread off to another provider (Kind)
	// with a portable transcript summary. All answer with EvtSessionStarted.
	ReqStartSideChat RequestType = "start_side_chat"
	ReqForkSession   RequestType = "fork_session"
	ReqSwitchAgent   RequestType = "switch_agent"
)

// Request is anything the app asks of the daemon.
//
// Subscribe/Unsubscribe are what keep the zero-storage design affordable: the
// app subscribes when a session screen gains focus and drops it on blur, so
// only the session actually being watched streams anything.
type Request struct {
	Type      RequestType `json:"type"`
	SessionID string      `json:"sessionId,omitempty"`
	// E2E asks for a sealed session: ReqE2EOpen.
	E2E *E2EOpen `json:"e2e,omitempty"`
	// Before is a cursor from a previous page; empty means newest.
	Before string `json:"before,omitempty"`
	Limit  int    `json:"limit,omitempty"`
	// Days is how far back ReqUsage looks.
	Days int    `json:"days,omitempty"`
	Text string `json:"text,omitempty"`
	// OptionKey selects an option on ReqAnswer.
	QuestionID string `json:"questionId,omitempty"`
	OptionKey  string `json:"optionKey,omitempty"`
	// OptionKeys and AnswerText support API questions that allow several
	// selections or a custom response. OptionKey remains the terminal-menu path.
	OptionKeys []string `json:"optionKeys,omitempty"`
	AnswerText string   `json:"answerText,omitempty"`
	// Step is the question ReqMoveQuestion goes to.
	Step int `json:"step,omitempty"`
	// Stop ends the turn under way before ReqReleaseSession lets go.
	Stop bool `json:"stop,omitempty"`
	// ClientID is echoed on SendResult so the app can settle its optimistic
	// message bubble.
	ClientID string `json:"clientId,omitempty"`
	// CardID names the card on ReqManagerCardReply and ReqManagerCardDismiss.
	CardID string `json:"cardId,omitempty"`
	// EntryID names the conversation entry on ReqManagerEntryClose.
	EntryID string `json:"entryId,omitempty"`
	// ScheduleID names the schedule on ReqManagerScheduleCancel.
	ScheduleID string `json:"scheduleId,omitempty"`
	// Images are sent with a message to Agentman on ReqManagerSend.
	Images []InlineImage `json:"images,omitempty"`
	// Steps are the tool calls a tools_title request is about.
	Steps []Tool `json:"steps,omitempty"`
	// Note and Key are saved by ReqKnowledgeWrite and ReqKeySet.
	Note *Note `json:"note,omitempty"`
	Key  *Key  `json:"key,omitempty"`
	// Language is the change on ReqLSPSet, or names the server on
	// ReqLSPRemove.
	Language *LanguageChange `json:"language,omitempty"`
	// PushToken carries an Expo push token on ReqRegisterPush.
	PushToken string `json:"pushToken,omitempty"`
	// Notify carries that phone's choice of alerts on ReqRegisterPush. Absent
	// from an app that predates the choice, which keeps whatever the phone
	// last chose, or the defaults for a phone that never chose.
	Notify *NotifyPrefs `json:"notify,omitempty"`
	// Device is what a phone says about itself, for the Mac's list of
	// devices: on the session list it asks for as it connects, and on
	// ReqRegisterPush. Absent from apps that predate it.
	Device *DeviceInfo `json:"device,omitempty"`
	// DeviceID names the device on ReqRemoveDevice, as EvtDevices lists it.
	DeviceID string `json:"deviceId,omitempty"`
	// Change is ReqChangePrefs's change, and ReqProjectPicture's project.
	Change *PrefsChange `json:"change,omitempty"`
	// Seed is ReqSeedPrefs's prefs.
	Seed *PrefsSeed `json:"seed,omitempty"`
	// RelayURL is the relay ReqCheckRelay checks and ReqSetRelay switches to.
	RelayURL string `json:"relayUrl,omitempty"`
	// Alerts is the choice on ReqSetAgentAlerts.
	Alerts *bool `json:"alerts,omitempty"`
	// Port names the server on ReqOpenServer and ReqCloseServer.
	Port int `json:"port,omitempty"`
	// Path is relative to the session's working directory for workspace reads,
	// or relative to the Mac user's home for launch directory requests. It is
	// never an absolute path supplied by the phone.
	Path string `json:"path,omitempty"`
	// WithPictures asks ReqListDirectories for the folder's pictures too.
	WithPictures bool `json:"withPictures,omitempty"`
	// Size is how many pixels across ReqReadPicture's picture is wanted.
	Size int `json:"size,omitempty"`
	// Offset is where a chunk request starts reading, in bytes.
	Offset int64 `json:"offset,omitempty"`
	// UploadIDs names images the phone left with the relay, to be collected by
	// the daemon and handed to the agent as file paths. They are tickets, not
	// filenames: nothing in them reaches the filesystem.
	UploadIDs []string `json:"uploadIds,omitempty"`
	// UploadKeys, in a sealed request, is the key each upload was sealed
	// with, in UploadIDs' order: the relay keeps a box it can't open.
	UploadKeys []string `json:"uploadKeys,omitempty"`
	// Voice is one part of a recording to write out, on "transcribe".
	Voice *VoiceClip `json:"voice,omitempty"`
	// File is one part of a file sent to an agent, on "attach_file".
	File *FilePart `json:"file,omitempty"`
	// VoiceSignIn is a step of signing in to Celery for voice prompts.
	VoiceSignIn *VoiceSignIn `json:"voiceSignIn,omitempty"`
	// Kind and Path select a local agent and a directory relative to home.
	Kind Kind `json:"kind,omitempty"`
	// Model is an optional target model id when switching providers in place.
	Model string `json:"model,omitempty"`
	// Approve is the verdict on ReqReviewArtifact: true approves the
	// artifact, false asks for changes, described by Text.
	Approve bool `json:"approve,omitempty"`
	// Commit is a full commit hash on ReqCommitFiles and ReqCommitDiff, as
	// ReqListCommits reported it.
	Commit string `json:"commit,omitempty"`
	// Ref is the branch ReqListCommits reads, in full — refs/heads/… or
	// refs/remotes/… — as ReqListBranches reported it. Empty reads HEAD.
	Ref string `json:"ref,omitempty"`
	// Scope narrows ReqListChanges and ReqFileDiff: "" or "uncommitted" compares
	// the working tree against HEAD; "branch" compares the working tree
	// (committed + uncommitted + untracked) against the merge-base with the
	// repository's default branch.
	Scope string `json:"scope,omitempty"`
	// Paths are the files ReqGitCommit commits, relative to the session's
	// directory as ReqListChanges names them.
	Paths []string `json:"paths,omitempty"`
	// Undo is the change ReqUndoChange puts back.
	Undo *UndoChange `json:"undo,omitempty"`
	// Force removes a worktree with uncommitted changes or an agent in it,
	// on ReqRemoveWorktree, and reads plan limits again on ReqLimits.
	Force bool `json:"force,omitempty"`
	// IgnoreWhitespace leaves changes to whitespace alone out of a
	// ReqFileDiff or a ReqCommitDiff, as `git diff -w` does.
	IgnoreWhitespace bool `json:"ignoreWhitespace,omitempty"`
	// Viewing is the agents in front of the user, on ReqManagerViewing.
	Viewing []string `json:"viewing,omitempty"`
	// SessionIDs are the agents a manager_ship is for.
	SessionIDs []string `json:"sessionIds,omitempty"`
	// Queue is the work for a manager_queue_add; QueueID what a
	// manager_queue_remove takes out.
	Queue   *QueueItem `json:"queue,omitempty"`
	QueueID string     `json:"queueId,omitempty"`
	// WithFile asks a ReqCommitDiff for the file as the commit left it as
	// well, in the result's Text: the unchanged lines around a change, read
	// when someone opens them rather than sent with every diff.
	WithFile bool `json:"withFile,omitempty"`
	// Manager is the settings on ReqManagerSetSettings.
	Manager *ManagerSettings `json:"manager,omitempty"`
	// References are structured @thread, @project, and #PR mentions attached
	// to ReqSendMessage or ReqStartSession so the daemon can expand real
	// context (transcript excerpts, workspace git/tree state, PR details)
	// into the delivered prompt.
	References []MentionRef `json:"references,omitempty"`
}

const (
	MentionThread  = "thread"
	MentionProject = "project"
	MentionPR      = "pr"
)

// MentionRef names a thread, project, or pull request tagged in a composer
// message so the daemon can expand live context before delivering the prompt.
type MentionRef struct {
	Kind   string `json:"kind"`
	ID     string `json:"id,omitempty"`
	Name   string `json:"name,omitempty"`
	Path   string `json:"path,omitempty"`
	Number int    `json:"number,omitempty"`
	Branch string `json:"branch,omitempty"`
	URL    string `json:"url,omitempty"`
}

/* ----------------------------- daemon → app ------------------------------ */

// EventType discriminates a daemon event.
type EventType string

const (
	EvtSessions      EventType = "sessions"
	EvtSessionUpdate EventType = "session_update"
	EvtSessionGone   EventType = "session_gone"
	EvtMessages      EventType = "messages"
	EvtPage          EventType = "page"
	// EvtToolsTitle answers tools_title: the run's title is in Preview.
	EvtToolsTitle EventType = "tools_title"
	// EvtChangeTitles answers change_titles.
	EvtChangeTitles EventType = "change_titles"
	EvtTurnComplete EventType = "turn_complete"
	EvtSendResult   EventType = "send_result"
	// EvtServerOpened answers ReqOpenServer with the server's link.
	EvtServerOpened EventType = "server_opened"
	// EvtServerStopped answers ReqStopServer once the process is gone.
	EvtServerStopped EventType = "server_stopped"
	EvtError         EventType = "error"
	EvtWorkspace     EventType = "workspace"
	EvtGit           EventType = "git"
	EvtChangeUndone  EventType = "change_undone"
	// EvtReviewGuide answers ReqReviewGuide with ReviewGuide.
	EvtReviewGuide    EventType = "review_guide"
	EvtWorktree       EventType = "worktree"
	EvtWorktrees      EventType = "worktrees"
	EvtDirectories    EventType = "directories"
	EvtPicture        EventType = "picture"
	EvtSessionStarted EventType = "session_started"
	// EvtFolders answers ReqListFolders.
	EvtFolders EventType = "folders"
	// EvtSessionReleased answers ReqReleaseSession once the daemon has let go.
	EvtSessionReleased EventType = "session_released"
	// EvtSessionEnded answers ReqEndSession once the pane is gone.
	EvtSessionEnded EventType = "session_ended"
	// EvtDirectorySessions answers ReqDirectorySessions.
	//
	// Deliberately not EvtSessions. That one is the authoritative live
	// snapshot: the app replaces the status board with it and forgets the
	// transcripts of everything missing from it. A folder's list is neither
	// — it is a reply to one question, and most of it has already ended — so
	// sending it under that type put a month of finished sessions on the
	// board and left them there when the filter was cleared.
	EvtDirectorySessions EventType = "directory_sessions"
	// EvtArtifacts answers ReqListArtifacts.
	EvtArtifacts EventType = "artifacts"
)

// SendStatus is how far a sent message actually got.
//
// StatusQueued is neither success nor failure: it means a hook-delivery
// session will receive the text when its current turn ends. The app shows it
// distinctly rather than pretending the message was delivered.
type SendStatus string

const (
	StatusDelivered SendStatus = "delivered"
	StatusQueued    SendStatus = "queued"
	StatusFailed    SendStatus = "failed"
)

// Event is anything the daemon reports to the app.
type Event struct {
	Type      EventType `json:"type"`
	SessionID string    `json:"sessionId,omitempty"`
	// E2E answers a ReqE2EOpen: EvtE2ESession.
	E2E      *E2ESession `json:"e2e,omitempty"`
	Sessions []Session   `json:"sessions,omitzero"` // empty travels as []; the app requires the array
	Session  *Session    `json:"session,omitempty"`
	Messages []Message   `json:"messages,omitempty"`
	Page     *Page       `json:"page,omitempty"`

	// Turn completion — the signal that rings the phone.
	SessionName string `json:"sessionName,omitempty"`
	Preview     string `json:"preview,omitempty"`
	// Titles answers change_titles: a sentence per change, in order.
	Titles []string `json:"titles,omitempty"`

	// Send results.
	ClientID string     `json:"clientId,omitempty"`
	Status   SendStatus `json:"status,omitempty"`
	// Uploads is set on EvtSessionStarted: how many pictures from the phone
	// went with the request. A Mac from before they did leaves it out, and the
	// phone says the pictures stayed behind.
	Uploads int `json:"uploads,omitempty"`

	// Port and Link are set on EvtServerOpened.
	Port      int              `json:"port,omitempty"`
	Link      string           `json:"link,omitempty"`
	Workspace *WorkspaceResult `json:"workspace,omitempty"`
	Git       *GitState        `json:"git,omitempty"`
	Worktree  *Worktree        `json:"worktree,omitempty"`
	Worktrees []Worktree       `json:"worktrees,omitempty"`
	Usage     *Usage           `json:"usage,omitempty"`
	Limits    *Limits          `json:"limits,omitempty"`
	PairCode  *PairCode        `json:"pairCode,omitempty"`
	Devices   []Device         `json:"devices,omitempty"`
	// Prefs answers ReqPrefs, ReqChangePrefs and ReqSeedPrefs, and comes
	// to every app when they change.
	Prefs *Prefs `json:"prefs,omitempty"`
	// Library answers ReqLibrary and ReqRemoveProject, and comes to the apps
	// on this Mac when it changes.
	Library *Library `json:"library,omitempty"`
	// ProjectPicture answers ReqProjectPicture.
	ProjectPicture *ProjectPicture `json:"projectPicture,omitempty"`
	// Relay answers ReqRelay, ReqCheckRelay and ReqSetRelay.
	Relay *RelayInfo `json:"relay,omitempty"`
	// Device is the device that has just paired, on EvtDevicePaired.
	Device *Device        `json:"device,omitempty"`
	Search *SearchResults `json:"search,omitempty"`
	// Closed says, on EvtSessionEnded, that a terminal Agentman opened was
	// closed; otherwise the session only came off the list.
	Closed bool `json:"closed,omitempty"`
	// Directory names only; the app never needs the Mac's absolute home path.
	Directories []string `json:"directories,omitempty"`
	// Pictures are the pictures in the folder, on an EvtDirectories asked
	// WithPictures: [] for none, so a phone can tell a Mac too old to list
	// them, which leaves it out.
	Pictures []string `json:"pictures,omitzero"`
	// Picture answers ReqReadPicture.
	Picture *PictureContent `json:"picture,omitempty"`
	Path    string          `json:"path,omitempty"`
	// Folders carries agent counts. On EvtFolders it is the whole answer; on
	// EvtDirectories it rides alongside Directories, one entry per browsable
	// child that has agents under it, so a phone too old to know the field
	// simply browses without counts.
	Folders []Folder `json:"folders,omitempty"`
	// Artifacts is the answer on EvtArtifacts. omitzero rather than
	// omitempty, so a session with none says so with [] instead of leaving
	// the field out.
	Artifacts []Artifact `json:"artifacts,omitzero"`
	// Daemon rides on EvtSessions: which agentman this Mac runs, and what is
	// newer. A phone too old to know the field ignores it.
	Daemon *DaemonInfo `json:"daemon,omitempty"`

	// Agentman, the manager (manager.go).
	Entry           *ManagerEntry    `json:"entry,omitempty"`
	Entries         []ManagerEntry   `json:"entries,omitempty"`
	EntryID         string           `json:"entryId,omitempty"`
	Delta           string           `json:"delta,omitempty"`
	ManagerStatus   *ManagerStatus   `json:"managerStatus,omitempty"`
	ManagerSettings *ManagerSettings `json:"managerSettings,omitempty"`
	Brief           *Brief           `json:"brief,omitempty"`
	Briefs          []Brief          `json:"briefs,omitempty"`
	Verification    *Verification    `json:"verification,omitempty"`
	Verifications   []Verification   `json:"verifications,omitempty"`
	Missions        []Mission        `json:"missions,omitempty"`
	Ship            *ShipRun         `json:"ship,omitempty"`
	Queue           []QueueItem      `json:"queue,omitempty"`
	Permission      *PermissionCheck `json:"permission,omitempty"`
	// More says older manager entries remain, on EvtManagerHistory.
	More bool `json:"more,omitempty"`
	// Notes, Note and Keys answer the knowledge and key requests.
	Notes []Note `json:"notes,omitempty"`
	Note  *Note  `json:"note,omitempty"`
	Keys  []Key  `json:"keys,omitempty"`
	// LSP answers ReqLSPEndpoint, on the local socket only.
	LSP *LSPEndpoint `json:"lsp,omitempty"`
	// Tmux answers ReqAgentsTmux, and Terminal ReqSessionTerminal, on the
	// local socket only.
	Tmux     *AgentsTmux      `json:"tmux,omitempty"`
	Terminal *SessionTerminal `json:"terminal,omitempty"`
	// Transcript answers ReqTranscribe.
	Transcript *Transcript `json:"transcript,omitempty"`
	// VoiceAccount answers the voice_* requests.
	VoiceAccount *VoiceAccount `json:"voiceAccount,omitempty"`
	// Commands answers ReqListCommands, [] for an agent with none.
	Commands []Command `json:"commands,omitzero"`
	// Panel answers ReqCommandPanel.
	Panel *CommandPanel `json:"panel,omitempty"`
	// Files answers ReqFindFiles: paths in the session's folder, best match
	// first, [] when none match.
	Files []string `json:"files,omitzero"`
	// PRs answers ReqListPRs: pull requests in the repository, best match
	// first, [] when none match.
	PRs []PullRequest `json:"prs,omitzero"`
	// Attached answers ReqAttachFile.
	Attached *AttachedFile `json:"attached,omitempty"`
	// Languages answers the editor's language server requests.
	Languages *LanguagesState `json:"languages,omitempty"`
	// Schedules answers ReqManagerSchedules.
	Schedules []ManagerSchedule `json:"schedules,omitempty"`
	// ReviewGuide answers ReqReviewGuide.
	ReviewGuide *ReviewGuide `json:"reviewGuide,omitempty"`

	Error string `json:"error,omitempty"`
}

// DaemonInfo describes the agentman running on this Mac.
type DaemonInfo struct {
	DeviceName string `json:"deviceName,omitempty"`
	Version    string `json:"version"`
	// APILevel is the daemon's APILevel: what an app can rely on it for.
	// Missing, and so 0, from a daemon older than the field.
	APILevel int `json:"apiLevel,omitempty"`
	// Install is how the daemon's am was installed: "managed" (the copy
	// Agentman for Mac runs it from), "app" (inside an app), "homebrew",
	// "npm" or "download".
	Install string `json:"install,omitempty"`
	// Latest is the newest release. Empty until a check has succeeded, or
	// when checking is switched off.
	Latest string `json:"latest,omitempty"`
	// Behind counts the releases newer than Version.
	Behind int `json:"behind,omitempty"`
	// Releases are the newer releases, newest first, with what each changed.
	Releases []ReleaseNote `json:"releases,omitempty"`
	// Upgrade is the command that upgrades this install, chosen by how it was
	// installed: Homebrew, npm or the install script.
	Upgrade string `json:"upgrade,omitempty"`
	// Changelog links to every release's notes.
	Changelog string `json:"changelog,omitempty"`
	// Agentman is set while Agentman is on: it has its key, hears every
	// agent, and tells the user what matters, so the agents' own alerts stay
	// off unless the user asked for them.
	Agentman bool `json:"agentman,omitempty"`
}

// ReleaseNote is one release this Mac is missing.
type ReleaseNote struct {
	Version string `json:"version"`
	// Date is when it was published, in milliseconds.
	Date    int64    `json:"date,omitempty"`
	Changes []string `json:"changes,omitempty"`
	URL     string   `json:"url,omitempty"`
}

// WorkspaceResult is a bounded, read-only view of one session's directory.
// Worktree is one of a repository's working folders.
type Worktree struct {
	LaunchPath string `json:"launchPath,omitempty"` // Home-relative path accepted by start_session.
	// Path is the folder, absolute.
	Path string `json:"path"`
	// Name is the folder's name; Repo is the repository's own folder name.
	Name string `json:"name"`
	Repo string `json:"repo"`
	// Branch is checked out there; empty when detached.
	Branch string `json:"branch,omitempty"`
	// Main marks the repository's own folder, which can't be removed.
	Main bool `json:"main,omitempty"`
	// Agentman marks one Agentman made, which it can remove.
	Agentman bool `json:"agentman,omitempty"`
	// Copied are the .env files copied in when it was made, by path.
	Copied []string `json:"copied,omitempty"`
}

// GitState is a session's branch as the right panel's git actions need it,
// and, after one of them, what it did.
type GitState struct {
	SessionID string `json:"sessionId"`
	// Branch is empty while HEAD is detached.
	Branch string `json:"branch,omitempty"`
	// DefaultBranch is the remote's default, else main or master.
	DefaultBranch string `json:"defaultBranch,omitempty"`
	// Upstream is the branch pushed to, as origin/name; empty before the
	// first push.
	Upstream string `json:"upstream,omitempty"`
	// Ahead counts the commits not pushed: past the upstream, or on no
	// remote at all before the first push. Behind, the upstream's not here.
	Ahead          int `json:"ahead"`
	Behind         int `json:"behind"`
	AheadOfDefault int `json:"aheadOfDefault"`
	// Remote is where a first push goes: origin, else the first remote.
	Remote string `json:"remote,omitempty"`
	// Changes counts the files changed and not committed.
	Changes int `json:"changes"`
	// Done says what an action did: "committed", "pushed" or "pr_created".
	Done string `json:"done,omitempty"`
	// Commit and Message are the commit made, its short hash and message.
	Commit  string `json:"commit,omitempty"`
	Message string `json:"message,omitempty"`
	// URL is the pull request created, or the one already open.
	URL string `json:"url,omitempty"`
}

type WorkspaceResult struct {
	Kind             string            `json:"kind"`
	SessionID        string            `json:"sessionId"`
	Path             string            `json:"path,omitempty"`
	Entries          []WorkspaceEntry  `json:"entries,omitempty"`
	Changes          []WorkspaceChange `json:"changes,omitempty"`
	Text             string            `json:"text,omitempty"`
	Image            string            `json:"image,omitempty"` // base64, only for supported small images
	MIME             string            `json:"mime,omitempty"`
	Diff             string            `json:"diff,omitempty"`
	Truncated        bool              `json:"truncated,omitempty"`
	FormattingHidden int               `json:"formattingHidden,omitempty"`
	// Hidden counts entries withheld by privatePart. A listing that quietly
	// drops things is worse than one that refuses: the app said "no changes"
	// while twenty files were waiting, and nothing on screen could have told
	// you otherwise.
	Hidden int `json:"hidden,omitempty"`
	// Source describes the file Image was made from.
	Source *ImageSource `json:"source,omitempty"`
	// Data is one piece of a file, base64, on kind "chunk". Offset is where it
	// starts and Size is the length of the whole file, so the app knows both
	// what to ask for next and when it has everything.
	Data   string `json:"data,omitempty"`
	Offset int64  `json:"offset,omitempty"`
	Size   int64  `json:"size,omitempty"`
	// Version changes when the file does. Pieces are read in separate
	// requests, and an agent can rewrite a screenshot between two of them; a
	// download stitched from both would be neither image.
	Version string `json:"version,omitempty"`
	// Commits is one page of history on kind "commits", newest first, with
	// Truncated set when older commits follow. Branch names the branch that
	// is checked out, and is empty when HEAD is detached.
	Commits []WorkspaceCommit `json:"commits,omitempty"`
	Branch  string            `json:"branch,omitempty"`
	// BaseBranch is the default branch a "branch" scope diff compares against
	// (e.g. "main"), when one was resolved.
	BaseBranch string `json:"baseBranch,omitempty"`
	// Commit describes the commit on kind "commit", whose files are in
	// Changes.
	Commit *WorkspaceCommit `json:"commit,omitempty"`
	// Branches is the answer on kind "branches", newest first.
	Branches []WorkspaceBranch `json:"branches,omitempty"`
}

// WorkspaceBranch is one branch a session's history can be shown from.
type WorkspaceBranch struct {
	// Name is what to show: "main", or "origin/main" for a remote one.
	Name string `json:"name"`
	// Ref is the full name to send back on ReqListCommits.
	Ref    string `json:"ref"`
	Remote bool   `json:"remote,omitempty"`
	// Current marks the branch that is checked out.
	Current bool `json:"current,omitempty"`
	// UpdatedAt is when its newest commit was made, in milliseconds.
	UpdatedAt int64 `json:"updatedAt"`
}

// WorkspaceCommit is one commit, as far as it concerns a session's directory.
type WorkspaceCommit struct {
	Hash    string `json:"hash"`
	Subject string `json:"subject"`
	// Body is the rest of the message, sent on kind "commit" only.
	Body   string `json:"body,omitempty"`
	Author string `json:"author"`
	// AuthoredAt is when the change was written, in milliseconds.
	AuthoredAt int64 `json:"authoredAt"`
	Merge      bool  `json:"merge,omitempty"`
	// Files, Added and Removed size the commit within the session's
	// directory. A merge is measured against its first parent, which is what
	// it brought in. All three are absent when Git could not count in time.
	Files   int `json:"files,omitempty"`
	Added   int `json:"added,omitempty"`
	Removed int `json:"removed,omitempty"`
}

// ImageSource describes the file an image preview was made from.
//
// A preview is not always the file. One too large for a phone, or for the
// relay to carry in a frame, is resized first, and nothing in the bytes the
// app receives says so. This does, along with what fetching the file itself
// would bring, so the app can offer that and say how large it is.
type ImageSource struct {
	Size int64  `json:"size"`
	MIME string `json:"mime"`
	// Width and Height are zero for a format the daemon cannot decode.
	Width  int `json:"width,omitempty"`
	Height int `json:"height,omitempty"`
	// Reduced is true when the preview is a smaller copy rather than the file
	// itself, byte for byte.
	Reduced bool `json:"reduced,omitempty"`
}

type WorkspaceEntry struct {
	Name      string `json:"name"`
	Directory bool   `json:"directory"`
	Size      int64  `json:"size,omitempty"`
}

type WorkspaceChange struct {
	Path   string `json:"path"`
	Status string `json:"status"`
	// Category classifies the path as "code", "tests", or "generated".
	Category string `json:"category,omitempty"`
	// Added and Removed are line counts for this file. "Modified" says a file
	// changed; "+48 -3" says how much, which is what decides whether it is
	// worth opening on a phone. Zero for a binary file, where git reports no
	// line counts at all.
	Added   int `json:"added,omitempty"`
	Removed int `json:"removed,omitempty"`
}

/* ------------------------------ relay control ---------------------------- */

// ControlType discriminates a relay control frame.
type ControlType string

const (
	// CtlHello is sent by the relay on connect.
	CtlHello ControlType = "hello"
	// CtlPairRequest is sent by the daemon to obtain a pairing code.
	CtlPairRequest ControlType = "pair_request"
	// CtlPairCode returns that code.
	CtlPairCode ControlType = "pair_code"
	// CtlDaemonOnline and CtlDaemonOffline tell an app whether the Mac is
	// reachable. Offline is reported immediately rather than by timeout,
	// because the relay buffers nothing.
	CtlDaemonOnline  ControlType = "daemon_online"
	CtlDaemonOffline ControlType = "daemon_offline"
	// CtlAppDisconnected lets the daemon release only that connection's live
	// subscriptions without disrupting another phone watching the same agent.
	CtlAppDisconnected ControlType = "app_disconnected"
	CtlError           ControlType = "error"
	// CtlRemovedDevices is the daemon telling the relay which device tokens
	// it has removed, the whole list, as Tokens: sent first thing on every
	// connection and again whenever the list changes. The relay refuses
	// those tokens and closes their connections.
	CtlRemovedDevices ControlType = "removed_devices"
	// CtlDeviceRemoved is the relay telling a device, as it closes it, that
	// the computer it was paired with removed it.
	CtlDeviceRemoved ControlType = "device_removed"
	// CtlPaired is the relay telling the daemon that Code, one it asked
	// for (the digits or the QR token), was just redeemed, and the device
	// token it gave for it, as TokenID. A phone that paired by typing the
	// code can't prove it saw the code to the Mac, so the Mac takes this
	// token's first session, and no other's, on the relay's word.
	CtlPaired ControlType = "paired"
)

// Control is a frame the relay itself originates or consumes.
type Control struct {
	Type ControlType `json:"type"`
	// DaemonOnline is set on CtlHello.
	DaemonOnline bool `json:"daemonOnline,omitempty"`
	// Code and ExpiresAt are set on CtlPairCode.
	Code      string `json:"code,omitempty"`
	Token     string `json:"token,omitempty"`
	ExpiresAt int64  `json:"expiresAt,omitempty"`
	// LastSeenAt is set on CtlDaemonOffline when the daemon has been seen
	// before, so the app can say how long it has been gone.
	LastSeenAt int64  `json:"lastSeenAt,omitempty"`
	DeviceID   string `json:"deviceId,omitempty"`
	Message    string `json:"message,omitempty"`
	// Tokens are the removed device tokens, on CtlRemovedDevices.
	Tokens []string `json:"tokens,omitempty"`
	// TokenID is the device token a code was redeemed for, on CtlPaired.
	TokenID string `json:"tokenId,omitempty"`
}

// NewEnvelope marshals a payload into an envelope addressed to peer.
func NewEnvelope(id string, to Peer, payload any) (Envelope, error) {
	body, err := json.Marshal(payload)
	if err != nil {
		return Envelope{}, err
	}
	return Envelope{V: Version, ID: id, To: to, Payload: body}, nil
}

// NotifyPrefs is which alerts one phone wants pushed to it.
type NotifyPrefs struct {
	// SourceID lets this phone route a push to its paired computer.
	SourceID string `json:"sourceId,omitempty"`
	// Finished: an agent finished its turn.
	Finished bool `json:"finished"`
	// NeedsYou: an agent is blocked on an approval or a question.
	NeedsYou bool `json:"needsYou"`
	// Agentman: Agentman has something to say. Absent from apps that
	// predate it, which get it.
	Agentman *bool `json:"agentman,omitempty"`
	// Agents: each agent's own alerts even while Agentman is on and speaks
	// for them. Absent means no.
	Agents *bool `json:"agents,omitempty"`
}

// UndoChange is one change in a file, as its diff gave it: where its lines
// start in the file now, the lines it made there (with those around them),
// and the lines it replaced.
type UndoChange struct {
	NewStart int      `json:"newStart"`
	NewLines []string `json:"newLines"`
	OldLines []string `json:"oldLines"`
}
