import Foundation

// The daemon's protocol, as far as this app uses it. These mirror the Go types
// in internal/protocol (and the phone's mobile/lib/protocol.ts), with the same
// JSON names. Fields the app does not use yet are left out: decoding ignores
// them, so a newer daemon that adds fields still decodes.

/// The wire protocol version this app speaks (internal/protocol.Version).
let protocolVersion = 2

/// One frame on the socket, in either direction.
struct Envelope<Payload: Codable>: Codable {
    var v: Int
    var id: String
    var replyTo: String?
    var to: String?
    var payload: Payload
}

/// The parts of an envelope that say where it goes, read before the payload.
struct EnvelopeHeader: Decodable {
    var v: Int
    var id: String
    var replyTo: String?
}

// MARK: - Requests

enum RequestType: String, Codable, Sendable {
    case listSessions = "list_sessions"
    case subscribe
    case unsubscribe
    case fetchMessages = "fetch_messages"
    case fetchPrompts = "fetch_prompts"
    case sendMessage = "send_message"
    case interrupt
    case sendQueued = "send_queued"
    case answerQuestion = "answer_question"
    case moveQuestion = "move_question"
    case closeQuestion = "close_question"
    case readSeenFile = "read_seen_file"
    case renameSession = "rename_session"
    case setAgentAlerts = "set_agent_alerts"
    case setMode = "set_mode"
    case setModel = "set_model"
    case listFiles = "list_files"
    case readFile = "read_file"
    case listChanges = "list_changes"
    case fileDiff = "file_diff"
    case listCommits = "list_commits"
    case commitFiles = "commit_files"
    case commitDiff = "commit_diff"
    case listBranches = "list_branches"
    case gitStatus = "git_status"
    case gitCommit = "git_commit"
    case gitPush = "git_push"
    case gitCreatePR = "git_create_pr"
    case createWorktree = "create_worktree"
    case listWorktrees = "list_worktrees"
    case removeWorktree = "remove_worktree"
    case usage
    case limits
    case pairCode = "pair_code"
    case devices
    case removeDevice = "remove_device"
    case resetPairings = "reset_pairings"
    /// The prefs for projects and agents the daemon keeps for every app.
    case prefs
    case changePrefs = "change_prefs"
    case projectPicture = "project_picture"
    case seedPrefs = "seed_prefs"
    /// The projects agents have worked in and the sessions not running now,
    /// kept through restarts; taking a project off it.
    case library
    case removeProject = "remove_project"
    /// Which relay this Mac reaches its phones through; whether an address
    /// answers as one; switching to it.
    case relay
    case checkRelay = "check_relay"
    case setRelay = "set_relay"
    case search
    case startSession = "start_session"
    case listFolders = "list_folders"
    case directorySessions = "directory_sessions"
    case resumeSession = "resume_session"
    case endSession = "end_session"
    case handoffSession = "handoff_session"
    case listArtifacts = "list_artifacts"
    case readArtifact = "read_artifact"
    case reviewArtifact = "review_artifact"
    case openServer = "open_server"
    case closeServer = "close_server"
    case stopServer = "stop_server"
    case toolsTitle = "tools_title"
    case changeTitles = "change_titles"
    case undoChange = "undo_change"
    case undoFile = "undo_file"
    case reviewGuide = "review_guide"
    case managerSend = "manager_send"
    case managerHistory = "manager_history"
    case managerStop = "manager_stop"
    case managerReset = "manager_reset"
    case managerSettings = "manager_settings"
    case managerSetSettings = "manager_set_settings"
    case managerSetKey = "manager_set_key"
    case managerBriefs = "manager_briefs"
    case managerVerifications = "manager_verifications"
    case managerMissions = "manager_missions"
    case managerShip = "manager_ship"
    case managerQueue = "manager_queue"
    case managerQueueAdd = "manager_queue_add"
    case managerQueueRemove = "manager_queue_remove"
    case managerCardReply = "manager_card_reply"
    case managerCardDismiss = "manager_card_dismiss"
    case managerEntryClose = "manager_entry_close"
    case knowledgeList = "knowledge_list"
    case knowledgeRead = "knowledge_read"
    case knowledgeWrite = "knowledge_write"
    case knowledgeDelete = "knowledge_delete"
    case managerImage = "manager_image"
    case managerSchedules = "manager_schedules"
    case managerScheduleCancel = "manager_schedule_cancel"
    case managerCheckPermission = "manager_check_permission"
    case managerViewing = "manager_viewing"
    case keysList = "keys_list"
    case keySet = "key_set"
    case keyDelete = "key_delete"
    case lspEndpoint = "lsp_endpoint"
    case lspStatus = "lsp_status"
    case lspSet = "lsp_set"
    case lspRemove = "lsp_remove"
    case sessionTerminal = "session_terminal"
    case transcribe
    case voiceAccount = "voice_account"
    case voiceSignInStart = "voice_signin_start"
    case voiceSignInVerify = "voice_signin_verify"
    case voiceSignOut = "voice_signout"
    case listCommands = "list_commands"
    case commandPanel = "command_panel"
    case attachFile = "attach_file"
    case listPRs = "list_prs"
    case startSideChat = "start_side_chat"
    case forkSession = "fork_session"
    case switchAgent = "switch_agent"
}

struct DaemonRequest: Codable, Sendable {
    var type: RequestType
    var sessionId: String?
    var before: String?
    var limit: Int?
    /// How far back a usage request looks: 1, 7, 30 or 90 days.
    var days: Int?
    var text: String?
    var questionId: String?
    var optionKey: String?
    var optionKeys: [String]?
    var answerText: String?
    /// The question moveQuestion goes to.
    var step: Int?
    var clientId: String?
    var path: String?
    var manager: ManagerSettings?
    var cardId: String?
    /// The conversation entry a manager_entry_close takes out.
    var entryId: String?
    var note: Note?
    var key: Key?
    var scheduleId: String?
    var images: [InlineImage]?
    /// The tool calls a tools_title request is about.
    var steps: [ToolCall]?
    /// A note's tier, on the knowledge requests.
    var kind: String?
    /// Optional target model when switching providers in place.
    var model: String?
    /// Where a page of commits starts, or a chunk of a file.
    var offset: Int?
    /// The commit a commit_files or commit_diff request is about.
    var commit: String?
    /// The branch list_commits reads; absent for the one checked out.
    var ref: String?
    /// Which changes list_changes / file_diff show: "uncommitted" (default) or "branch".
    var scope: String?
    /// Leaves changes to whitespace alone out of a file_diff or commit_diff.
    var ignoreWhitespace: Bool?
    /// Asks a commit_diff for the file as the commit left it as well.
    var withFile: Bool?
    /// The files a git_commit commits.
    var paths: [String]?
    /// Removes a worktree with uncommitted changes or an agent in it; reads
    /// plan limits again rather than the daemon's last answer.
    var force: Bool?
    /// Which way a review_artifact goes: approved, or changes asked for.
    var approve: Bool?
    /// The server an open_server, close_server or stop_server is about.
    var port: Int?
    /// A change to the editor's language servers, on lsp_set and lsp_remove.
    var language: LanguageChange?
    /// An agent's own alerts on or off, on set_agent_alerts.
    var alerts: Bool?
    /// The agents in front of the user, on manager_viewing.
    var viewing: [String]?
    /// The agents a manager_ship is for.
    var sessionIds: [String]?
    /// The work for a manager_queue_add; what a manager_queue_remove takes.
    var queue: QueueItem?
    var queueId: String?
    /// One part of a recording to write out, on transcribe.
    var voice: VoiceClip?
    /// One part of a file sent to an agent, on "attach_file".
    var file: FilePart?
    /// A step of signing in to Celery, for voice prompts.
    var voiceSignIn: VoiceSignIn?
    /// The device to remove, on "remove_device".
    var deviceId: String?
    /// The change on "change_prefs", and the project on "project_picture".
    var change: PrefsChange?
    /// The Mac's own prefs, brought over once, on "seed_prefs".
    var seed: PrefsSeed?
    /// The relay to check, or switch to ("" is Agentman's own).
    var relayUrl: String?
    /// Structured `@thread`, `@project`, and `#PR` mentions attached to a
    /// `send_message` or `start_session` request for daemon-side context expansion.
    var references: [MentionRef]?
    /// One diff hunk to revert, on `undo_change`.
    var undo: UndoChange?

    init(_ type: RequestType, sessionId: String? = nil) {
        self.type = type
        self.sessionId = sessionId
    }
}

/// A structured `@thread`, `@project`, or `#PR` reference sent alongside a
/// prompt so the daemon expands real transcript, project, or PR context.
struct MentionRef: Codable, Sendable, Equatable, Hashable {
    var kind: String
    var id: String?
    var name: String?
    var path: String?
    var number: Int?
    var branch: String?
    var url: String?
}

// MARK: - Events

enum SendStatus: String, Codable, Sendable {
    case delivered, queued, failed
}

struct DaemonEvent: Codable, Sendable {
    init(type: String) {
        self.type = type
    }

    var type: String
    var sessionId: String?
    /// On session_ended: whether ending it closed the terminal it ran in.
    /// Not when the user opened that terminal: the agent runs on there.
    var closed: Bool?
    var sessions: [Session]?
    /// Folders agents have run in, on "folders".
    var folders: [Folder]?
    /// The documents a session's agent wrote, on "artifacts".
    var artifacts: [Artifact]?
    /// The server shared, and its public link, on "server_opened".
    var port: Int?
    var link: String?
    var session: Session?
    var messages: [Message]?
    var page: Page?
    var sessionName: String?
    var preview: String?
    /// A sentence per change in a file, answering change_titles.
    var titles: [String]?
    var clientId: String?
    var status: SendStatus?
    var error: String?
    var daemon: DaemonInfo?
    var workspace: WorkspaceResult?
    var git: GitState?
    var worktree: Worktree?
    var worktrees: [Worktree]?
    var usage: Usage?
    /// What is left of each agent's plan, on "limits".
    var limits: Limits?
    var pairCode: PairCode?
    var devices: [Device]?
    /// The prefs, on "prefs", whenever they change.
    var prefs: Prefs?
    var projectPicture: ProjectPicture?
    /// The saved projects and sessions, on "library", whenever they change.
    var library: SavedLibrary?
    /// The relay in use, or one checked, on "relay".
    var relay: RelayInfo?
    /// The device that has just paired, on "device_paired".
    var device: Device?
    var search: MessageSearchResults?

    // Agentman, the manager.
    var entry: ManagerEntry?
    var entries: [ManagerEntry]?
    var entryId: String?
    var delta: String?
    var managerStatus: ManagerStatus?
    var managerSettings: ManagerSettings?
    var brief: Brief?
    var briefs: [Brief]?
    var verification: Verification?
    var verifications: [Verification]?
    var missions: [Mission]?
    var ship: ShipRun?
    var queue: [QueueItem]?
    /// What Agentman would do with a request, on "manager_permission".
    var permission: PermissionCheck?
    var more: Bool?

    var schedules: [ManagerSchedule]?

    // Knowledge and keys.
    var notes: [Note]?
    var note: Note?
    var keys: [Key]?

    /// Where the editor's language servers are, on "lsp_endpoint".
    var lsp: LSPEndpoint?
    /// How to show an agent's terminal, on "session_terminal".
    var terminal: SessionTerminal?
    /// What a recording said, on "transcript".
    var transcript: Transcript?
    /// Agentman's Celery account, on "voice_account".
    var voiceAccount: VoiceAccount?
    /// A session's "/" menu, on "commands".
    var commands: [SlashCommand]?
    /// What a panel command showed, on "command_panel".
    var panel: CommandPanel?
    /// A file part received, or where the file is kept, on "attached".
    var attached: AttachedFile?
    /// Pull requests in a repository, answering "list_prs".
    var prs: [PullRequest]?
    /// The editor's language servers, on "lsp_status".
    var languages: LanguagesState?
    /// Structured Guided Review walkthrough answering "review_guide".
    var reviewGuide: ReviewGuide?
}

/// One diff hunk to revert in `undo_change`.
struct UndoChange: Codable, Sendable, Equatable {
    var newStart: Int
    var newLines: [String]
    var oldLines: [String]
}

/// File category used by Guided Review and grouped Diff views.
enum ChangeCategory: String, Codable, Sendable, CaseIterable, Hashable {
    case code
    case tests
    case generated

    var title: String {
        switch self {
        case .code: "Code"
        case .tests: "Tests"
        case .generated: "Generated"
        }
    }

    /// Client-side fallback matching daemon's `classifyChangePath` when talking
    /// to an older daemon that omits `category`.
    static func classify(_ path: String) -> ChangeCategory {
        let lower = path.lowercased()
        let base = (lower as NSString).lastPathComponent
        let parts = lower.split(separator: "/").dropLast().map(String.init)
        let genExact: Set<String> = [
            "package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb",
            "cargo.lock", "gemfile.lock", "poetry.lock", "uv.lock", "composer.lock",
            "go.sum", "podfile.lock", "package.resolved", "flake.lock", "project.pbxproj",
            "contents.xcworkspacedata",
        ]
        let genSuffixes = [".pb.go", "_pb2.py", "_gen.go", ".gen.go", ".gen.ts", ".gen.tsx",
                           ".generated.go", ".generated.ts", ".generated.tsx", ".generated.swift",
                           ".g.dart", ".freezed.dart", ".snap", ".min.js", ".min.css", ".lock", ".lockb"]
        let genDirs: Set<String> = ["generated", "__generated__", "__snapshots__", "snapshots",
                                    "dist", "build", ".next", "vendor", "fixtures", "__fixtures__"]
        if genExact.contains(base) || genSuffixes.contains(where: { base.hasSuffix($0) }) ||
            ((base.contains("fixture") || base.contains("snapshot")) && (base.hasSuffix(".json") || base.hasSuffix(".yaml") || base.hasSuffix(".yml"))) ||
            parts.contains(where: { genDirs.contains($0) }) {
            return .generated
        }
        let testSuffixes = ["_test.go", "_test.py", "_test.rs", "_test.rb", "_spec.rb",
                            "tests.swift", "test.swift", "tests.kt", "test.kt", "tests.java", "test.java",
                            ".test.ts", ".test.tsx", ".test.js", ".test.jsx", ".spec.ts", ".spec.tsx",
                            ".spec.js", ".spec.jsx", ".cy.ts", ".cy.js"]
        let testDirs: Set<String> = ["test", "tests", "__tests__", "__mocks__", "testdata", "e2e", "cypress", "playwright", "integration"]
        if (base.hasPrefix("test_") && base.hasSuffix(".py")) ||
            testSuffixes.contains(where: { base.hasSuffix($0) }) ||
            parts.contains(where: { testDirs.contains($0) || $0.hasSuffix("tests") || $0.hasSuffix("uitests") }) {
            return .tests
        }
        return .code
    }
}

/// Structured Guided Review walkthrough for a session's changes.
struct ReviewGuide: Codable, Sendable, Equatable, Hashable {
    var headline: String
    var intent: String?
    var summary: String?
    var chapters: [ReviewChapter]
    var scope: String?
    var baseBranch: String?
    var diffHash: String
    var generatedAt: Int64
    var source: String?
    var note: String?
    var codeFiles: Int
    var testFiles: Int
    var generatedFiles: Int
    var codeAdded: Int
    var codeRemoved: Int
    var testAdded: Int
    var testRemoved: Int
    var genAdded: Int
    var genRemoved: Int
    var formattingHidden: Int? = nil

    var hiddenNonCodeCount: Int { testFiles + generatedFiles }
    var totalFiles: Int { codeFiles + testFiles + generatedFiles }
    var totalAdded: Int { codeAdded + testAdded + genAdded }
    var totalRemoved: Int { codeRemoved + testRemoved + genRemoved }
    var watchOuts: [(chapter: ReviewChapter, watchOut: ReviewWatchOut)] {
        chapters.compactMap { ch in ch.watchOut.map { (ch, $0) } }
    }
}

/// One narrative chapter grouping related file changes behind 3 beats:
/// what/why (`summary`), core mechanism with links (`mechanism`), and an
/// optional subtlety worth checking (`watchOut`).
struct ReviewChapter: Codable, Sendable, Equatable, Hashable, Identifiable {
    var id: String
    var index: Int
    var role: String? = nil
    var title: String
    var summary: String
    var mechanism: String? = nil
    var watchOut: ReviewWatchOut? = nil
    var links: [ReviewLink]?
    var files: [String]
    var fileHunks: [String: [ReviewHunkRef]]? = nil

    var roleLabel: String? {
        switch role {
        case "core": "Main"
        default: nil
        }
    }
}

/// A subtle behavior, edge case, or assumption flagged by the guide.
struct ReviewWatchOut: Codable, Sendable, Equatable, Hashable {
    var text: String
    var path: String
    var startLine: Int?
    var endLine: Int?
    var code: String?
}

/// A specific hunk line range within a file referenced by a chapter.
struct ReviewHunkRef: Codable, Sendable, Equatable, Hashable {
    var startLine: Int
    var endLine: Int?
    var label: String?
}

/// An inline clickable phrase inside a chapter summary anchored to a diff hunk.
struct ReviewLink: Codable, Sendable, Equatable, Hashable, Identifiable {
    var text: String
    var path: String
    var startLine: Int?
    var endLine: Int?
    var highlight: String?

    var id: String { "\(path):\(startLine ?? 0)-\(endLine ?? 0):\(text)" }
}

/// A GitHub pull request returned by list_prs for `#` mentions in the composer.
struct PullRequest: Codable, Sendable, Identifiable, Hashable {
    var number: Int
    var title: String
    var state: String
    var branch: String?
    var author: String?
    var url: String?
    var draft: Bool?
    var updatedAt: String?

    var id: Int { number }
}

/// The editor's language servers and where each comes from.
struct LanguagesState: Codable, Sendable, Equatable {
    var noDownloads: Bool
    var servers: [LanguageServer]
    /// The Node.js am downloaded, in bytes.
    var nodeSize: Int64?
}

struct LanguageServer: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    var language: String
    /// yours, mac, downloaded, download, missing or off.
    var source: String
    var path: String?
    var size: Int64?
    var downloadSize: String?
    var missing: String?
    var running: [String]?
}

/// One change to the language servers' settings.
struct LanguageChange: Codable, Sendable, Equatable {
    var server: String?
    var path: String?
    var disabled: Bool?
    var noDownloads: Bool?
}

/// One part of a recording: 16 kHz mono WAV, as Celery takes it, sent in
/// slices of its base64 that the daemon joins.
struct VoiceClip: Codable, Sendable {
    var id: String
    var part: Int
    var parts: Int
    var mime: String
    var data: String
}

/// A part received, or, for the last, what was said.
struct Transcript: Codable, Sendable {
    var id: String
    var done: Bool
    var text: String?
}

/// A step of signing in to Celery.
struct VoiceSignIn: Codable, Sendable {
    var email: String?
    var requestId: String?
    var code: String?
}

/// One entry of an agent's "/" menu, as the agent itself would offer it.
struct SlashCommand: Codable, Sendable, Equatable, Hashable {
    /// What follows the "/": "compact", "vercel:deploy".
    var name: String
    /// What goes before the name when it is typed, "/" when absent. Codex's
    /// skills take "$".
    var prefix: String?
    var description: String?
    /// "[instructions]", "<model>": what it takes.
    var argumentHint: String?
    /// builtin, bundled, personal, project, plugin or managed.
    var source: String?
    /// Sent without arguments, it answers in a panel of the terminal.
    var panel: Bool?
    /// A skill rather than a command: a message can name it anywhere.
    var skill: Bool?
    /// A skill's SKILL.md on this Mac, for a glance at it.
    var path: String?
}

/// One part of a file sent to an agent, joined and kept by the daemon.
struct FilePart: Codable, Sendable, Equatable {
    var id: String
    var part: Int
    var parts: Int
    var name: String
    var data: String
}

/// A file part received, or, for the last, where the daemon keeps the file.
struct AttachedFile: Codable, Sendable, Equatable {
    var id: String
    var done: Bool
    var path: String?
}

/// What a panel command (/usage, /status) showed in the agent's terminal.
struct CommandPanel: Codable, Sendable, Equatable {
    var command: String
    var text: String
}

/// Agentman's Celery account, for voice prompts.
struct VoiceAccount: Codable, Sendable, Equatable {
    var signedIn: Bool
    var email: String?
    var plan: String?
    var requestId: String?
}

/// An agent's terminal: the tmux session it runs in, and the command that
/// attaches a terminal to it.
struct SessionTerminal: Codable, Sendable, Equatable {
    var name: String
    var argv: [String]
}

/// The language servers' WebSocket on loopback, and the token it wants.
struct LSPEndpoint: Codable, Sendable, Equatable {
    var url: String
    var token: String
}

/// An image sent with a message: its type and its bytes, in base64.
struct InlineImage: Codable, Sendable, Hashable {
    var mime: String
    var data: String
}

/// Something Agentman scheduled for itself: a reminder, once or repeating,
/// or a watch on an agent whose result comes back to it.
struct ManagerSchedule: Codable, Sendable, Hashable, Identifiable {
    var id: String
    /// "reminder" or "watch".
    var kind: String
    var text: String
    /// When a reminder next fires, or a watch gives up, in milliseconds.
    var due: Int64
    var every: Int?
    var times: Int?
    var until: Int64?
    var fired: Int?
    var sessionId: String?
    var agentName: String?
    /// For a watch: "turn_end", "needs_user", "idle" or "ended".
    var condition: String?
    var createdAt: Int64

    var dueDate: Date { Date(timeIntervalSince1970: TimeInterval(due) / 1000) }
}

/// One of the user's notes for their agents. Body is empty in a list.
struct Note: Codable, Sendable, Hashable, Identifiable {
    var name: String
    /// "shared" (agents can read it) or "private" (only Agentman).
    var tier: String
    var title: String
    var always: Bool?
    var body: String?
    var updatedAt: Int64

    var id: String { tier + "/" + name }
}

/// An API key Agentman keeps for agents, without its value.
struct Key: Codable, Sendable, Hashable, Identifiable {
    /// The environment variable it becomes: ELEVENLABS_API_KEY.
    var name: String
    var description: String?
    /// "auto", "projects" or "ask".
    var rule: String
    var projects: [String]?
    var set: Bool
    var updatedAt: Int64

    var id: String { name }
}

/// What an agent's folder holds: a listing, its changes, a file, a diff,
/// or its history.
/// An agent's branch as the git actions need it, and, after one, what it did.
/// One of a repository's working folders.
/// What the agents on the Mac spent over a stretch of time, from their own
/// records: tokens by kind, and what the API would have charged for them.
/// A code a new phone or tablet connects with, good until `expires`.
/// What the user set for projects and agents, kept by the daemon for the
/// Mac and every phone alike.
struct Prefs: Codable, Sendable, Equatable {
    var projects: [String: ProjectPref]?
    var pinned: [String]?
    /// Milliseconds, by session id.
    var archived: [String: Int64]?
    var unarchived: [String: Int64]?
    var seeded: Bool?
    /// Each agent's last activity when the user last looked at it on any of
    /// their apps, in milliseconds, by session id.
    var seen: [String: Int64]?
    /// The spaces projects are sorted into, in order; the one the user is
    /// in on every app ("" or nil is every space); and whether agents in
    /// other spaces notify too.
    var spaces: [Space]?
    var space: String?
    var notifyAllSpaces: Bool?
}

/// A group of projects worked on together, such as Work or Personal.
struct Space: Codable, Sendable, Equatable, Identifiable {
    var id: String
    var name: String
    /// An emoji; empty is the name's first letter.
    var icon: String?
}

struct ProjectPref: Codable, Sendable, Equatable {
    var name: String?
    /// Names the picture; a new one each time it is replaced.
    var picture: String?
    var hidden: Bool?
    /// The space it is in; nil is none.
    var space: String?
}

/// Every project agents have worked in, and the sessions in them that aren't
/// running: the daemon keeps both, so a restart loses neither.
struct SavedLibrary: Codable, Sendable, Equatable {
    var projects: [SavedProject]
    var sessions: [SavedSession]
}

struct SavedProject: Codable, Sendable, Equatable {
    /// The project's key, as ProjectGroup's: its repository's folder.
    var id: String
    /// When an agent was last at work in it, in milliseconds.
    var usedAt: Int64
}

struct SavedSession: Codable, Sendable, Equatable {
    var session: Session
    var project: String
    /// It was open until the Mac or Agentman stopped; otherwise it closed.
    var paused: Bool?
    var closedAt: Int64?
}

struct PrefsChange: Codable, Sendable, Equatable {
    var project: String?
    var name: String?
    var hidden: Bool?
    var picture: PictureContent?
    var clearPicture: Bool?
    var sessionId: String?
    /// "pin", "unpin", "archive" or "unarchive".
    var choice: String?
    /// Agents looked at, each with the last activity it had then.
    var seen: [String: Int64]?
    /// With project: the space it goes in ("" for none).
    var space: String?
    /// A space made (no id) or renamed; a new one takes in `projects` that
    /// are in no space yet.
    var editSpace: Space?
    var projects: [String]?
    var removeSpace: String?
    var spaceOrder: [String]?
    /// The space the user goes into ("" for every space).
    var enterSpace: String?
    var notifyAllSpaces: Bool?
}

/// A picture's bytes, base64, and its type ("png", "jpeg"…).
struct PictureContent: Codable, Sendable, Equatable {
    var data: String
    var type: String
}

struct ProjectPicture: Codable, Sendable, Equatable {
    var project: String
    var picture: String
    var data: String
    var type: String
}

struct PrefsSeed: Codable, Sendable, Equatable {
    var prefs: Prefs
    var pictures: [String: PictureContent]?
}

/// A relay: the one this Mac uses, or one checked.
struct RelayInfo: Codable, Sendable, Equatable {
    /// Its address, as the daemon spells it.
    var url: String
    /// Agentman's own relay.
    var isDefault: Bool?
    /// What chose it when the app can't change it: "AGENTMAN_RELAY".
    var fixedBy: String?
    /// The daemon runs without a relay.
    var off: Bool?
    /// A check's answer: whether it answers as a relay, its version, or why not.
    var ok: Bool?
    var version: String?
    var error: String?

    enum CodingKeys: String, CodingKey {
        case url, fixedBy, off, ok, version, error
        case isDefault = "default"
    }

    /// The user's own relay, rather than Agentman's or none.
    var isOwn: Bool { isDefault != true && off != true }

    /// The address without its scheme, as it is said.
    var host: String {
        url.replacingOccurrences(of: "^[a-z]+://", with: "", options: [.regularExpression, .caseInsensitive])
    }
}

struct PairCode: Codable, Sendable, Equatable {
    /// The ten digits to type on the device.
    var code: String
    /// What the QR code holds: agentman://pair?token=….
    var url: String
    /// Milliseconds since 1970.
    var expiresAt: Int64
    var expires: Date { Date(timeIntervalSince1970: Double(expiresAt) / 1000) }
}

/// What a search found: a message in each conversation, the best first; or,
/// searching one conversation, every message there that matched, in order.
struct MessageSearchResults: Codable, Sendable, Equatable {
    var query: String
    /// The conversation searched, when it was one.
    var sessionId: String?
    var hits: [SearchHit]
    /// Conversations are still being read, so more may match later.
    var indexing: Bool?
}

struct SearchHit: Codable, Sendable, Equatable, Identifiable {
    /// The conversation, running or ended, so one never shown can be opened.
    var session: Session?
    var messageId: String
    var role: Role
    var ts: Int64?
    /// A couple of lines of the message, from just before the match.
    var snippet: String
    /// How many of its messages matched as well as this one.
    var matches: Int?

    var id: String { (session?.id ?? "") + "/" + messageId }
    var date: Date? { ts.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
}

/// A phone or tablet that has reached this Mac through the relay.
struct Device: Codable, Sendable, Equatable, Identifiable {
    var id: String
    /// The device's own name, where it can tell; absent from phone apps that
    /// predate it.
    var name: String?
    var model: String?
    /// "ios" or "android".
    var platform: String?
    var os: String?
    /// Milliseconds since 1970.
    var firstSeen: Int64
    var lastSeen: Int64
    var connected: Bool?
    /// It has opened a sealed session with this Mac: what they say to each
    /// other, the relay can't read. Absent until it does.
    var encrypted: Bool?
}

struct Usage: Codable, Sendable, Equatable {
    struct Tokens: Codable, Sendable, Equatable {
        var input: Int64
        var cacheRead: Int64
        var cacheWrite: Int64
        var output: Int64
        var total: Int64 { input + cacheRead + cacheWrite + output }
    }
    struct Cost: Codable, Sendable, Equatable {
        var input: Double
        var cacheRead: Double
        var cacheWrite: Double
        var output: Double
        var total: Double { input + cacheRead + cacheWrite + output }
    }
    struct Agent: Codable, Sendable, Equatable {
        var kind: String
        var sessions: Int
        var tokens: Tokens
        var cost: Double
        /// What an agent that bills in credits (Kiro) says its turns cost,
        /// not part of the cost. Absent for the rest, and from older daemons.
        var credits: Double?
    }
    /// A day of the chart, an hour over the last day.
    struct Bucket: Codable, Sendable, Equatable {
        /// Milliseconds since 1970.
        var start: Int64
        var cost: [String: Double]?
        var tokens: [String: Int64]?
        var credits: [String: Double]?
        var date: Date { Date(timeIntervalSince1970: Double(start) / 1000) }
    }
    struct Model: Codable, Sendable, Equatable {
        var model: String
        var kind: String
        var tokens: Tokens
        var cost: Double
        /// False for a model with no known price: its cost is left out.
        var priced: Bool
        /// The part Claude ran in fast mode, at a higher price, and the part
        /// spent advising another model during its turns: both counted above
        /// too. Absent when there was none, and from older daemons.
        var fast: Part?
        var advisor: Part?
        /// Its turns' cost in credits, for an agent that bills in them.
        var credits: Double?
    }
    /// Part of a model's share.
    struct Part: Codable, Sendable, Equatable {
        var tokens: Tokens
        var cost: Double
    }

    var days: Int
    var hourly: Bool?
    /// How wide the buckets are: "hour", "day", "week" or "month"; absent
    /// from daemons that predate it.
    var unit: String?
    var sessions: Int
    var tokens: Tokens
    var cost: Cost
    /// Credits agents that bill in them spent: a measure of its own.
    var credits: Double?
    var cacheSavings: Double
    var agents: [Agent]?
    var buckets: [Bucket]?
    var models: [Model]?
    /// Records that couldn't be read: usage may be short.
    var skipped: Int?
}

/// What is left of each agent's plan, as each agent reports it: Claude
/// Code's five hours and week, Codex's ChatGPT plan.
struct Limits: Codable, Sendable, Equatable {
    struct Agent: Codable, Sendable, Equatable {
        var kind: String
        /// "Max", "Plus", when the agent says.
        var plan: String?
        /// When the numbers were read, in milliseconds since 1970.
        var checkedAt: Int64
        /// The numbers the agent wrote down with its last reply, rather than
        /// asked of the account just now.
        var lastTurn: Bool?
        var windows: [Window]?
        /// Why there are no numbers, or why the ones shown are old.
        var problem: String?

        var checked: Date { Date(timeIntervalSince1970: Double(checkedAt) / 1000) }
    }
    struct Window: Codable, Sendable, Equatable, Identifiable {
        var id: String
        /// "session", "weekly", "monthly" or "other".
        var kind: String
        var label: String
        /// The share used, 0 to 100.
        var used: Double
        /// When it resets, in milliseconds since 1970.
        var resetsAt: Int64?
        /// How long the window lasts.
        var minutes: Int?

        var resets: Date? { resetsAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0) / 1000) : nil } }
    }

    var agents: [Agent]
}

struct Worktree: Codable, Sendable, Hashable, Identifiable {
    /// The folder, absolute.
    var path: String
    var name: String
    /// The repository's own folder name.
    var repo: String
    /// Checked out there; absent when detached.
    var branch: String?
    /// The repository's own folder.
    var main: Bool?
    /// Made by Agentman, under ~/Agentman/Worktrees, which it can remove.
    var agentman: Bool?
    /// The .env files copied in when it was made.
    var copied: [String]?
    var id: String { path }
}

struct GitState: Codable, Sendable, Equatable {
    var sessionId: String
    /// Absent while HEAD is detached.
    var branch: String?
    var defaultBranch: String?
    /// Where the branch is pushed, as origin/name; absent before its first push.
    var upstream: String?
    /// Commits not pushed; the upstream's not here.
    var ahead: Int
    var behind: Int
    var aheadOfDefault: Int
    var remote: String?
    /// Files changed and not committed.
    var changes: Int
    /// "committed", "pushed" or "pr_created", after an action.
    var done: String?
    var commit: String?
    var message: String?
    /// The pull request created, or the one already open.
    var url: String?

    var onDefaultBranch: Bool { branch != nil && branch == defaultBranch }
}

struct WorkspaceResult: Codable, Sendable {
    var kind: String
    var sessionId: String
    var path: String?
    var entries: [WorkspaceEntry]?
    var changes: [WorkspaceChange]?
    var text: String?
    /// Base64, for a supported image small enough to send.
    var image: String?
    var mime: String?
    var diff: String?
    var truncated: Bool?
    /// Formatting-only changed lines hidden when ignoreWhitespace is enabled.
    var formattingHidden: Int?
    /// Entries withheld because they hold secrets.
    var hidden: Int?
    var commits: [WorkspaceCommit]?
    /// The branch checked out; absent when detached.
    var branch: String?
    /// The base branch a "branch" scope diff compares against (e.g. "main").
    var baseBranch: String?
    var commit: WorkspaceCommit?
    var branches: [WorkspaceBranch]?
}

/// A dev server an agent is running.
struct Server: Codable, Sendable, Hashable, Identifiable {
    var port: Int
    /// The listening program: "node", "python3".
    var command: String?
    /// The page's title, when it serves HTML.
    var title: String?
    /// The public preview link while it is shared.
    var link: String?
    var id: Int { port }
}

/// A document an agent wrote for the user: a plan, a task list, a
/// walkthrough, a screenshot.
struct Artifact: Codable, Sendable, Hashable, Identifiable {
    var name: String
    /// "plan", "task", "walkthrough", "spec", "image", "video" or "file".
    var kind: String
    var title: String?
    var summary: String?
    var updatedAt: Int64
    var size: Int64
    var mime: String?
    /// The agent asked the user to approve it.
    var review: Bool?
    var id: String { name }
}

/// A folder agents have run in, with how many there and how many running.
struct Folder: Codable, Sendable, Hashable, Identifiable {
    var path: String
    var agents: Int
    var running: Int?
    var lastActivityAt: Int64?
    var id: String { path }
}

struct WorkspaceEntry: Codable, Sendable, Hashable, Identifiable {
    var name: String
    var directory: Bool
    var size: Int64?
    var id: String { name }
}

struct WorkspaceChange: Codable, Sendable, Hashable, Identifiable {
    var path: String
    /// "modified", "added", "deleted", "renamed" or "untracked".
    var status: String
    /// "code", "tests", or "generated".
    var category: String?
    var added: Int?
    var removed: Int?
    var id: String { path }

    var resolvedCategory: ChangeCategory {
        category.flatMap(ChangeCategory.init(rawValue:)) ?? ChangeCategory.classify(path)
    }
}

struct WorkspaceCommit: Codable, Sendable, Hashable, Identifiable {
    var hash: String
    var subject: String
    var body: String?
    var author: String
    var authoredAt: Int64
    var merge: Bool?
    var files: Int?
    var added: Int?
    var removed: Int?
    var id: String { hash }
}

struct WorkspaceBranch: Codable, Sendable, Hashable, Identifiable {
    var name: String
    var ref: String
    var remote: Bool?
    var current: Bool?
    var updatedAt: Int64
    var id: String { ref }
}

// MARK: - Agentman

/// One entry in the conversation with Agentman.
struct ManagerEntry: Codable, Sendable, Identifiable, Hashable {
    /// What Agentman approved, on an "approve" activity.
    var approved: ApprovedRequest?
    var id: String
    /// "user", "assistant", "activity", "brief" or "error".
    var role: String
    var text: String
    var ts: Int64
    var sessionId: String?
    var tool: String?
    var streaming: Bool?
    /// An image an activity looked at.
    var path: String?
    /// The images a user's message came with, by the names the daemon keeps
    /// them under.
    var images: [String]?
    /// On a "card" entry: a decision only the user can make.
    var card: ManagerCard?
    /// The user closed it, here or on the phone: it is left out.
    var closed: Bool?
}

/// A decision Agentman put in front of the user: an agent's question, with
/// its options, or its need in words, with a box to reply.
struct ManagerCard: Codable, Sendable, Hashable, Identifiable {
    var id: String
    /// "question", "needs_you", "key" or "note".
    var kind: String
    /// "open", "answered" (here, on the card), "settled" (no longer needs
    /// the user: answered in the agent, or the agent moved on) or
    /// "dismissed" (put away unanswered).
    var state: String
    var sessionId: String
    var agentName: String
    var title: String
    var detail: String?
    /// Why Agentman didn't answer it itself.
    var reason: String?
    /// Agentman's brief on the agent, for what it is working on.
    var context: String?
    var questionId: String?
    var options: [QuestionOption]?
    var multiple: Bool?
    var custom: Bool?
    /// The key a key card is about.
    var keyName: String?
    /// The option Agentman would pick, waiting on the user's OK.
    var suggested: String?
    var outcome: String?
    /// The note a note card suggests keeping.
    var note: Note?

    var isOpen: Bool { state == "open" }
    /// Settled or put away: the conversation no longer shows it.
    var isGone: Bool { state == "settled" || state == "dismissed" }

    /// The choices on the card: the agent's question, or whether to give a
    /// key.
    var question: Question? {
        switch kind {
        case "question":
            guard let questionId else { return nil }
            return Question(id: questionId, prompt: "", title: nil, detail: nil,
                            options: options ?? [], multiple: multiple, custom: custom)
        case "key", "offer":
            return Question(id: id, prompt: "", title: nil, detail: nil, options: options ?? [], multiple: false, custom: false)
        default:
            return nil
        }
    }
}

/// How much Agentman does by itself in a folder.
struct FolderTrust: Codable, Sendable, Hashable {
    var folder: String
    /// "watch", "suggest" or "handle".
    var level: String

    static let levels: [(id: String, title: String, detail: String)] = [
        ("watch", "Watch", "Reports activity and asks for approval."),
        ("suggest", "Suggest", "Highlights a suggested answer and waits for you."),
        ("handle", "Handle", "Auto-approves actions allowed by your rules."),
    ]

    /// The level that applies to a folder: the closest entry, or what the
    /// approving switch means where there is none.
    static func level(for folder: String, in settings: ManagerSettings?) -> String {
        guard let settings else { return "watch" }
        let home = NSHomeDirectory()
        func expanded(_ path: String) -> String { path.hasPrefix("~") ? home + path.dropFirst() : path }
        let closest = (settings.trust ?? [])
            .filter { folder == expanded($0.folder) || folder.hasPrefix(expanded($0.folder) + "/") }
            .max { expanded($0.folder).count < expanded($1.folder).count }
        return closest?.level ?? (settings.autoApprove ? "handle" : "watch")
    }
}

/// What Agentman approved by itself.
struct ApprovedRequest: Codable, Sendable, Hashable {
    var kind: String
    var target: String
    var folder: String?
}

/// What Agentman does on its own. Each is the user's to turn on.
struct Autopilot: Codable, Sendable, Hashable {
    /// Check an agent's work when it finishes a turn that changed something.
    var verify = false
    /// Give an agent the output of its failing tests to fix.
    var sendBack = false
    /// Offer to make a rule of what the user keeps approving.
    var learnRules = false
    /// Notice agents that have stopped getting anywhere.
    var unstick = false
    /// Notice agents working on the same files.
    var overlap = false
    /// Suggest a note for what the user keeps telling agents.
    var learnNotes = false
    /// Start queued work in the night, and report in the morning.
    var overnight = false
    /// "HH:MM"; nil takes the daemon's default.
    var nightStart: String?
    var nightEnd: String?
    var nightAgents: Int?
    /// Reviews by the model a day; nil is the daemon's default.
    var verifyDaily: Int?
    /// Yes to an agent asking only whether to commit finished work. Optional
    /// so an older daemon, which doesn't send it, still decodes.
    var replyCommit: Bool?
    /// Yes to an agent asking only whether to install a finished build on the
    /// user's own phone or Mac.
    var replyInstall: Bool?

    var answersCommit: Bool {
        get { replyCommit ?? false }
        set { replyCommit = newValue }
    }

    var answersInstall: Bool {
        get { replyInstall ?? false }
        set { replyInstall = newValue }
    }
}

/// Several finished agents being shipped together.
struct ShipRun: Codable, Sendable, Hashable, Identifiable {
    var id: String
    /// "running" or "done".
    var state: String
    var items: [ShipItem]
}

struct ShipItem: Codable, Sendable, Hashable, Identifiable {
    var sessionId: String
    var name: String
    /// "waiting", "working", "shipped", "skipped" or "failed".
    var state: String
    var note: String?
    var url: String?

    var id: String { sessionId }
}

/// Work lined up for tonight.
struct QueueItem: Codable, Sendable, Hashable, Identifiable {
    var id = ""
    var agent: String
    var folder: String
    var task: String
    /// "waiting", "running", "done" or "failed".
    var state = ""
    var problem: String?
    var createdAt: Int64 = 0
}

/// A goal given to Agentman, as a team of agents.
struct Mission: Codable, Sendable, Hashable, Identifiable {
    struct Task: Codable, Sendable, Hashable, Identifiable {
        var id: String
        var title: String
        var agent: String
        /// "planned", "running", "done" or "failed".
        var state: String
        var sessionId: String?
        var dependsOn: [String]?
        var problem: String?
    }

    var id: String
    var goal: String
    /// "proposed", "running", "done" or "dismissed".
    var state: String
    var tasks: [Task]
    var createdAt: Int64

    var finished: Int { tasks.filter { $0.state == "done" }.count }
    var waiting: Int { tasks.filter { $0.state == "planned" }.count }
    var progress: String {
        waiting > 0 ? "\(finished) of \(tasks.count) done, \(waiting) waiting" : "\(finished) of \(tasks.count) done"
    }
}

/// What Agentman found checking an agent's latest work.
struct Verification: Codable, Sendable, Hashable, Identifiable {
    var sessionId: String
    /// "checking", "verified", "passed", "concerns", "failed" or "none".
    var state: String
    var summary: String?
    var issues: [String]?
    var command: String?
    var output: String?
    var sentBack: Bool?
    var updatedAt: Int64

    var id: String { sessionId }
}

struct ManagerSettings: Codable, Sendable, Hashable {
    var chatModel: String
    var briefModel: String
    var effort: String
    var briefs: Bool
    /// Agentman answers low-risk requests itself.
    var autoApprove: Bool
    /// Which low-risk kinds it answers; nil means all of them.
    var approve: ApproveKinds?
    /// The user's own rules, checked first; an "ask" rule wins over all.
    var rules: [PermissionRule]?
    /// What Agentman does by itself beyond approving; all off to begin with.
    var autopilot: Autopilot?
    /// How much Agentman does by itself in a folder; nil keeps what's stored.
    var trust: [FolderTrust]?
    var style: String
    var instructions: String
    /// Whether Agentman has an active subscription or API key so it can run.
    var keySet: Bool
    /// The chat model's engine, "anthropic" or "gemini", and each engine's
    /// key. Read only; absent from a daemon before Gemini.
    var provider: String?
    var anthropicKeySet: Bool?
    var geminiKeySet: Bool?
    /// Selected subscription: "" (auto), "claude", "codex", "agy", "gemini", or "api_key".
    var subscription: String?
    /// The subscription currently powering Agentman, or nil when using an API key. Read only.
    var activeSubscription: String?
    /// Local subscriptions available on this Mac. Read only.
    var subscriptions: [SubscriptionOption]?

    /// The settings the user edits, without what the daemon reports, so a
    /// key saved meanwhile is not taken for an unsaved change.
    var editable: ManagerSettings {
        var copy = self
        copy.keySet = false
        copy.provider = nil
        copy.anthropicKeySet = nil
        copy.geminiKeySet = nil
        copy.activeSubscription = nil
        copy.subscriptions = nil
        return copy
    }

    /// The engine a model runs on.
    static func provider(of model: String) -> String {
        model.hasPrefix("gemini-") ? "gemini" : "anthropic"
    }
}

/// One local CLI subscription that can run Agentman without an API key.
struct SubscriptionOption: Codable, Sendable, Hashable, Identifiable {
    var id: String
    var name: String
    var available: Bool
}

/// The kinds of low-risk request Agentman may answer by itself.
struct ApproveKinds: Codable, Sendable, Hashable {
    var reads: Bool
    var edits: Bool
    var commands: Bool
    var `continue`: Bool

    static let all = ApproveKinds(reads: true, edits: true, commands: true, continue: true)
}

/// One of the user's permission rules.
struct PermissionRule: Codable, Sendable, Hashable {
    /// "allow" or "ask".
    var action: String
    /// "command", "edit", "read", "network" or "any".
    var kind: String
    /// The command, path or URL, with * for anything and ? for one character.
    var pattern: String
    /// Only for agents working in this folder; nil for every agent.
    var folder: String?
}

/// What Agentman would do with one request.
struct PermissionCheck: Codable, Sendable, Hashable {
    var auto: Bool
    var summary: String
    var reason: String?
}

struct ManagerStatus: Codable, Sendable, Hashable {
    /// "idle", "thinking", "needs_key" or "error".
    var state: String
    var error: String?
    var keySet: Bool
    var activeSubscription: String?
}

/// Agentman's living summary of one agent.
struct Brief: Codable, Sendable, Hashable, Identifiable {
    var sessionId: String
    var name: String
    var summary: String
    var goal: String?
    var done: [String]?
    var now: String?
    var blocked: String?
    var needsYou: String?
    var files: [String]?
    var notable: Bool?
    var updatedAt: Int64

    var id: String { sessionId }
}

// MARK: - Domain

enum SessionState: String, Codable, Sendable {
    case busy
    case idle
    case waitingInput = "waiting_input"
    case ended
    case unknown

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = SessionState(rawValue: raw) ?? .unknown
    }

    /// Needs you first, then working, then idle: the order the board reads in.
    var rank: Int {
        switch self {
        case .waitingInput: 0
        case .busy: 1
        case .idle: 2
        case .ended, .unknown: 3
        }
    }
}

struct Session: Codable, Sendable, Identifiable, Hashable {
    var id: String
    var kind: String
    /// The agent's own id for the conversation. One running in a pane can be
    /// listed under the pane; ended, it is listed under this.
    var nativeId: String?
    /// What it is called: the user's name for it when they gave one.
    var name: String
    /// The agent's own name, when the user renamed it.
    var originalName: String?
    /// The user asked to hear from this agent itself, even while Agentman
    /// speaks for the agents.
    var alerts: Bool?
    var cwd: String
    var state: SessionState
    /// How the daemon can deliver a message: "tmux", "api", "hook" or "none".
    var inject: String?
    var startedAt: Int64?
    var lastActivityAt: Int64?
    var model: String?
    var mode: String?
    /// The modes and models it can be switched to, in the agent's own names.
    var modes: [String]?
    var models: [String]?
    /// What a model switch touches: "session" alone, or the "default" for
    /// new sessions too, which is confirmed first. Absent: no switching.
    var modelScope: String?
    /// How many documents the agent wrote for the user, and how many of
    /// them wait for their review.
    var artifacts: Int?
    var artifactsToReview: Int?
    /// The dev servers it is running.
    var servers: [Server]?
    var contextPercent: Int?
    var question: Question?
    var queued: [String]?
    /// The conversation this one took over in the same terminal: Claude's
    /// /clear starts a new one there, and /resume switches to another. A
    /// thread showing that one follows to this.
    var previous: String?
    /// Where it can be moved: "terminal" for one Agentman runs itself (Kiro
    /// over ACP) into a terminal (Open in Terminal), "agentman" for one in a
    /// pane Agentman started back into Agentman (Take Over). Only between
    /// turns.
    var handoff: String?
    /// The folder's logo (its favicon, logo.png or icon.png), relative to
    /// cwd, shown in place of its initials. Absent when it has none.
    var folderIcon: String?
    /// Set while the agent is out of usage: its last turn ended at its
    /// plan's limit and the reset it named hasn't come.
    var limit: AgentLimit?
    /// Parent session ID when this session branched from another (side chat,
    /// fork, or cross-provider handoff).
    var parentSessionId: String?
    /// How this session relates to `parentSessionId`: "side", "fork", or "handoff".
    var relation: String?
    /// Set when an in-place cross-provider handoff moved this thread onto
    /// another active session so lists keep one row per thread.
    var supersededBy: String?
    /// It was open when the Mac or Agentman stopped, and a message carries
    /// it on. Set by the app, from the daemon's library.
    var paused: Bool?

    static func == (lhs: Session, rhs: Session) -> Bool {
        lhs.id == rhs.id && lhs.state == rhs.state && lhs.name == rhs.name &&
            lhs.cwd == rhs.cwd &&
            lhs.lastActivityAt == rhs.lastActivityAt && lhs.question?.id == rhs.question?.id &&
            lhs.model == rhs.model && lhs.queued == rhs.queued && lhs.mode == rhs.mode &&
            lhs.modes == rhs.modes && lhs.models == rhs.models && lhs.originalName == rhs.originalName &&
            lhs.artifacts == rhs.artifacts && lhs.artifactsToReview == rhs.artifactsToReview &&
            lhs.servers == rhs.servers && lhs.folderIcon == rhs.folderIcon &&
            lhs.inject == rhs.inject && lhs.handoff == rhs.handoff && lhs.limit == rhs.limit &&
            lhs.parentSessionId == rhs.parentSessionId && lhs.relation == rhs.relation &&
            lhs.supersededBy == rhs.supersededBy && lhs.paused == rhs.paused
    }

    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Every field the same, those == leaves out included: for a view that
    /// is not drawn again while its session hasn't changed at all.
    func identical(to other: Session) -> Bool {
        self == other && kind == other.kind && alerts == other.alerts && cwd == other.cwd && inject == other.inject
            && startedAt == other.startedAt && modelScope == other.modelScope && contextPercent == other.contextPercent
            && question == other.question && previous == other.previous
            && parentSessionId == other.parentSessionId && relation == other.relation
            && supersededBy == other.supersededBy
    }

    /// The conversation's own id, the same in any window and after it ends.
    var conversation: String {
        guard let nativeId, !nativeId.isEmpty else { return id }
        return "\(kind):\(nativeId)"
    }

    var isPaused: Bool { paused == true }
    var isSideChat: Bool { relation == "side" }
    var isFork: Bool { relation == "fork" }
    var isHandoff: Bool { relation == "handoff" }
    var isSuperseded: Bool { supersededBy?.isEmpty == false }
    /// Hidden from top-level thread lists (sidebar, board, today, command palette).
    var isHiddenFromLists: Bool { isSideChat || isSuperseded }

    /// The same in every field but when it last did something and how full
    /// its context is, which change as it works and which a conversation
    /// doesn't show.
    func identical(besidesActivityTo other: Session) -> Bool {
        var mine = self, theirs = other
        mine.lastActivityAt = nil
        theirs.lastActivityAt = nil
        mine.contextPercent = nil
        theirs.contextPercent = nil
        return mine.identical(to: theirs)
    }

    /// Whether this app can send to it. A session the daemon cannot reach
    /// shows its conversation, read-only.
    var canReceive: Bool { inject != nil && inject != "none" }

    var lastActivity: Date? {
        lastActivityAt.map { Date(timeIntervalSince1970: TimeInterval($0) / 1000) }
    }
}

struct Question: Codable, Sendable, Hashable {
    var id: String?
    var prompt: String
    var title: String?
    var detail: String?
    var options: [QuestionOption]
    var multiple: Bool?
    var custom: Bool?
    /// What macOS itself will ask if this is agreed to.
    var notice: String?
    /// The questions of a form that asks several, in order, and the one on
    /// screen, from 1; one past the last is the form's review. moveQuestion
    /// goes to another.
    var steps: [QuestionStep]?
    var step: Int?
    /// The form has a review after its last question, as Claude's does;
    /// Antigravity's submits from its last.
    var reviewStep: Bool?
    /// A question the agent asked, which closeQuestion closes unanswered;
    /// the agent then waits for a message.
    var closable: Bool?

    /// A form of several questions, with the one on screen known.
    var isForm: Bool { (steps?.count ?? 0) > 1 && (step ?? 0) > 0 }
    /// The form's review of its answers, the step past its last question.
    var isReview: Bool { isForm && reviewStep == true && step == (steps?.count ?? 0) + 1 }
    /// The furthest step a form moves to: its review, or its last question.
    var lastStep: Int { (steps?.count ?? 0) + (reviewStep == true ? 1 : 0) }
    /// The form names its questions briefly enough to list them all, as
    /// Claude's headers do; Antigravity names each by the whole question.
    var namesSteps: Bool { steps?.allSatisfy { !$0.title.isEmpty && $0.title.count <= 24 } ?? false }
}

/// One question of a form that asks several.
struct QuestionStep: Codable, Sendable, Hashable {
    var title: String
    var answered: Bool?
}

struct QuestionOption: Codable, Sendable, Hashable, Identifiable {
    var key: String
    var label: String
    var description: String?
    var selected: Bool?
    var checked: Bool?
    /// The option takes a note, like "No, and tell Claude what to do".
    var withText: Bool?

    var id: String { key }
}

enum Role: String, Codable, Sendable {
    case user, assistant, tool, system
}

/// An agent's plan running out: its own line for it, and when it said its
/// usage comes back.
struct AgentLimit: Codable, Sendable, Hashable {
    /// "You've hit your session limit · resets 5:20pm (Europe/Dublin)".
    var text: String
    /// When it resets, in Unix milliseconds; absent when the agent didn't say.
    var resetsAt: Int64?
    var at: Int64

    var resets: Date? {
        guard let resetsAt, resetsAt > 0 else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(resetsAt) / 1000)
    }

    /// "Out of usage until 7:19 PM", or "until Thu 11 PM" when that is
    /// another day; "Out of usage" when the agent named no time.
    var label: String {
        guard let resets else { return "Out of usage" }
        return "Out of usage until " + Self.when(resets)
    }

    static func when(_ date: Date, now: Date = .now) -> String {
        let calendar = Calendar.current
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                              to: calendar.startOfDay(for: date)).day, days < 7 {
            return date.formatted(.dateTime.weekday(.abbreviated)) + " " + time
        }
        return date.formatted(.dateTime.month(.abbreviated).day()) + " " + time
    }
}

struct ToolCall: Codable, Sendable, Hashable {
    var name: String
    var summary: String?
    /// "running", "ok" or "error".
    var status: String?
    /// What the step did, in plain words ("Ran the Go tests"); summary is
    /// the raw command or path behind it.
    var title: String? = nil
}

struct Message: Codable, Sendable, Identifiable, Hashable {
    var id: String
    var sessionId: String
    var role: Role
    var ts: Int64
    var text: String?
    var tool: ToolCall?
    /// Pictures attached to a user's message, as paths: from how the agent
    /// recorded it, never from its words.
    var images: [String]?
    var isSidechain: Bool?
    /// What a system row is about: "limit", "error", or "handoff".
    var notice: String?
    /// Provider switch metadata for an inline "handoff" timeline divider.
    var handoff: HandoffNotice?

    var date: Date { Date(timeIntervalSince1970: TimeInterval(ts) / 1000) }
}

/// Provider metadata for an inline mid-thread switch divider.
struct HandoffNotice: Codable, Sendable, Hashable {
    var fromKind: String
    var toKind: String
    var toModel: String?
    var mode: String?
}

struct Page: Codable, Sendable {
    var sessionId: String
    var messages: [Message]
    var nextCursor: String?
    var hasMore: Bool
}

/// The agentman running on this Mac, and whether a newer one is out.
struct DaemonInfo: Codable, Sendable, Hashable {
    var version: String
    /// What the app can rely on the daemon for (internal/protocol.APILevel):
    /// it goes up by one whenever the app comes to need something older
    /// daemons lack. Missing, and so 0, from a daemon older than the field.
    var apiLevel: Int?
    /// How the daemon's am was installed: "managed" (the copy this app put
    /// at ~/.agentman/bin/am), "app" (inside an app), "homebrew", "npm" or
    /// "download"; nil from a daemon older than the field.
    var install: String?
    var latest: String?
    var behind: Int?
    var upgrade: String?
    /// Agentman is on, and speaks for the agents.
    var agentman: Bool?
}
