import AppKit
import Foundation
import Observation

/// What the main window shows.
enum SidebarItem: Hashable {
    case manager
    case newAgent
    case usage
    /// Settings, a page in the window as Usage is.
    case settings
    case agent(String)
}

/// Everything the app knows about the agents on this Mac, kept current from
/// the daemon's events.
@MainActor
@Observable
final class AgentsStore {
    private(set) var status: DaemonClient.Status = .connecting
    private(set) var sessions: [Session] = []
    /// Whether the daemon has listed its sessions yet: until then, an empty
    /// list says nothing about which agents are running.
    private(set) var sessionsLoaded = false
    /// The projects and sessions the daemon keeps through restarts; nil from
    /// a daemon that keeps none. See SavedSessions.
    var library: SavedLibrary?
    /// The sessions in it that aren't running.
    private(set) var resting = RestingSessions()
    private(set) var daemonInfo: DaemonInfo?
    /// The phones and tablets that have reached this Mac; nil until the
    /// daemon has said.
    var devices: [Device]?
    /// The relay this Mac reaches its phones through; nil until asked.
    var relay: RelayInfo?
    /// Set to open the Devices page straight into connecting one.
    var pairingRequested = false
    /// A Settings page to open, from a link the main window didn't get
    /// itself, such as a notification's: the main window opens it.
    var settingsRequested: String?
    private(set) var messages: [String: [Message]] = [:]
    private(set) var hasMore: [String: Bool] = [:]
    private(set) var loadingOlder: Set<String> = []
    /// The last thing that went wrong sending to or answering an agent.
    var actionError: [String: String] = [:]
    /// Messages the daemon queued for an agent it cannot type into: they
    /// reach it when its current turn ends. Shown until the agent's own copy
    /// of them arrives in its conversation.
    private(set) var queued: [String: [QueuedMessage]] = [:]
    var search = ""
    /// What the conversations said that matches `search`, for the sidebar:
    /// the daemon's answer to the text as it was a moment ago.
    var messageHits: MessageSearchResults?
    /// Conversations that ended, opened from a search, so they can show.
    var foundSessions: [String: Session] = [:]
    /// What ran in a project's folders and isn't running now, newest first,
    /// by project: the sidebar's Earlier, read when shown.
    var earlierByProject: [String: [Session]] = [:]
    /// The project the sidebar shows alone, with what ran there before
    /// under its agents; nil shows every project's agents at work.
    var projectFilter: ProjectFilter?
    /// A message to scroll to once its conversation shows, from a search.
    var jump: ThreadJump?
    /// The status the sidebar shows, when it is filtered to one.
    var stateFilter: SessionState?
    /// The folder the sidebar shows, with its subfolders, when filtered.
    var folderFilter: String? {
        didSet { if folderFilter != oldValue { Task { await loadPastSessions() } } }
    }
    /// Sessions recorded in the folder filtered to, running ones included.
    var pastSessions: [Session] = []

    /// The ones of them that have ended: those not running now.
    var earlierHere: [Session] {
        let running = Set(sessions.map(\.id))
        return pastSessions.filter { !running.contains($0.id) }
    }
    /// Folders agents have run in, newest first.
    var folders: [Folder] = []
    var selection: SidebarItem? = .manager {
        didSet { selectionChanged(from: oldValue) }
    }

    /// The conversation with Agentman, on the same connection.
    let manager: ManagerStore
    /// Agentman's notifications and the Dock badge.
    let notifier = Notifier()
    /// Whether the app is in front, so news can be shown rather than
    /// notified.
    private(set) var appActive = true
    /// What happened while the user was away, for the summary on their
    /// return.
    let away = AwayLog()
    /// An image open full window, over everything.
    var lightbox: Lightbox?
    /// The session being renamed in the sidebar, if one is.
    var renaming: String?
    /// What the New Agent page opens on, when something sends the user there
    /// to start one in a particular place.
    var newAgentPreset: NewAgentPreset?
    /// Words for the New task box, from a search: "New task: “…”".
    var newTaskWords: String?
    /// The command palette, over the main window.
    var showPalette = false
    /// The folder of the editor the palette is open over; nil over the main
    /// window.
    var paletteEditor: String?
    /// Last-fetched usage summaries by day range and plan limits, shared
    /// between UsageView and the editor's UsagePopover so reopening renders
    /// immediately while refreshing in the background.
    var cachedUsage: [Int: Usage] = [:]
    var cachedLimits: Limits?
    @ObservationIgnored var persistUsageCache = false
    @ObservationIgnored var usageCacheWrite: Task<Void, Never>?

    /// Unsent messages, by session, kept across launches. Kept outside
    /// Observation: views read it once on appear, and updating it on every
    /// keystroke shouldn't wake observers.
    /// Words a task's message box starts with, by session, taken once.
    var composerPrefill: [String: String] = [:]
    @ObservationIgnored private(set) var drafts: [String: String] = (UserDefaults.standard.dictionary(forKey: "drafts") as? [String: String]) ?? [:]
    @ObservationIgnored private var draftWrite: Task<Void, Never>?

    /// Keeps a session's unsent message, or forgets it once empty.
    func saveDraft(_ text: String, for sessionId: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { drafts[sessionId] = nil } else { drafts[sessionId] = text }
        // A bounded few: drafts for sessions long gone are let go.
        if drafts.count > 50 {
            let live = Set(sessions.map(\.id))
            drafts = drafts.filter { live.contains($0.key) }
        }
        // Written once typing pauses, and at quit: a write wakes every view
        // that keeps a setting, and at each key that redrew the panels
        // beside the box.
        draftWrite?.cancel()
        draftWrite = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            self?.writeDrafts()
        }
    }

    func writeDrafts() {
        UserDefaults.standard.set(drafts, forKey: "drafts")
    }

    /// Agentman's titles for runs of tool calls, by the run's first and last
    /// call: each run's its own, so a title arriving redraws that run alone.
    /// One dictionary every run read redrew them all at each title, and a
    /// run scrolled into view asks for its title.
    @ObservationIgnored private var toolTitles: [String: ToolRunTitle] = [:]
    /// Runs whose title has been asked for and not answered yet, and when a
    /// run's asking last failed: asked again a minute later, not at every
    /// scroll past it.
    @ObservationIgnored private var titling: Set<String> = []
    @ObservationIgnored private var titleFailed: [String: Date] = [:]
    /// Each conversation's rows, made again only when its messages change:
    /// not at every redraw while it scrolls.
    @ObservationIgnored private var itemCache: [String: (messages: [Message], items: [ThreadItem])] = [:]

    let client: DaemonClient
    private var cursors: [String: String] = [:]
    /// The agents whose threads are showing, in the main window or an
    /// editor's panel: each one subscribed to once, however many show it.
    private var following: [String: Int] = [:]
    /// What the editors' agent panels show: agents by id, and Agentman.
    private var inPanels: [String: Int] = [:]
    private static let agentmanPanel = "agentman"
    private var started = false

    /// Keeping am serve right for this app: setting it up on first launch,
    /// and again when it is missing or too old.
    let setup: DaemonSetup
    /// The other way round: the app updating to match an am serve newer
    /// than itself.
    let catchUp: AppCatchUp
    /// The first run's screens, and the things to try after.
    let onboarding = Onboarding()

    init(client: DaemonClient = DaemonClient(), setup: DaemonSetup? = nil, catchUp: AppCatchUp? = nil) {
        self.client = client
        self.setup = setup ?? DaemonSetup()
        self.catchUp = catchUp ?? AppCatchUp()
        manager = ManagerStore(client: client)
        manager.onNews = { [weak self] entry in self?.news(entry) }
        manager.onCardClosed = { [weak self] card in
            self?.notifier.withdraw(card)
            self?.refreshBadge()
        }
        notifier.onOpen = { [weak self] url in self?.open(url) }
    }

    var socketPath: String { client.socketPath }

    func start() {
        guard !started else { return }
        started = true
        persistUsageCache = !AgentmanApp.underTests
        loadUsageAndLimitsCache()
        appActive = NSApplication.shared.isActive
        notifier.start()
        let center = NotificationCenter.default
        center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeDrafts() }
        }
        Task {
            for await _ in center.notifications(named: NSApplication.didBecomeActiveNotification) {
                appActive = true
                cameBack()
                seeManagerIfShown()
                tellOnScreen()
            }
        }
        Task {
            for await _ in center.notifications(named: NSApplication.didResignActiveNotification) {
                appActive = false
                away.left()
                tellOnScreen()
            }
        }
        // The screen locked, or the Mac asleep, is away too, with the app in
        // front or not; unlocked with the app in front is back.
        let distributed = DistributedNotificationCenter.default()
        Task {
            for await _ in distributed.notifications(named: Notification.Name("com.apple.screenIsLocked")) { away.left() }
        }
        Task {
            for await _ in distributed.notifications(named: Notification.Name("com.apple.screenIsUnlocked")) {
                if NSApplication.shared.isActive { cameBack() }
            }
        }
        Task {
            for await _ in NSWorkspace.shared.notificationCenter.notifications(named: NSWorkspace.willSleepNotification) { away.left() }
        }
        // For screenshots and tests: the summary since some minutes ago.
        if let minutes = ProcessInfo.processInfo.environment["AGENTMAN_AWAY"].flatMap(Double.init) {
            Task {
                try? await Task.sleep(for: .seconds(4))
                showAway(since: Date().addingTimeInterval(-minutes * 60))
            }
        }
        ProjectPrefs.shared.attach(client)
        client.start()
        Task { for await status in client.statuses { statusChanged(status) } }
        Task { for await event in client.events { apply(event) } }
    }

    // MARK: - Reading

    func session(_ id: String) -> Session? {
        sessions.first { $0.id == id } ?? resting.session(id) ?? pastSessions.first { $0.id == id } ?? foundSessions[id]
    }

    /// Reads the library against the sessions running now.
    func settleResting() {
        let now = RestingSessions.make(library, running: sessions)
        if now != resting { resting = now }
        if sessions.contains(where: now.has) { sessions.removeAll(where: now.has) }
    }

    /// Asks for the sessions running now, all of them.
    func relist() {
        Task {
            if let event = try? await client.request(DaemonRequest(.listSessions)) { apply(event) }
        }
    }

    /// The conversation that took over from this one in its terminal (/clear,
    /// /resume) or via an in-place cross-provider handoff.
    func successor(of id: String) -> String? {
        if let superseded = session(id)?.supersededBy, !superseded.isEmpty,
           sessions.contains(where: { $0.id == superseded }) {
            return superseded
        }
        return sessions.first { $0.previous == id }?.id
    }

    /// The open agent's page stays when the agent ends, however it ended:
    /// quit in its terminal (Ctrl-C, /exit), crashed, or ended from the
    /// phone, as when it is ended here (see end). It reads as ended, to be
    /// resumed; a live agent under the same id, once it is back, comes first.
    private func keepEndedPage(before: [Session]) {
        guard case .agent(let id) = selection,
              !sessions.contains(where: { $0.id == id }),
              !pastSessions.contains(where: { $0.id == id }),
              let was = before.first(where: { $0.id == id }), was.state != .ended else { return }
        let ended = Self.ended(was)
        foundSessions[id] = ended
        foundSessions[ended.id] = ended
        // It quit, so it can be resumed, unless it was ended here from its
        // page and still runs in the terminal it was opened in: then it only
        // left the list, which end() said, and that stands.
        if !stillRunning.contains(id) { stillRunning.remove(ended.id) }
    }

    /// The window follows a conversation that went on as another.
    private func followTakeovers() {
        if case .agent(let id) = selection, let next = successor(of: id) {
            selection = .agent(next)
        }
    }

    var needsYou: [Session] { sessions.filter { !$0.isHiddenFromLists && $0.state == .waitingInput } }
    var working: [Session] { sessions.filter { !$0.isHiddenFromLists && $0.state == .busy } }
    var idle: [Session] { sessions.filter { !$0.isHiddenFromLists && $0.state == .idle } }

    /// The sidebar's agents in sections: pinned, active, working, archived.
    /// See SidebarSections. Search and the filters apply first.
    var sidebar: SidebarSections {
        let query = search.trimmingCharacters(in: .whitespaces)
        let shown = sessions.filter { session in
            (query.isEmpty || session.name.localizedCaseInsensitiveContains(query) || session.cwd.localizedCaseInsensitiveContains(query)
                || (branches[session.cwd]?.localizedCaseInsensitiveContains(query) ?? false))
                && Self.inFolder(session.cwd, folderFilter)
                && (stateFilter == nil || Self.filterState(session) == stateFilter)
        }
        return SidebarSections.make(shown, choices: sidebarChoices)
    }

    /// What the user chose for the sidebar: pins, and agents archived or
    /// brought back by hand. Kept across launches.
    private(set) var sidebarChoices = AgentsStore.loadSidebarChoices() {
        didSet { saveSidebarChoices() }
    }

    func pin(_ id: String) {
        sidebarChoices.pinned.removeAll { $0 == id }
        sidebarChoices.pinned.append(id)
        // A pinned agent is live work again.
        sidebarChoices.archived[id] = nil
        sidebarChoices.unarchived[id] = Date()
        ProjectPrefs.shared.tell("pin", agent: id)
    }

    func unpin(_ id: String) {
        sidebarChoices.pinned.removeAll { $0 == id }
        ProjectPrefs.shared.tell("unpin", agent: id)
    }

    /// Done with: out of the active list, its pin with it. The conversation
    /// stays, and comes back if the agent works or asks again.
    func archive(_ id: String) {
        sidebarChoices.pinned.removeAll { $0 == id }
        sidebarChoices.unarchived[id] = nil
        sidebarChoices.archived[id] = Date()
        ProjectPrefs.shared.tell("archive", agent: id)
    }

    /// Back to active work, and kept there until it next does something.
    func unarchive(_ id: String) {
        sidebarChoices.archived[id] = nil
        sidebarChoices.unarchived[id] = Date()
        ProjectPrefs.shared.tell("unarchive", agent: id)
    }

    func isPinned(_ id: String) -> Bool { sidebarChoices.pinned.contains(id) }

    /// The agents pinned and archived as the daemon keeps them for every
    /// app: what was chosen on a phone shows here too.
    func adoptChoices(_ prefs: Prefs) {
        let dates = { (times: [String: Int64]?) in (times ?? [:]).mapValues { Date(timeIntervalSince1970: Double($0) / 1000) } }
        let next = SidebarSections.Choices(pinned: prefs.pinned ?? [], archived: dates(prefs.archived), unarchived: dates(prefs.unarchived))
        if next != sidebarChoices { sidebarChoices = next }
    }

    // MARK: - The Board

    /// Whether Agentman's conversation is open beside the Board.
    var boardChatOpen = false {
        didSet {
            guard boardChatOpen != oldValue else { return }
            if boardChatOpen { onboarding.metAgentman = true }
            seeManagerIfShown()
        }
    }

    /// The sidebar, brought out over the Board for now; it goes again with
    /// the next visit.
    var boardShowsSidebar = false

    /// The agents taken off the Board by hand, until they next need the
    /// user. Kept across launches.
    private(set) var boardHidden = Set(UserDefaults.standard.stringArray(forKey: "boardHidden") ?? []) {
        didSet { UserDefaults.standard.set(boardHidden.sorted(), forKey: "boardHidden") }
    }

    /// An agent's git row to act as soon as it shows, for "Commit & push" on
    /// a card.
    var gitActionRequest: String?

    /// The session being asked about ending.
    var confirmEnd: String?

    /// An agent's documents to open as soon as its page shows, for "Review
    /// document" on a card.
    var documentsRequest: String?

    /// Each agent's git button on the Board, while it works and for a
    /// moment after: here because a card can leave the screen meanwhile.
    var boardGitRuns: [String: BoardGitRun] = [:]

    /// The agent whose changes the Board's commit modal is open on.
    var boardCommitSession: String?

    /// Counts commits and pushes made from that modal, so the agent's card
    /// reads its branch again.
    var boardGitChanged: [String: Int] = [:]

    /// Passages of what an agent said, waiting to go with the next message
    /// to it, by session; ReplyQuotes.agentman holds Agentman's own.
    var replyQuotes: [String: [ReplyQuote]] = [:]

    /// Active side chat shown in the right panel, keyed by parent session ID.
    var activeSideChat: [String: String] = [:]

    /// Prefilled text/quote waiting for a parent thread's side chat composer.
    var pendingSideChatDraft: [String: String] = [:]

    /// Question currently being launched into a new side chat, keyed by parent session ID.
    var startingSideChat: [String: String] = [:]

    /// Staged in-place cross-provider switch per session: picked directly in
    /// the composer's provider/model menu and executed lazily on the next send.
    var pendingProviderSwitch: [String: PendingProviderSwitch] = [:]

    /// Incremented whenever an external command (sidebar menu / command palette)
    /// stages a provider switch so the open thread focuses its composer.
    var composerFocusTick = 0

    /// Stages (or clears) a lazy in-place provider switch for `sessionId`.
    func stageProviderSwitch(for sessionId: String, to kind: String?, model: String? = nil) {
        guard let kind, let current = session(sessionId), kind != current.kind else {
            pendingProviderSwitch.removeValue(forKey: sessionId)
            return
        }
        pendingProviderSwitch[sessionId] = PendingProviderSwitch(kind: kind, model: model)
        composerFocusTick += 1
    }

    /// Transfers local pin/panel UI state when an in-place handoff moves a
    /// canonical thread onto a new active session ID.
    func transferThreadUIState(from oldId: String, to newId: String) {
        guard oldId != newId else { return }
        if let idx = sidebarChoices.pinned.firstIndex(of: oldId) {
            sidebarChoices.pinned[idx] = newId
            ProjectPrefs.shared.tell("pin", agent: newId)
            ProjectPrefs.shared.tell("unpin", agent: oldId)
            saveSidebarChoices()
        }
        if let side = activeSideChat.removeValue(forKey: oldId) {
            activeSideChat[newId] = side
        }
        if let url = pendingPreviewURL.removeValue(forKey: oldId) {
            pendingPreviewURL[newId] = url
        }
    }

    /// Pre-loads the newest stitched page for `sessionId` so switching
    /// selection after an in-place handoff renders without a blank flash.
    func prefetchFirstPage(of sessionId: String) async {
        var request = DaemonRequest(.fetchMessages, sessionId: sessionId)
        request.limit = 40
        if let page = try? await client.request(request).page {
            merge(page.messages, into: sessionId)
            cursors[sessionId] = page.nextCursor
            hasMore[sessionId] = page.hasMore
        }
    }

    /// Shows a pending handoff turn immediately beneath the switch divider
    /// until the newly launched provider writes its USER_INPUT to disk.
    func enqueueOptimistic(_ message: QueuedMessage, for sessionId: String) {
        queued[sessionId, default: []].append(message)
    }

    /// Attachments pushed into a session's composer from outside the thread
    /// (e.g., built-in preview browser screenshots or restored prompt stashes).
    var pendingAttachments: [String: [Attachment]] = [:]

    /// URL requested to open in a session's built-in preview browser tab.
    var pendingPreviewURL: [String: URL] = [:]

    /// The Board's columns, for the folder the sidebar is filtered to.
    var board: BoardSections {
        BoardSections.make(spaceSessions, choices: sidebarChoices, hidden: boardHidden, waiting: flagged, folder: folderFilter, matching: boardSearch?.ids)
    }

    /// The agents in the space the user is in: every one in every space.
    var spaceSessions: [Session] {
        let prefs = ProjectPrefs.shared
        guard !prefs.currentSpace.isEmpty else { return sessions }
        return sessions.filter { prefs.inSpace(ProjectGroups.project(of: $0.cwd).id) }
    }

    /// Whether an agent in this folder keeps quiet: it is outside the space
    /// the user is in.
    private func quietSpace(_ cwd: String?) -> Bool {
        guard let cwd else { return false }
        return ProjectPrefs.shared.quiet(ProjectGroups.project(of: cwd).id)
    }

    /// The agents Agentman has an open question about.
    var flagged: Set<String> {
        Set(manager.openCards.filter { $0.kind == "question" || $0.kind == "needs_you" }.map(\.sessionId))
    }

    /// Today's agents: asking, ready to review, working, finished today.
    var today: TodayAgents {
        TodayAgents.make(spaceSessions, archived: { isArchived($0) }, waiting: flagged, news: { SeenAgents.shared.hasNews($0) })
    }

    /// Whether the Board is the page showing: it is Agentman's.
    var showingBoard: Bool { selection == .manager || selection == nil }

    /// The Board, with the conversation with Agentman open beside it.
    func openAgentmanChat() {
        selection = .manager
        boardChatOpen = true
    }

    func hideFromBoard(_ id: String) { boardHidden.insert(id) }
    func showOnBoard(_ id: String) { boardHidden.remove(id) }
    func showAllOnBoard() { boardHidden = [] }

    /// A hidden agent that needs the user is back for good, not only while
    /// it waits.
    private func bringBackHiddenAgents() {
        guard !boardHidden.isEmpty else { return }
        let back = sessions.filter { boardHidden.contains($0.id) && Self.filterState($0) == .waitingInput }.map(\.id)
        if !back.isEmpty { boardHidden.subtract(back) }
    }

    func isArchived(_ session: Session) -> Bool {
        SidebarSections.isArchived(session, choices: sidebarChoices, now: .now)
    }

    private static let choicesKey = "sidebarChoices"

    private static func loadSidebarChoices() -> SidebarSections.Choices {
        let saved = UserDefaults.standard.dictionary(forKey: choicesKey) ?? [:]
        func dates(_ key: String) -> [String: Date] {
            ((saved[key] as? [String: Double]) ?? [:]).mapValues { Date(timeIntervalSince1970: $0) }
        }
        return SidebarSections.Choices(pinned: saved["pinned"] as? [String] ?? [], archived: dates("archived"), unarchived: dates("unarchived"))
    }

    private func saveSidebarChoices() {
        // A bounded few: choices for agents long gone are let go.
        let live = Set(sessions.map(\.id))
        func trim(_ dates: [String: Date]) -> [String: Double] {
            let kept = dates.count > 200 ? dates.filter { live.contains($0.key) } : dates
            return kept.mapValues(\.timeIntervalSince1970)
        }
        UserDefaults.standard.set([
            "pinned": sidebarChoices.pinned,
            "archived": trim(sidebarChoices.archived),
            "unarchived": trim(sidebarChoices.unarchived),
        ], forKey: Self.choicesKey)
    }

    /// The branch checked out in each folder an agent works in, as T3 Code
    /// shows it under a thread's title. Read every few seconds while the
    /// sidebar shows; folders that aren't repositories have none.
    private(set) var branches: [String: String] = [:]
    /// Each folder's HEAD file, as its branch was last read from it.
    @ObservationIgnored private var heads: [String: GitHead] = [:]

    func readBranches() async {
        let folders = Set(sessions.filter { $0.state != .ended }.map(\.cwd))
        var read: [String: String] = [:]
        for folder in folders {
            if let branch = await branch(in: folder) { read[folder] = branch }
        }
        heads = heads.filter { folders.contains($0.key) }
        if read != branches { branches = read }
    }

    /// A folder's branch: from git the first time, and again only once its
    /// HEAD file has changed, which it does when the branch does; otherwise
    /// as last read. Asking git every few seconds was a process for each
    /// folder each time, with nothing changed.
    private func branch(in folder: String) async -> String? {
        if let head = heads[folder], let stamp = head.stamp, stamp == GitHead.stamp(head.file) { return head.branch }
        let url = URL(fileURLWithPath: folder)
        var file = heads[folder]?.file
        if file.flatMap(GitHead.stamp) == nil {
            // .git/HEAD, or the main repository's for a worktree. A folder
            // that isn't in a repository is asked again next time.
            guard let path = await Git.run(["rev-parse", "--git-path", "HEAD"], in: url)?
                .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
                heads[folder] = nil
                return nil
            }
            file = path.hasPrefix("/") ? path : url.appendingPathComponent(path).path
        }
        guard let file else { return nil }
        // Stamped before reading, so a change while it is read is read again.
        let stamp = GitHead.stamp(file)
        var branch = (try? String(contentsOfFile: file, encoding: .utf8)).flatMap(GitHead.branch(in:))
        if branch == nil {
            // Empty on a detached HEAD; a new repository's branch, before
            // its first commit, is named all the same.
            branch = await Git.run(["branch", "--show-current"], in: url)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let named = branch?.isEmpty == false ? branch : nil
        heads[folder] = GitHead(file: file, stamp: stamp, branch: named)
        return named
    }

    /// Opens what an agentman:// link names: agentman://agent/<session id>,
    /// or agentman://home (and agentman://home/conversation, as notifications
    /// about a reply or a card have it) for Agentman itself.
    func open(_ url: URL) {
        guard url.scheme == "agentman" else { return }
        switch url.host() {
        case "settings":
            settingsRequested = url.path().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        case "agent":
            let id = url.path().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            if let id = id.removingPercentEncoding, !id.isEmpty {
                selection = .agent(id)
            }
        case "new":
            selection = .newAgent
        case "usage":
            selection = .usage
        case "home":
            if url.path().contains("conversation") {
                openAgentmanChat()
            } else {
                selection = .manager
            }
        default:
            break
        }
    }

    // MARK: - Acting

    /// Sends a message to an agent. Returns whether the daemon took it.
    @discardableResult
    func send(_ text: String, images: [InlineImage] = [], references: [MentionRef] = [], to sessionId: String) async -> Bool {
        var request = DaemonRequest(.sendMessage, sessionId: sessionId)
        request.text = text
        request.images = images.isEmpty ? nil : images
        request.references = references.isEmpty ? nil : references
        request.clientId = "mac-send-\(UUID().uuidString)"
        let status = await performWithStatus(request, for: sessionId)
        if status == .queued {
            queued[sessionId, default: []].append(QueuedMessage(words: text, images: images.count, after: messages[sessionId]?.last?.id))
        }
        return status != .failed
    }


    /// Answers the question an agent is showing, with an option, a note, or both.
    @discardableResult
    func answer(_ sessionId: String, question: Question, optionKey: String?, text: String? = nil) async -> Bool {
        var request = DaemonRequest(.answerQuestion, sessionId: sessionId)
        request.questionId = question.id
        request.optionKey = optionKey
        request.answerText = text?.isEmpty == false ? text : nil
        request.clientId = "mac-answer-\(UUID().uuidString)"
        return await perform(request, for: sessionId)
    }

    /// Goes to another question of the form an agent shows, without
    /// answering the one on screen: step from 1, one past the last for the
    /// form's review.
    @discardableResult
    func moveQuestion(_ sessionId: String, question: Question, to step: Int) async -> Bool {
        var request = DaemonRequest(.moveQuestion, sessionId: sessionId)
        request.questionId = question.id
        request.step = step
        request.clientId = "mac-move-\(UUID().uuidString)"
        return await perform(request, for: sessionId)
    }

    /// Closes a question the agent asked without answering it, as Esc does
    /// in its terminal: the agent waits for a message instead.
    @discardableResult
    func closeQuestion(_ sessionId: String, question: Question) async -> Bool {
        var request = DaemonRequest(.closeQuestion, sessionId: sessionId)
        request.questionId = question.id
        request.clientId = "mac-close-\(UUID().uuidString)"
        return await perform(request, for: sessionId)
    }

    /// Answers a question however the reply was given.
    @discardableResult
    func answer(_ sessionId: String, question: Question, reply: QuestionReply) async -> Bool {
        if let keys = reply.optionKeys, !keys.isEmpty {
            return await answerMultiple(sessionId, question: question, keys: keys)
        }
        return await answer(sessionId, question: question, optionKey: reply.optionKey, text: reply.text)
    }

    /// Answers a multiple-choice question with every option that is ticked.
    @discardableResult
    func answerMultiple(_ sessionId: String, question: Question, keys: [String]) async -> Bool {
        var request = DaemonRequest(.answerQuestion, sessionId: sessionId)
        request.questionId = question.id
        request.optionKeys = keys
        request.clientId = "mac-answer-\(UUID().uuidString)"
        return await perform(request, for: sessionId)
    }

    /// When each agent last did something, apart from its session, for the
    /// panels that refresh as it works: each reads its agent's here, and the
    /// conversation around them is not drawn again for a session that
    /// changed in nothing else, as a working agent's does every second.
    @ObservationIgnored private var activities: [String: AgentActivity] = [:]
    @ObservationIgnored private var lastActivities: [String: Int64] = [:]

    func activity(_ sessionId: String) -> AgentActivity {
        if let known = activities[sessionId] { return known }
        let made = AgentActivity(lastActivities[sessionId])
        activities[sessionId] = made
        return made
    }

    /// A run of tool calls' title, which its row alone observes.
    func toolTitle(_ calls: [Message]) -> ToolRunTitle {
        let key = Self.toolRunKey(calls)
        if let title = toolTitles[key] { return title }
        let title = ToolRunTitle()
        toolTitles[key] = title
        return title
    }

    /// Asks Agentman for a plain line saying what a finished run of tool
    /// calls did and why, once per run.
    func titleTools(_ calls: [Message], said: String) async {
        guard calls.count > 1, let first = calls.first else { return }
        let key = Self.toolRunKey(calls)
        let title = toolTitle(calls)
        guard title.text == nil, !titling.contains(key) else { return }
        if let failed = titleFailed[key], Date().timeIntervalSince(failed) < 60 { return }
        titling.insert(key)
        defer { titling.remove(key) }
        var request = DaemonRequest(.toolsTitle, sessionId: first.sessionId)
        request.text = said
        request.steps = calls.compactMap(\.tool)
        if let reply = try? await client.request(request), reply.type == "tools_title",
           let line = reply.preview, !line.isEmpty {
            title.text = line
            titleFailed[key] = nil
        } else {
            titleFailed[key] = Date()
        }
    }

    /// A conversation's rows, from its messages.
    func threadItems(_ sessionId: String) -> [ThreadItem] {
        let messages = self.messages[sessionId] ?? []
        // Equal at once while the messages are the very same array.
        if let cached = itemCache[sessionId], cached.messages == messages { return cached.items }
        let items = ThreadItem.items(from: messages)
        itemCache[sessionId] = (messages, items)
        return items
    }

    nonisolated static func toolRunKey(_ calls: [Message]) -> String {
        "\(calls.first?.id ?? "")|\(calls.last?.id ?? "")|\(calls.count)"
    }

    // MARK: - Folders, filters and starting agents

    /// How many agents need the user, are working, and are idle.
    var stateCounts: (needsYou: Int, working: Int, idle: Int) {
        var counts = (needsYou: 0, working: 0, idle: 0)
        for session in sessions where !session.isHiddenFromLists && Self.inFolder(session.cwd, folderFilter) {
            switch Self.filterState(session) {
            case .waitingInput: counts.needsYou += 1
            case .busy: counts.working += 1
            default: counts.idle += 1
            }
        }
        return counts
    }

    /// A session's status as the filters count it: waiting on the user
    /// whenever a question is up.
    nonisolated static func filterState(_ session: Session) -> SessionState {
        if session.question != nil || session.state == .waitingInput { return .waitingInput }
        return session.state == .busy ? .busy : .idle
    }

    nonisolated static func inFolder(_ cwd: String, _ folder: String?) -> Bool {
        guard let folder else { return true }
        return cwd == folder || cwd.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// Where the folders the user chose are kept, and how a folder is found
    /// on disk: a test's own.
    @ObservationIgnored var folderDefaults: UserDefaults = .standard
    @ObservationIgnored var folderExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }

    /// The folders the filter offers, the one filtered to among them.
    var folderChoices: [String] {
        FolderChoices.make(folders: folders, chosen: FolderChoices.chosen(folderDefaults), selected: folderFilter, exists: folderExists)
    }

    /// Shows a folder the user picked, any folder at all, and keeps it among
    /// the filter's choices.
    func chooseFolder(_ path: String) {
        FolderChoices.remember(path, folderDefaults)
        folderFilter = path
    }

    /// The New Agent page, set to start in a folder when given one.
    func newAgent(in folder: String?) {
        if let folder { newAgentPreset = NewAgentPreset(folder: folder) }
        selection = .newAgent
    }

    func loadFolders() async {
        if let reply = try? await client.request(DaemonRequest(.listFolders)), let folders = reply.folders {
            self.folders = folders.sorted { ($0.lastActivityAt ?? 0) > ($1.lastActivityAt ?? 0) }
        }
    }

    /// The ended sessions in the folder filtered to, read-only until resumed.
    func loadPastSessions() async {
        guard let folder = folderFilter else {
            pastSessions = []
            return
        }
        var request = DaemonRequest(.directorySessions)
        request.path = folder
        guard let reply = try? await client.request(request), reply.type != "error" else {
            pastSessions = []
            return
        }
        pastSessions = (reply.sessions ?? [])
            .sorted { ($0.lastActivityAt ?? 0) > ($1.lastActivityAt ?? 0) }
    }

    /// Starts an agent in a folder in the user's home, with a first message
    /// if there is one, and opens it once it shows. Returns the problem, if
    /// any.
    func startAgent(kind: String, folder: String, message: String, references: [MentionRef] = []) async -> String? {
        let home = NSHomeDirectory()
        guard folder == home || folder.hasPrefix(home + "/") else {
            return "Choose a folder inside your home folder."
        }
        var request = DaemonRequest(.startSession)
        request.kind = kind
        request.path = String(folder.dropFirst(home.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        request.text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        request.references = references.isEmpty ? nil : references
        request.clientId = "mac-start-\(UUID().uuidString)"
        do {
            let reply = try await client.request(request)
            guard reply.type != "error", let id = reply.sessionId else {
                return (reply.error ?? "Couldn't start the agent.").replacingOccurrences(of: "^daemon: ", with: "", options: .regularExpression)
            }
            await open(started: id)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Opens a session that has just started, once the daemon lists it.
    func open(started id: String) async {
        for _ in 0..<40 where sessions.first(where: { $0.id == id }) == nil {
            try? await Task.sleep(for: .milliseconds(250))
        }
        folderFilter = nil
        stateFilter = nil
        selection = .agent(id)
    }

    /// Reopens an ended session where it can be typed into. Returns the
    /// problem, if any.
    func resume(_ sessionId: String) async -> String? {
        var request = DaemonRequest(.resumeSession, sessionId: sessionId)
        request.clientId = "mac-resume-\(UUID().uuidString)"
        do {
            let reply = try await client.request(request)
            guard reply.type != "error", let id = reply.sessionId else {
                return (reply.error ?? "Couldn't resume the session.").replacingOccurrences(of: "^daemon: ", with: "", options: .regularExpression)
            }
            await open(started: id)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Closes the pane a session runs in. Its conversation is kept, and it
    /// can be resumed. Returns the problem, if any.
    // MARK: - Voice

    /// What a recording says, written out by Celery through the daemon. The
    /// recording goes in slices the relay would carry from a phone too.
    func transcribe(_ wav: Data) async -> Result<String, VoiceProblem> {
        let encoded = wav.base64EncodedString()
        let size = 96_000
        let parts = max(1, (encoded.count + size - 1) / size)
        let id = UUID().uuidString
        var start = encoded.startIndex
        for part in 0..<parts {
            let end = encoded.index(start, offsetBy: size, limitedBy: encoded.endIndex) ?? encoded.endIndex
            var request = DaemonRequest(.transcribe)
            request.voice = VoiceClip(id: id, part: part, parts: parts, mime: "audio/wav", data: String(encoded[start..<end]))
            start = end
            do {
                // The last part waits for Celery.
                let reply = try await client.request(request, timeout: part == parts - 1 ? 150 : 20)
                if reply.type == "error" {
                    return .failure(VoiceProblem(message: Self.daemonMessage(reply.error ?? "Couldn't transcribe audio.")))
                }
                if let transcript = reply.transcript, transcript.done {
                    return .success(transcript.text ?? "")
                }
            } catch {
                return .failure(VoiceProblem(message: error.localizedDescription))
            }
        }
        return .failure(VoiceProblem(message: "Transcription failed. Try again."))
    }

    /// Agentman's Celery account, or nil when the daemon can't say.
    func voiceAccount(_ type: RequestType = .voiceAccount, _ step: VoiceSignIn? = nil) async -> Result<VoiceAccount, VoiceProblem> {
        var request = DaemonRequest(type)
        request.voiceSignIn = step
        do {
            let reply = try await client.request(request, timeout: 40)
            if let account = reply.voiceAccount { return .success(account) }
            return .failure(VoiceProblem(message: Self.daemonMessage(reply.error ?? "Couldn't reach Celery.")))
        } catch {
            return .failure(VoiceProblem(message: error.localizedDescription))
        }
    }

    private static func daemonMessage(_ text: String) -> String {
        text.replacingOccurrences(of: "^daemon: ", with: "", options: .regularExpression)
    }

    /// How to show an agent's live terminal, or why it can't be.
    func terminal(for sessionId: String) async -> Result<SessionTerminal, TerminalProblem> {
        do {
            let reply = try await client.request(DaemonRequest(.sessionTerminal, sessionId: sessionId))
            if let terminal = reply.terminal { return .success(terminal) }
            let problem = reply.error ?? "Couldn't open the agent's terminal."
            return .failure(TerminalProblem(message: problem.replacingOccurrences(of: "^daemon: ", with: "", options: .regularExpression)))
        } catch {
            return .failure(TerminalProblem(message: error.localizedDescription))
        }
    }

    /// A session's "/" menu: what the agent would offer at its own prompt.
    func commands(for sessionId: String) async -> Result<[SlashCommand], TerminalProblem> {
        do {
            let reply = try await client.request(DaemonRequest(.listCommands, sessionId: sessionId))
            if let commands = reply.commands { return .success(commands) }
            return .failure(TerminalProblem(message: Self.plainProblem(reply.error, or: "Couldn't load commands.")))
        } catch {
            return .failure(TerminalProblem(message: error.localizedDescription))
        }
    }

    /// Runs a panel command (/usage, /status) in the agent's terminal and
    /// answers with what the panel showed. /usage takes a few seconds to
    /// settle.
    func commandPanel(_ name: String, in sessionId: String) async -> Result<CommandPanel, TerminalProblem> {
        var request = DaemonRequest(.commandPanel, sessionId: sessionId)
        request.text = "/" + name
        do {
            let reply = try await client.request(request, timeout: 40)
            if let panel = reply.panel { return .success(panel) }
            return .failure(TerminalProblem(message: Self.plainProblem(reply.error, or: "Couldn't read command output.")))
        } catch {
            return .failure(TerminalProblem(message: error.localizedDescription))
        }
    }

    /// Has the daemon keep a file for an agent to read, under a name it can
    /// be given by, and answers with where: for a file whose own path can't
    /// follow an "@" as one word.
    func keepFile(_ url: URL, for sessionId: String) async -> Result<String, TerminalProblem> {
        guard let data = try? Data(contentsOf: url) else {
            return .failure(TerminalProblem(message: "Couldn't read \(url.lastPathComponent)."))
        }
        let base64 = data.base64EncodedString()
        let size = 96_000
        let parts = max(1, (base64.count + size - 1) / size)
        let id = "mac-" + UUID().uuidString.prefix(8)
        let characters = Array(base64.utf8)
        for part in 0..<parts {
            let slice = characters[min(part * size, characters.count)..<min((part + 1) * size, characters.count)]
            var request = DaemonRequest(.attachFile, sessionId: sessionId)
            request.file = FilePart(id: String(id), part: part, parts: parts, name: url.lastPathComponent,
                                    data: String(decoding: slice, as: UTF8.self))
            do {
                let reply = try await client.request(request, timeout: 60)
                if let attached = reply.attached {
                    if attached.done, let path = attached.path { return .success(path) }
                } else {
                    return .failure(TerminalProblem(message: Self.plainProblem(reply.error, or: "Couldn't send \(url.lastPathComponent).")))
                }
            } catch {
                return .failure(TerminalProblem(message: error.localizedDescription))
            }
        }
        return .failure(TerminalProblem(message: "Couldn't send \(url.lastPathComponent) to the daemon."))
    }

    /// The daemon's words without the package that raised them.
    static func plainProblem(_ error: String?, or fallback: String) -> String {
        guard let error, !error.isEmpty else { return fallback }
        return error.replacingOccurrences(of: "^(daemon|source|tmux): ", with: "", options: .regularExpression)
    }

    /// Ended from their page, but still running in a terminal the user
    /// opened: ending only took them off the list, so they can't be resumed.
    var stillRunning: Set<String> = []

    /// A session as it reads once ended: under the conversation's own id,
    /// as the daemon lists an ended one, with nothing to answer or send.
    nonisolated static func ended(_ session: Session) -> Session {
        var ended = session
        if let native = session.nativeId, !native.isEmpty { ended.id = "\(session.kind):\(native)" }
        ended.state = .ended
        ended.inject = "none"
        ended.question = nil
        ended.queued = nil
        return ended
    }

    func end(_ sessionId: String) async -> String? {
        do {
            let reply = try await client.request(DaemonRequest(.endSession, sessionId: sessionId))
            if reply.type == "error" {
                return (reply.error ?? "Couldn't end the session.").replacingOccurrences(of: "^daemon: ", with: "", options: .regularExpression)
            }
            PreviewBrowserRegistry.shared.remove(for: sessionId)
            // Its page stays, read-only, to be resumed from there.
            if selection == .agent(sessionId), let session = session(sessionId) {
                let ended = Self.ended(session)
                foundSessions[ended.id] = ended
                if reply.closed == true { stillRunning.remove(ended.id) } else { stillRunning.insert(ended.id) }
                selection = .agent(ended.id)
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Moves a session to the other side of its handoff: into a pane of its
    /// own, or from Agentman's pane back into Agentman, on the same
    /// conversation. Returns the problem, if any.
    func handoff(_ sessionId: String) async -> String? {
        do {
            let reply = try await client.request(DaemonRequest(.handoffSession, sessionId: sessionId))
            if reply.type == "error" {
                return Self.plainProblem(reply.error, or: "Couldn't move the session.")
            }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Switches a session's mode or model to one it offers. Returns the
    /// problem, if any, in words about the switch.
    func switchSession(_ sessionId: String, model: Bool, to value: String) async -> String? {
        var request = DaemonRequest(model ? .setModel : .setMode, sessionId: sessionId)
        request.text = value
        request.clientId = "mac-switch-\(UUID().uuidString)"
        let kind = model ? "model" : "mode"
        let label = model ? SessionLabels.model(value) : SessionLabels.mode(value)
        do {
            let reply = try await client.request(request)
            if reply.type == "error" || reply.status == .failed {
                let reason = (reply.error ?? "").replacingOccurrences(of: "^(daemon|source): ", with: "", options: .regularExpression)
                return "Couldn't switch the \(kind) to \(label)\(reason.isEmpty ? "." : ": " + reason)"
            }
            return nil
        } catch {
            return "Couldn't switch the \(kind) to \(label): \(error.localizedDescription)"
        }
    }

    /// Gives a session a name of the user's, or its own back when name is
    /// empty. Returns the problem, if any. Every app hears the new name.
    @discardableResult
    /// Whether an agent notifies for itself, rather than through Agentman.
    private func speaks(_ sessionId: String, as session: Session? = nil) -> Bool {
        let session = session ?? self.session(sessionId)
        return NotificationPolicy.agentSpeaks(agentmanOn: manager.on, asked: session?.alerts == true)
    }

    /// Turns an agent's own notifications on or off, on every device:
    /// while Agentman is on, only the agents asked for speak for themselves.
    func setAlerts(_ sessionId: String, _ on: Bool) async -> String? {
        var request = DaemonRequest(.setAgentAlerts, sessionId: sessionId)
        request.alerts = on
        do {
            let reply = try await client.request(request)
            if reply.type == "error" { return reply.error ?? "Couldn't update setting." }
            apply(reply)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func rename(_ sessionId: String, to name: String) async -> String? {
        var request = DaemonRequest(.renameSession, sessionId: sessionId)
        request.text = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let reply = try await client.request(request)
            if reply.type == "error" { return reply.error ?? "Couldn't rename session." }
            apply(reply)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    /// Has the agent read the messages it is holding now, rather than when
    /// its current step ends: Ctrl-X Ctrl-S in Claude Code. Sends the whole
    /// queue, as the keys do.
    @discardableResult
    func sendQueuedNow(_ sessionId: String) async -> Bool {
        var request = DaemonRequest(.sendQueued, sessionId: sessionId)
        request.clientId = "mac-send-now-\(UUID().uuidString)"
        return await perform(request, for: sessionId)
    }

    func interrupt(_ sessionId: String) {
        client.send(DaemonRequest(.interrupt, sessionId: sessionId))
    }

    func loadOlder(_ sessionId: String) async {
        guard hasMore[sessionId] == true, let cursor = cursors[sessionId],
              !loadingOlder.contains(sessionId) else { return }
        loadingOlder.insert(sessionId)
        defer { loadingOlder.remove(sessionId) }
        var request = DaemonRequest(.fetchMessages, sessionId: sessionId)
        request.before = cursor
        request.limit = 40
        guard let page = try? await client.request(request).page else { return }
        merge(page.messages, into: sessionId)
        cursors[sessionId] = page.nextCursor
        hasMore[sessionId] = page.hasMore
    }

    /// What the user said to an agent in its thread as loaded, newest first,
    /// with the messages waiting to reach it before them, and where the
    /// thread's older pages start: where ↑ in its box begins.
    func loadedPrompts(_ sessionId: String) -> PromptHistory.Prompts {
        let said = (messages[sessionId] ?? []).filter(PromptHistory.isPrompt).compactMap { $0.text.flatMap(PromptHistory.words) }
        let waiting = (queued[sessionId] ?? []).map(\.words).compactMap(PromptHistory.words)
        return PromptHistory.Prompts(prompts: (said + waiting).reversed(), cursor: cursors[sessionId], hasMore: hasMore[sessionId] == true)
    }

    /// What the user said to an agent before a cursor, newest first, read
    /// by the daemon a page of prompts at a time; nil from a daemon that
    /// can't say.
    func olderPrompts(_ sessionId: String, before cursor: String) async -> PromptHistory.Prompts? {
        var request = DaemonRequest(.fetchPrompts, sessionId: sessionId)
        request.before = cursor
        request.limit = 20
        guard let page = try? await client.request(request).page else { return nil }
        return PromptHistory.Prompts(prompts: page.messages.filter(PromptHistory.isPrompt).compactMap { $0.text.flatMap(PromptHistory.words) }.reversed(),
                                     cursor: page.nextCursor, hasMore: page.hasMore)
    }

    // MARK: - Daemon events

    /// Internal rather than private so tests can say how the connection is.
    func statusChanged(_ status: DaemonClient.Status) {
        self.status = status
        setup.connectionChanged(status)
        guard status == .connected else { return }
        Task {
            // First what isn't running, so a restart's paused sessions are
            // there as the running ones arrive. A daemon from before it kept
            // them answers with an error.
            if let saved = try? await client.request(DaemonRequest(.library)).library {
                adopt(saved)
            } else if library != nil {
                library = nil
                settleResting()
            }
            if let event = try? await client.request(DaemonRequest(.listSessions)) {
                apply(event)
            }
            // Projects' names and pictures, as the daemon keeps them for
            // the phones too.
            if let prefs = await ProjectPrefs.shared.connected(choices: sidebarChoices) { adoptChoices(prefs) }
            await manager.reload()
            seeManagerIfShown()
            refreshBadge()
            // A reconnect starts the daemon's side afresh: follow again,
            // and say again what is on screen.
            for id in following.keys {
                follow(id)
            }
            tellOnScreen(again: true)
        }
    }

    /// Internal rather than private so tests can feed it events.
    func apply(_ event: DaemonEvent) {
        if event.type.hasPrefix("manager_") {
            manager.apply(event)
            return
        }
        switch event.type {
        case "sessions":
            let before = sessions
            sessions = (event.sessions ?? []).sorted(by: Self.boardOrder)
            settleResting()
            lastActivities.removeAll(keepingCapacity: true)
            for session in sessions {
                if let at = session.lastActivityAt { lastActivities[session.id] = at }
                activities[session.id]?.update(session.lastActivityAt)
                if case .agent(session.id) = selection, session.state == .idle {
                    SeenAgents.shared.mark(session)
                }
            }
            if !sessionsLoaded { sessionsLoaded = true }
            if let info = event.daemon {
                daemonInfo = info
                catchUp.daemonReported(info)
            }
            // A daemon too old to say anything of itself is level 0.
            setup.daemonReported(event.daemon ?? DaemonInfo(version: ""))
            followTakeovers()
            keepEndedPage(before: before)
            bringBackHiddenAgents()
        case "turn_complete":
            if let id = event.sessionId { away.record(.finished(event.preview), sessionId: id) }
            guard let id = event.sessionId, !looking(at: id), speaks(id), !quietSpace(self.session(id)?.cwd),
                  NotificationPolicy.allows(.finished, folder: self.session(id)?.cwd) else { return }
            let name = self.session(id)?.name ?? event.sessionName ?? "An agent"
            notifier.agent(title: "\(name) finished", body: event.preview ?? "Finished its turn.",
                           sessionId: id, id: "finished-\(id)-\(Date().timeIntervalSince1970)")
        case "session_update":
            guard let session = event.session else { return }
            if let index = sessions.firstIndex(where: { $0.id == session.id }) {
                // Waiting on the user now, and not before: say so, unless
                // Agentman speaks for it with a card.
                let before = sessions[index]
                if session.question != nil, before.question?.id != session.question?.id {
                    away.record(.needsYou(session.question?.title), sessionId: session.id)
                }
                if session.question != nil, before.question?.id != session.question?.id,
                   speaks(session.id, as: session), !looking(at: session.id), !quietSpace(session.cwd),
                   NotificationPolicy.allows(.needsYou, folder: session.cwd) {
                    notifier.agent(title: "\(session.name) needs you", body: session.question?.title ?? "Waiting for your input.",
                                   sessionId: session.id, id: "needs-\(session.id)-\(session.question?.id ?? "")")
                }
                sessions[index] = session
            } else {
                sessions.append(session)
            }
            sessions.sort(by: Self.boardOrder)
            if library != nil { settleResting() }
            if let at = session.lastActivityAt { lastActivities[session.id] = at } else { lastActivities.removeValue(forKey: session.id) }
            activities[session.id]?.update(session.lastActivityAt)
            // What the open agent finishes while on screen is seen as it lands,
            // without rewriting UserDefaults on every busy activity tick.
            if case .agent(session.id) = selection, session.state == .idle {
                SeenAgents.shared.mark(session)
            }
            followTakeovers()
            bringBackHiddenAgents()
        case "session_gone":
            let before = sessions
            sessions.removeAll { $0.id == event.sessionId }
            keepEndedPage(before: before)
        case "devices":
            devices = event.devices ?? []
        case "prefs":
            // Changed here or on a phone.
            // Pins and archives too: chosen on a phone, they show here.
            if let prefs = event.prefs {
                ProjectPrefs.shared.apply(prefs)
                adoptChoices(prefs)
            }
        case "library":
            if let saved = event.library { adopt(saved) }
        case "device_paired":
            if let device = event.device { notifier.devicePaired(DeviceLabel.name(device)) }
        case "messages":
            if let id = event.sessionId, let new = event.messages {
                merge(new, into: id)
            }
        default:
            break
        }
    }

    private func perform(_ request: DaemonRequest, for sessionId: String) async -> Bool {
        await performWithStatus(request, for: sessionId) != .failed
    }

    /// Sends an action and says how far it got: delivered, queued for the
    /// agent's next turn end, or failed, with the reason kept for display.
    private func performWithStatus(_ request: DaemonRequest, for sessionId: String) async -> SendStatus {
        actionError[sessionId] = nil
        do {
            let reply = try await client.request(request)
            if reply.type == "error" || reply.status == .failed {
                actionError[sessionId] = reply.error ?? "The agent rejected that answer."
                return .failed
            }
            return reply.status ?? .delivered
        } catch {
            actionError[sessionId] = error.localizedDescription
            return .failed
        }
    }

    // MARK: - Following one agent

    // MARK: - Agentman's news

    /// Whether the user is looking at the conversation with Agentman.
    var viewingManager: Bool { ((showingBoard && boardChatOpen) || inPanels[Self.agentmanPanel] != nil) && appActive }

    /// Whether the Board is in front, whose cards say what an agent's news
    /// would.
    private var viewingBoard: Bool { showingBoard && appActive }

    /// News from Agentman: seen at once if the user is looking, a
    /// notification if not.
    private func news(_ entry: ManagerEntry) {
        if viewingManager {
            manager.markRead()
        } else if let id = entry.sessionId, looking(at: id) {
            // About the agent in front of the user: nothing to tell.
        } else if let id = entry.sessionId, quietSpace(session(id)?.cwd) {
            // About an agent in another space: kept for when they look.
        } else if viewingBoard, entry.role != "assistant" {
            // On a card already. Only Agentman's own reply isn't.
            manager.markReadExceptReplies()
        } else if appActive, Self.toasts(entry) {
            showToast(entry)
        } else {
            let agent = entry.sessionId.flatMap { session($0) }
            notifier.announce(entry, agentName: agent?.name, folder: agent?.cwd)
        }
        refreshBadge()
    }

    // MARK: - Toasts

    /// One piece of Agentman's news in the window's corner; see
    /// AgentmanToasts. Its ID is the entry's.
    struct Toast: Identifiable, Equatable {
        let id: String
        let sessionId: String?
        let card: Bool
    }

    /// Newest last, two at most: more covered the conversation. The rest
    /// still wait in Agentman's chat, and its row in the sidebar counts them.
    private(set) var toasts: [Toast] = []
    static let maxToasts = 2

    /// What becomes a toast while the app is in front: an agent waiting on
    /// the user, its news, word from it, and Agentman's reply. A note or a
    /// key Agentman asks about stays a notification.
    nonisolated static func toasts(_ entry: ManagerEntry) -> Bool {
        if let card = entry.card {
            return card.isOpen && (card.kind == "question" || card.kind == "needs_you")
        }
        return entry.role == "brief" || entry.role == "agent" || entry.role == "assistant"
    }

    func showToast(_ entry: ManagerEntry) {
        toasts.removeAll { $0.id == entry.id }
        toasts.append(Toast(id: entry.id, sessionId: entry.sessionId, card: entry.card != nil))
        if toasts.count > Self.maxToasts {
            // News goes before a card that still waits on the user.
            if let index = toasts.firstIndex(where: { !$0.card }) {
                toasts.remove(at: index)
            } else {
                toasts.removeFirst()
            }
        }
    }

    func dismissToast(_ id: String) {
        toasts.removeAll { $0.id == id }
    }

    private func seeManagerIfShown() {
        guard viewingManager else {
            if viewingBoard {
                // The cards show what the agents' toasts said.
                toasts.removeAll { $0.sessionId != nil }
                manager.markReadExceptReplies()
                refreshBadge()
            }
            return
        }
        // Agentman's conversation shows all of it.
        toasts.removeAll()
        manager.markRead()
        notifier.clearAll()
        refreshBadge()
    }

    private func refreshBadge() {
        notifier.setBadge(manager.unread.count)
    }

    private func selectionChanged(from old: SidebarItem?) {
        guard old != selection else { return }
        if case .agent = old {
            gitActionRequest = nil
            documentsRequest = nil
        }
        boardShowsSidebar = false
        seeManagerIfShown()
        tellOnScreen()
        // Opened, an agent's own thread says what its toasts did.
        if case .agent(let id) = selection {
            toasts.removeAll { $0.sessionId == id }
        }
        if case .agent(let id) = old {
            unwatch(id)
        }
        if case .agent(let id) = selection {
            watch(id)
        }
        // What was on screen has been seen: the agent left, and the one
        // opened (the sidebar's tick goes).
        for item in [old, selection] {
            if case .agent(let id) = item, let session = session(id) {
                SeenAgents.shared.mark(session)
            }
        }
    }

    /// Starts following an agent's conversation live, the first time any
    /// view shows it.
    func watch(_ sessionId: String) {
        following[sessionId, default: 0] += 1
        if following[sessionId] == 1 { follow(sessionId) }
    }

    /// Stops following it once no view shows it any more.
    func unwatch(_ sessionId: String) {
        guard let count = following[sessionId] else { return }
        if count > 1 {
            following[sessionId] = count - 1
        } else {
            following[sessionId] = nil
            client.send(DaemonRequest(.unsubscribe, sessionId: sessionId))
        }
    }

    /// An editor's agent panel shows an agent's thread, or Agentman with
    /// nil: what it shows counts as looked at, as in the main window.
    func showInPanel(_ sessionId: String?) {
        let key = sessionId ?? Self.agentmanPanel
        inPanels[key, default: 0] += 1
        if let sessionId { watch(sessionId) } else { seeManagerIfShown() }
        tellOnScreen()
    }

    func hideFromPanel(_ sessionId: String?) {
        let key = sessionId ?? Self.agentmanPanel
        if let count = inPanels[key] { inPanels[key] = count > 1 ? count - 1 : nil }
        if let sessionId { unwatch(sessionId) }
        tellOnScreen()
    }

    private func follow(_ sessionId: String) {
        client.send(DaemonRequest(.subscribe, sessionId: sessionId))
        // Followed again after a reconnect, the thread already shows what came
        // before it: the newest page has to reach back to that, or what came
        // in between would be missing until it was scrolled to.
        let since = messages[sessionId]?.map(\.ts).max()
        Task {
            guard var page = await firstPage(of: sessionId) else { return }
            merge(page.messages, into: sessionId)
            var pages = 1
            while let since, Self.needsAnotherPage(page.messages, hasMore: page.hasMore, since: since, pages: pages),
                  let cursor = page.nextCursor {
                var older = DaemonRequest(.fetchMessages, sessionId: sessionId)
                older.before = cursor
                older.limit = 40
                guard let next = try? await client.request(older).page else { break }
                merge(next.messages, into: sessionId)
                page = next
                pages += 1
            }
            cursors[sessionId] = page.nextCursor
            hasMore[sessionId] = page.hasMore
        }
    }

    /// The newest page of a conversation being opened. Tried again if it
    /// fails: given up on, the chat stayed empty until it was left and opened
    /// again, the only other thing that asked.
    private func firstPage(of sessionId: String) async -> Page? {
        var request = DaemonRequest(.fetchMessages, sessionId: sessionId)
        request.limit = 40
        let waits: [Duration?] = Self.firstPageRetries + [nil]
        for wait in waits {
            // Left again meanwhile: nothing is waiting for it.
            guard following[sessionId] != nil else { return nil }
            if let page = try? await client.request(request).page { return page }
            if let wait { try? await Task.sleep(for: wait) }
        }
        return nil
    }

    /// How long to wait before asking again for a conversation's first page.
    nonisolated static let firstPageRetries: [Duration] = [.milliseconds(300), .milliseconds(800), .seconds(2)]

    /// Pages a catch-up reads at most: a long absence stops there, and the
    /// rest is still there to scroll to. As the phone's (mobile/lib/catchup.ts).
    nonisolated static let catchUpPages = 4

    /// Whether a catch-up needs the page before this one: its oldest message
    /// is still newer than the newest that was on screen, so the two do not
    /// meet yet.
    nonisolated static func needsAnotherPage(_ page: [Message], hasMore: Bool, since: Int64, pages: Int) -> Bool {
        guard hasMore, pages < catchUpPages, let oldest = page.map(\.ts).min() else { return false }
        return oldest > since
    }

    /// Adds messages to an agent's conversation, once each, in time order.
    private func merge(_ new: [Message], into sessionId: String) {
        let hadNone = (messages[sessionId] ?? []).isEmpty
        let (current, added) = Self.merged(messages[sessionId] ?? [], with: new)
        messages[sessionId] = current
        // A queued message that has reached the agent shows as its own.
        if var waiting = queued[sessionId], !waiting.isEmpty {
            // Only a message placed after the last one the thread had when it
            // was sent: older pages come through here too, scrolling up, and
            // land before it. By place, not time: Cursor's ts is the chat's
            // start and a row number.
            let place = Dictionary(current.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { first, _ in first })
            // Sent before the thread had loaded: the copy comes after the
            // newest message from before it was sent, by the clock, which
            // the first page may already hold. (Where ts isn't the clock, as
            // in Cursor's, that is the first page's newest.)
            if hadNone, !current.isEmpty {
                for i in waiting.indices where waiting[i].after == nil {
                    waiting[i].after = current.last(where: { $0.ts < waiting[i].sent - 2_000 })?.id ?? QueuedMessage.beforeAll
                }
            }
            func boundary(_ queued: QueuedMessage) -> Int? {
                guard let after = queued.after else { return nil }
                return after == QueuedMessage.beforeAll ? -1 : place[after]
            }
            for message in added {
                guard let at = place[message.id] else { continue }
                if let index = waiting.firstIndex(where: { queued in
                    queued.isCopy(message) && (boundary(queued).map { at > $0 } ?? false)
                }) {
                    waiting.remove(at: index)
                }
            }
            queued[sessionId] = waiting
        }
    }

    // MARK: - Away

    /// Back at the Mac: the summary of what happened, when it was long
    /// enough and the user wants one.
    private func cameBack() {
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "awaySummary") as? Bool ?? true else {
            away.reset()
            return
        }
        let minutes = defaults.object(forKey: "awayMinutes") as? Double ?? 15
        away.returned(minimum: minutes * 60, sessions: sessions, briefs: manager.briefs, entries: manager.entries)
    }

    /// The summary since a time, on request.
    func showAway(since: Date) {
        away.show(since: since, sessions: sessions, briefs: manager.briefs, entries: manager.entries)
    }

    // MARK: - Helpers

    /// Whether the user is looking at that agent's thread right now.
    private func looking(at sessionId: String) -> Bool {
        appActive && (selection == .agent(sessionId) || inPanels[sessionId] != nil)
    }

    // MARK: - What is on screen

    /// The agents whose threads are in front of the user: the one selected
    /// and those in editors' panels, while the app is in front.
    var onScreen: [String] {
        guard appActive else { return [] }
        var shown = Set(inPanels.keys.filter { $0 != Self.agentmanPanel })
        if case .agent(let id) = selection { shown.insert(id) }
        return shown.sorted()
    }

    /// This app, to the daemon, for as long as it runs.
    private let viewerId = "mac-" + UUID().uuidString
    private var toldOnScreen: [String] = []
    private var onScreenRenewal: Task<Void, Never>?

    /// Tells Agentman what is on screen when it changes, so an agent the
    /// user is looking at gets no card and no push. Agentman forgets after
    /// two minutes unless told again, so it is said again every minute while
    /// anything is shown.
    func tellOnScreen(again: Bool = false) {
        let shown = onScreen
        guard again || shown != toldOnScreen else { return }
        toldOnScreen = shown
        var request = DaemonRequest(.managerViewing)
        request.clientId = viewerId
        request.viewing = shown
        client.send(request)
        onScreenRenewal?.cancel()
        onScreenRenewal = nil
        guard !shown.isEmpty else { return }
        onScreenRenewal = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { return }
                self?.tellOnScreen(again: true)
            }
        }
    }


    /// Whether a message is a withdrawn streaming preview: an assistant row
    /// with no tool call and no visible text (sent by Antigravity or OpenCode
    /// under a preview's ID when the settled step had no text of its own).
    /// Leaving it in the feed draws an empty row with a lone Copy icon and
    /// splits consecutive tool calls into separate runs.
    nonisolated static func isWithdrawn(_ message: Message) -> Bool {
        guard message.role == .assistant, message.tool == nil else { return false }
        return (message.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// A conversation with new messages folded in, and those that were new.
    /// Live messages and history pages overlap, and both carry stable IDs. A
    /// later copy of a message replaces the earlier one: that is how a tool
    /// call that was running arrives finished. Never the other way: a history
    /// page read before the result was written must not set a finished call
    /// running again. A withdrawn preview removes its earlier row cleanly.
    nonisolated static func merged(_ current: [Message], with new: [Message]) -> (all: [Message], added: [Message]) {
        var all = current
        var index: [String: Int] = [:]
        for (i, message) in all.enumerated() { index[message.id] = i }
        var added: [Message] = []
        for message in placedKeptCopies(new, among: current) where !isKeptCopy(message, in: current) {
            if let i = index[message.id] {
                let finished = all[i].tool.map { $0.status != "running" } ?? false
                if finished, message.tool?.status == "running" { continue }
                all[i] = message
                if let j = added.firstIndex(where: { $0.id == message.id }) { added[j] = message }
            } else if !isWithdrawn(message) {
                index[message.id] = all.count
                all.append(message)
                added.append(message)
            }
        }
        all.removeAll(where: isWithdrawn)
        added.removeAll(where: isWithdrawn)
        all.sort { $0.ts < $1.ts }
        return (all, added)
    }

    /// A message Muse kept from before a compaction, under an id of its own,
    /// whose original is already here: shown again, the chat would read twice.
    /// Muse cuts what it keeps at 1,000 characters.
    nonisolated static func isKeptCopy(_ message: Message, in current: [Message]) -> Bool {
        guard message.id.hasPrefix("earlier:"), let text = message.text, !text.isEmpty else { return false }
        let cut = text.count >= 1000
        return current.contains { held in
            guard !held.id.hasPrefix("earlier:"), held.role == message.role, let whole = held.text else { return false }
            let original = whole.trimmingCharacters(in: .whitespacesAndNewlines)
            return cut ? original.hasPrefix(text) : original == text
        }
    }

    /// What Muse kept and this Mac never saw is older than anything held:
    /// it goes first, in its own order.
    nonisolated static func placedKeptCopies(_ new: [Message], among current: [Message]) -> [Message] {
        guard let oldest = current.filter({ !$0.id.hasPrefix("earlier:") }).map(\.ts).min() else { return new }
        let copies = new.filter { $0.id.hasPrefix("earlier:") && !isKeptCopy($0, in: current) }
        guard !copies.isEmpty else { return new }
        var at = oldest - Int64(copies.count)
        return new.map { message in
            guard message.id.hasPrefix("earlier:"), !isKeptCopy(message, in: current), message.ts >= oldest else { return message }
            var placed = message
            placed.ts = at
            at += 1
            return placed
        }
    }

    nonisolated static func boardOrder(_ a: Session, _ b: Session) -> Bool {
        if a.state.rank != b.state.rank { return a.state.rank < b.state.rank }
        return (a.lastActivityAt ?? 0) > (b.lastActivityAt ?? 0)
    }

    nonisolated static func folderName(_ cwd: String) -> String {
        let name = (cwd as NSString).lastPathComponent
        return name.isEmpty ? cwd : name
    }
}

/// A repository's HEAD file, and the branch last read from it.
nonisolated struct GitHead: Equatable, Sendable {
    var file: String
    var stamp: Stamp?
    var branch: String?

    /// What changes when the file is written again: git writes HEAD anew
    /// and renames it into place.
    struct Stamp: Equatable, Sendable {
        var inode: UInt64
        var size: Int64
        var seconds: Int
        var nanoseconds: Int
    }

    static func stamp(_ file: String) -> Stamp? {
        var info = stat()
        guard stat(file, &info) == 0 else { return nil }
        return Stamp(inode: UInt64(info.st_ino), size: Int64(info.st_size),
                     seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
    }

    /// The branch a HEAD file names, as `git branch --show-current` says
    /// it: empty when HEAD is detached, nil when only git can say (a ref
    /// outside refs/heads, or the reftable format, whose HEAD file names a
    /// stand-in).
    static func branch(in contents: String) -> String? {
        let line = contents.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "ref: refs/heads/"
        if line.hasPrefix(prefix) {
            let name = String(line.dropFirst(prefix.count))
            return name.isEmpty || name == ".invalid" || name.contains(where: \.isNewline) ? nil : name
        }
        if line.count >= 40, line.allSatisfy(\.isHexDigit) { return "" }
        return nil
    }
}

/// Why an agent's terminal can't be shown.
struct TerminalProblem: Error {
    let message: String
}

/// Why a voice prompt or a Celery sign-in didn't work, in words.
struct VoiceProblem: Error {
    let message: String
}

/// Restarting am serve, the login service the agents' daemon runs as, as
/// `am service restart` does. Agents keep running, in their own tmux server;
/// the app reconnects on its own.
@MainActor
enum DaemonRestart {
    static let label = "dev.agentman.serve"

    /// Asks, restarts, and says why it couldn't. With setUp, the app can set
    /// the service up itself (DaemonSetup), and offers to when there is none.
    static func confirm(setUp: (() -> Void)? = nil) {
        let alert = NSAlert()
        alert.messageText = "Restart the daemon?"
        alert.informativeText = "The daemon will restart in a few seconds. Your agents will keep running, though any in-flight message may need to be resent."
        alert.addButton(withTitle: "Restart")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Task {
            guard let problem = await restart(canSetUp: setUp != nil) else { return }
            let failed = NSAlert()
            failed.messageText = "Couldn't restart the daemon"
            failed.informativeText = problem
            if let setUp {
                failed.addButton(withTitle: "Set Up Again")
                failed.addButton(withTitle: "Cancel")
                if failed.runModal() == .alertFirstButtonReturn { setUp() }
            } else {
                failed.runModal()
            }
        }
    }

    /// Why there was no service to restart, and what to do instead: set up
    /// again, from the app when it can, else am setup in a terminal.
    nonisolated static func notAService(canSetUp: Bool) -> String {
        canSetUp
            ? "am serve isn't running as a background service. Set it up again to start it at login."
            : "am serve isn't running as a background service. Run `am setup` in Terminal to start it at login, or restart am serve manually."
    }

    /// Kicks the service; answers why it couldn't.
    static func restart(service: String = label, canSetUp: Bool = false) async -> String? {
        // The tests run inside the app: the user's service is never theirs
        // to restart.
        guard !AgentmanApp.underTests else { return "Nothing is restarted under tests." }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
                process.arguments = ["kickstart", "-k", "gui/\(getuid())/\(service)"]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                } catch {
                    continuation.resume(returning: error.localizedDescription)
                    return
                }
                continuation.resume(returning: process.terminationStatus == 0 ? nil : notAService(canSetUp: canSetUp))
            }
        }
    }
}

/// When an agent last did something, in milliseconds as the daemon says it.
@MainActor @Observable
final class AgentActivity {
    private(set) var at: Int64?

    init(_ at: Int64?) { self.at = at }

    /// Set only when it changed, so its readers redraw only then.
    func update(_ new: Int64?) {
        if new != at { at = new }
    }
}

/// Agentman's line for one run of tool calls, once it has one.
@MainActor @Observable
final class ToolRunTitle {
    var text: String?
}

/// A message the daemon queued for an agent that couldn't take it yet: what
/// was written, and how many images went with it.
struct QueuedMessage: Hashable, Sendable {
    var words: String
    var images = 0
    /// The last message the thread had when it was sent: its copy comes
    /// after. Nil until the thread has loaded, when nothing counts as one.
    var after: String?
    /// Optional status line beneath the queued bubble (e.g. during a provider handoff).
    var note: String? = nil
    /// When it was sent, in the milliseconds of a message's ts: where the
    /// boundary goes when it was sent before the thread had loaded.
    var sent = Int64(Date().timeIntervalSince1970 * 1000)
    /// A boundary before every message: all of them came after it.
    static let beforeAll = "\u{0}before"

    /// Whether a message could be the agent's copy of this one: the user's,
    /// with its words; found by its words, not by how it is shown, as
    /// "1 image · …" is nowhere in the copy. Images alone, by a message with
    /// images: attached, typed in as the daemon's paths, or "[image]", as
    /// Cursor records one.
    func isCopy(_ message: Message) -> Bool {
        guard message.role == .user, message.isSidechain != true else { return false }
        let rawText = (message.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedText = SentMessage(rawText, attached: message.images ?? []).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if words.isEmpty {
            return !(message.images ?? []).isEmpty || rawText.contains("/.agentman/images/") || rawText.contains("[image]")
        }
        return rawText.contains(words) || strippedText.contains(words) || strippedText == words
    }

    /// As the thread shows it: its words, after how many images go with it.
    var label: String {
        guard images > 0 else { return words }
        let note = images == 1 ? "1 image" : "\(images) images"
        return words.isEmpty ? note : "\(note) · \(words)"
    }
}

extension AgentsStore {
    /// Settings in the main window, at a page when one is named, else where
    /// it was last.
    func showSettings(_ page: SettingsPage? = nil) {
        if let page { UserDefaults.standard.set(page.rawValue, forKey: "settingsTab") }
        selection = .settings
    }
}

extension AgentsStore {
    /// Reads the sessions recorded in a project's folders that aren't
    /// running: to read again, or resume. Opening one finds it among the
    /// found sessions.
    func loadEarlier(project id: String, folders: [String]) async {
        var found: [String: Session] = [:]
        for folder in Set(folders) {
            var request = DaemonRequest(.directorySessions)
            request.path = folder
            guard let reply = try? await client.request(request), reply.type != "error" else { continue }
            for session in reply.sessions ?? [] { found[session.id] = session }
        }
        let running = Set(sessions.map(\.id))
        let earlier = found.values.filter { !running.contains($0.id) }
            .sorted { ($0.lastActivityAt ?? 0) > ($1.lastActivityAt ?? 0) }
        for session in earlier where foundSessions[session.id] == nil { foundSessions[session.id] = session }
        if earlierByProject[id] != earlier { earlierByProject[id] = earlier }
    }

    /// Projects agents worked in before that have none now, newest first:
    /// each with its folders and how many agents ran there.
    func pastProjects(besides shown: Set<String>) -> [(id: String, name: String, folders: [String], agents: Int)] {
        var order: [String] = []
        var projects: [String: (name: String, folders: [String], agents: Int)] = [:]
        for folder in folders {
            let place = ProjectGroups.project(of: folder.path)
            guard !shown.contains(place.id) else { continue }
            if projects[place.id] == nil { order.append(place.id); projects[place.id] = (place.name, [], 0) }
            projects[place.id]?.folders.append(folder.path)
            projects[place.id]?.agents += folder.agents
        }
        return order.compactMap { id in projects[id].map { (id, $0.name, $0.folders, $0.agents) } }
    }
}
