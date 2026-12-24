import OSLog
import SwiftUI

/// One agent's conversation, live, with a box to message it and its question
/// to answer when it has one.
struct AgentThreadView: View {
    @Environment(AgentsStore.self) private var store
    /// The editor's files, in an editor's agent panel.
    @Environment(\.fileMentions) private var editorMentions
    let session: Session
    /// In an editor's agent panel: narrow, with no toolbar or title of its
    /// own, as the panel has its own header.
    var inPanel = false
    /// Hosted inside `SideChatPanel` as an isolated `/btw` side chat.
    var isSideChat = false
    /// What "4 files changed" does in an editor: its changes fill the editor.
    var openChanges: (() -> Void)? = nil
    /// Its changes are being reviewed in the editor beside it: no card
    /// offering to.
    var reviewing = false
    /// Composer state kept apart from AgentThreadView's body so typing never
    /// re-evaluates the conversation, panels, or header.
    @State private var composer = ThreadComposerState()
    @State private var dropping = false
    /// Whether the thread is scrolled to its end, so new messages follow
    /// on; scrolled up, nothing moves what the user is reading.
    @State private var following = Following()
    /// Bumped when the user sends, which always brings them to the end.
    @State private var followRequest = 0
    /// The task's branch and changes, read once for the bar, the panel and
    /// the bar above the box.
    @State private var work = TaskWork()
    /// A file's changes or a document, open in the panel.
    @State private var panelRoute: WorkspaceRoute?
    @State private var committing: CommitSheet.Then?
    @State private var renameTick = 0
    @State private var openInOpen = false
    @State private var moreOpen = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.detailHeaderLeading) private var headerLeading
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Whether any row of the conversation has been drawn yet.
    @State private var rowsDrawn = false
    /// Goes up to build the scroll view again; see drawOrRebuild.
    @State private var rebuilds = 0
    @State private var confirmTakeOver = false
    /// A move in flight, and whether its terminal is to be shown once the
    /// session is in its pane.
    @State private var moving = false
    @State private var showTerminalWhenReady = false
    /// Removing the worktree the agent works in: asked first, then, if it
    /// holds work or an agent, asked again with why.
    @State private var confirmRemoveWorktree = false
    @State private var removeWorktreeAnyway: String?
    @State private var resuming = false
    /// The right panel: its diff and files, at the window's edge.
    @AppStorage(RightPanel.openKey) private var panelOpen = false
    @AppStorage(RightPanel.widthKey) private var panelWidth = RightPanel.defaultWidth
    @AppStorage(RightPanel.tabKey) private var panelTab: RightPanelTab = .diff
    /// The terminal under the conversation, and how tall it was dragged.
    @AppStorage(RightPanel.bottomTerminalKey) private var bottomTerminal = false
    @AppStorage("bottomTerminalHeight") private var bottomTerminalHeight = 260.0
    @State private var panelMaximised = false
    /// The agent's commands, for `/` in the box, where it takes them.
    @State private var slash: SlashCommands?
    /// The agent's folder's files, for `@`, where no editor is around.
    @State private var folderMentions: FileMentions?
    private var mentions: FileMentions? { editorMentions ?? folderMentions }
    /// The find bar, while it is open, and the message it last scrolled to.
    @State private var finding: Finding?
    @State private var scrollTarget: ScrollTarget?

    /// Claude Code in tmux reads the messages it is holding on Ctrl-X
    /// Ctrl-S, so they can be sent now rather than when the step ends.
    private var canSendNow: Bool { session.kind == "claude" && session.inject == "tmux" }
    /// The terminal under the conversation shows while it is kept there and
    /// this folder has a shell open.
    private var bottomTerminalShows: Bool { Self.showsBottomTerminal(kept: bottomTerminal, folder: session.cwd) }
    /// The terminal on the side shows while the task panel is open on Terminal.
    private var sideTerminalShows: Bool { panelOpen && panelTab == .terminal }
    private var terminalShows: Bool { bottomTerminalShows || sideTerminalShows }

    /// Shows the match before or after the one shown, round from the end.
    private func step(_ delta: Int) {
        guard var found = finding, !found.matches.isEmpty else { return }
        let count = found.matches.count
        let at = found.index.map { ($0 + delta + count) % count } ?? (delta > 0 ? 0 : count - 1)
        found.index = at
        finding = found
        let id = found.matches[at].messageId
        Task { await reveal(id) }
    }

    /// Reads back to a message if it is not loaded yet, then scrolls to it
    /// and stops following the end, so news does not pull the thread away.
    private func reveal(_ messageId: String) async {
        following.atEnd = false
        guard await store.loadThrough(session.id, messageId: messageId) else { return }
        // A frame for the rows read back to be laid out before scrolling.
        try? await Task.sleep(for: .milliseconds(60))
        let target = ThreadItem.itemID(containing: messageId, in: store.threadItems(session.id))
        scrollTarget = ScrollTarget(id: target)
    }

    /// The last of the conversation when it is steps still running.
    static func liveStep(_ items: [ThreadItem]) -> ThreadItem.ID? {
        guard let last = items.last, case .tools(let calls, _) = last,
              !calls.isEmpty, calls.allSatisfy({ $0.tool?.status == "running" }) else { return nil }
        return last.id
    }

    #if DEBUG
    /// For pictures: a file's changes open in the panel.
    nonisolated(unsafe) static var pictureRoute: WorkspaceRoute?
    /// For pictures: the panel filling the window.
    nonisolated(unsafe) static var pictureMaximised = false
    /// For pictures: a menu open, "openIn" or "branch".
    nonisolated(unsafe) static var pictureMenu: String?
    #endif

    /// "Ask for changes": the box, ready for what to change.
    private func askForChanges() {
        // Filling the window, the panel hides the conversation and its box.
        if panelMaximised {
            panelMaximised = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { composer.focusTick += 1 }
        } else {
            composer.focusTick += 1
        }
    }

    static func showsBottomTerminal(kept: Bool, folder: String) -> Bool {
        kept && FileManager.default.fileExists(atPath: folder) && !EditorRegistry.shared.store(for: folder).terminals.isEmpty
    }

    var body: some View {
        if inPanel {
            thread
                // Isolated watcher: reading activity.at here keeps 1 Hz ticks
                // from redrawing the conversation body.
                .background(TaskWorkWatcher(sessionID: session.id, cwd: session.cwd, state: session.state, work: work))
        } else {
            GeometryReader { geometry in
                let base = RightPanel.clamp(panelWidth, available: geometry.size.width, room: Self.threadRoom)
                // Wider while a file's changes are open in it.
                let width = panelRoute == nil ? base : max(base, min(680, geometry.size.width - Self.threadRoom))
                VStack(spacing: 0) {
                    threadHeader
                    HStack(spacing: 0) {
                        if !(panelOpen && panelMaximised) {
                            VStack(spacing: 0) {
                                thread
                                // While the folder has a shell: its last one
                                // ending closes it.
                                if bottomTerminalShows {
                                    let tallest = max(geometry.size.height - 260, 160)
                                    PanelDivider(height: $bottomTerminalHeight, maximum: tallest)
                                        .transition(.opacity)
                                    FolderTerminal(folder: session.cwd, hide: { bottomTerminal = false }, move: .toSide, topLine: false)
                                        .equatable()
                                        .id(session.cwd)
                                        .frame(height: min(max(bottomTerminalHeight, 120), tallest))
                                        .transition(.move(edge: .bottom))
                                }
                            }
                            .clipped()
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: bottomTerminalShows)
                        }
                        if panelOpen {
                            TaskPanel(
                                session: session,
                                work: work,
                                tab: $panelTab,
                                maximised: $panelMaximised,
                                route: $panelRoute,
                                commit: { committing = $0 },
                                askForChanges: askForChanges,
                                attachToComposer: { attachment, quote in
                                    if let attachment { composer.appendAttachments([attachment]) }
                                    if let quote { store.replyQuotes[session.id, default: []].append(quote) }
                                    if panelMaximised { panelMaximised = false }
                                    composer.focusTick += 1
                                }
                            ) {
                                panelOpen = false
                                panelMaximised = false
                            }
                            .frame(width: panelMaximised ? nil : width)
                            .frame(maxWidth: panelMaximised ? .infinity : nil)
                            .overlay(alignment: .leading) {
                                if !panelMaximised {
                                    PaneResizeHandle(width: $panelWidth, grows: -1, line: false, clamp: {
                                        RightPanel.clamp($0, available: geometry.size.width, room: Self.threadRoom)
                                    }, reset: RightPanel.defaultWidth)
                                }
                            }
                            .transition(.move(edge: .trailing))
                        }
                    }
                }
            }
            // Isolated watcher: reading activity.at and work.reread inside a
            // child view keeps ~1 Hz busy ticks from invalidating the thread.
            .background(TaskWorkWatcher(sessionID: session.id, cwd: session.cwd, state: session.state, work: work))
            .onChange(of: session.cwd) { _, _ in panelRoute = nil }
            .sheet(item: $committing) { then in
                CommitSheet(state: work.state, changes: work.changes, hidden: work.hidden, then: then) { paths, message, push in
                    committing = nil
                    work.run([.commit(paths: paths, message: message)] + (push ? [.push] : []), store: store, session: session.id)
                } cancel: {
                    committing = nil
                }
            }
            .confirmationDialog("Take this session over from its terminal?", isPresented: $confirmTakeOver) {
                Button("Take Over") { move() }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Closes its terminal window and continues the conversation here.")
            }
            .onChange(of: session.inject) { _, inject in
                if showTerminalWhenReady, inject == "tmux" {
                    showTerminalWhenReady = false
                    showAgentTerminal()
                }
            }
            .confirmationDialog("Remove the \(Worktrees.parts(of: session.cwd)?.name ?? "") worktree?", isPresented: $confirmRemoveWorktree) {
                Button("Remove Worktree", role: .destructive) { removeWorktree(force: false) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Deletes the worktree folder (\(session.cwd.replacingOccurrences(of: NSHomeDirectory(), with: "~"))). Its Git branch and commits are preserved.")
            }
            .alert("Remove worktree anyway?", isPresented: Binding(get: { removeWorktreeAnyway != nil }, set: { if !$0 { removeWorktreeAnyway = nil } })) {
                Button("Remove Anyway", role: .destructive) { removeWorktree(force: true) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(removeWorktreeAnyway ?? "")
            }
            .onAppear {
                // For screenshots and tests: the panel open on a tab, or a file.
                let environment = ProcessInfo.processInfo.environment
                if let tab = environment["AGENTMAN_FILES"].flatMap(WorkspaceTab.init(rawValue:)) {
                    panelTab = tab == .files ? .files : tab == .history ? .history : .diff
                    panelOpen = true
                }
                let open = environment["AGENTMAN_FILES_OPEN"] ?? ""
                if open.hasPrefix("diff:") { panelRoute = .diff(String(open.dropFirst(5))); panelOpen = true }
                if open.hasPrefix("file:") { panelRoute = .file(String(open.dropFirst(5))); panelOpen = true }
                #if DEBUG
                if let route = Self.pictureRoute { panelRoute = route }
                if Self.pictureMaximised { panelMaximised = true }
                if Self.pictureMenu == "openIn" { openInOpen = true }
                if Self.pictureMenu == "more" { moreOpen = true }
                #endif
            }
            .onChange(of: panelOpen) { _, open in if !open { panelRoute = nil } }
            .navigationTitle(session.name)
        }
    }

    /// The conversation's width at most: wide enough for comfortable reading
    /// without stretching lines across ultra-wide monitors.
    static let column: CGFloat = 850
    /// The least the conversation keeps beside the right panel.
    static let threadRoom: CGFloat = 380

    /// The task bar: the task and its project, the branch with what's
    /// changed (every git action in its menu), the servers it started,
    /// "Open in", the panel, and the rest.
    private var threadHeader: some View {
        let folderExists = FileManager.default.fileExists(atPath: session.cwd)
        return HStack(spacing: 8) {
            ThreadTitle(session: session, renameTick: renameTick)
            if let parentId = session.parentSessionId, session.isFork || session.isSideChat {
                let badge = session.isSideChat ? "Side chat" : "Forked"
                let glyph: VectorGlyph = session.isSideChat ? .sideChat : .gitFork
                Button {
                    if store.session(parentId) != nil { store.selection = .agent(parentId) }
                } label: {
                    HStack(spacing: 5) {
                        VectorIcon(glyph: glyph, size: 11.5)
                        Text(badge)
                            .font(Fonts.sans(11, .medium))
                    }
                    .foregroundStyle(Palette.textSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 22)
                    .background(AskInk.chip, in: Capsule())
                    .overlay(Capsule().strokeBorder(AskInk.wellEdge))
                }
                .buttonStyle(.plain)
                .help(store.session(parentId).map { "\(badge) from “\($0.name)” — click to jump back" } ?? "\(badge) thread")
            }
            BranchButton(session: session, work: work, commit: { committing = $0 },
                         showHistory: { panelTab = .history; panelOpen = true },
                         removeCopy: { confirmRemoveWorktree = true })
                .padding(.leading, 4)
            Spacer(minLength: 12)
            // The dev servers it started: open in built-in preview, external browser, share, or stop.
            if let servers = session.servers, !servers.isEmpty {
                ServersMenu(session: session, servers: servers) { url in
                    store.pendingPreviewURL[session.id] = url
                    panelTab = .preview
                    panelRoute = nil
                    panelOpen = true
                }
                .fixedSize()
            }
            if folderExists { openInMenu }
            ChromeButton(symbol: "sidebar.right", help: panelOpen ? "Hide task panel (⇧⌘E)" : "Review, files and history (⇧⌘E)",
                         active: panelOpen) {
                panelOpen.toggle()
                if !panelOpen { panelMaximised = false }
            }
            .keyboardShortcut("e", modifiers: [.command, .shift])
            DropMenu(open: $moreOpen, edge: .trailing, width: 268) {
                VectorIcon(glyph: .moreHorizontal, size: 18, weight: .bold)
                    .foregroundStyle(moreOpen ? (Look.site ? Palette.prompt : Palette.text) : Palette.textSecondary)
                    .frame(width: 28, height: 28)
                    .background {
                        if moreOpen {
                            if Look.site {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(Palette.cream)
                                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1.2))
                            } else {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Palette.fill.opacity(0.65))
                            }
                        }
                    }
                    .contentShape(Rectangle())
            } header: {
                DropMenuHeader(eyebrow: AgentName.of(session.kind), title: session.name) {
                    AgentMark(kind: session.kind, size: 17)
                } trailing: {
                    MenuHeaderPill.status(session.state)
                }
            } content: {
                DropMenuSection("Thread")
                DropMenuRow("Rename…", glyph: .annotatePen) { renameTick += 1 }
                DropMenuRow("Side Chat", glyph: .sideChat, shortcut: "/btw") {
                    panelTab = .sideChat
                    panelRoute = nil
                    panelOpen = true
                }
                DropMenuRow("Fork Thread", glyph: .gitFork) {
                    Task { store.actionError[session.id] = await store.forkSession(session.id) }
                }
                DropMenuSubmenu(title: "Switch Provider", glyph: .handoff, width: 224) {
                    DropMenuSection("Continue thread on")
                    ForEach(NewAgentView.kinds.filter { $0 != session.kind }, id: \.self) { kind in
                        DropMenuRow(title: AgentName.of(kind), icon: { AgentMark(kind: kind, size: 14) }) {
                            store.stageProviderSwitch(for: session.id, to: kind)
                            composer.focusTick += 1
                        }
                    }
                }
                if let item = Self.handoffItem(session, moving: moving) {
                    DropMenuDivider()
                    DropMenuRow(item.title, glyph: .handoff, enabled: item.enabled) {
                        if item.confirms { confirmTakeOver = true } else { move() }
                    }
                }
                if Self.endable(session) {
                    DropMenuDivider()
                    DropMenuRow("End Session…", glyph: .xCircle, role: .destructive) { store.confirmEnd = session.id }
                }
            }
            .fixedSize()
            .help("More")
        }
        .padding(.horizontal, 18)
        .padding(.leading, headerLeading)
        .frame(height: 40)
        .windowTopBar()
        .overlay(alignment: .bottom) { Rectangle().fill(AskInk.hairline).frame(height: 1) }
        .background {
            // The keys that had buttons: the terminal under the conversation,
            // and the panel on Review.
            Group {
                Button("Terminal") { toggleTerminal() }
                    .keyboardShortcut("`", modifiers: .control)
                Button("Copy terminal command") { copyTerminalCommand() }
                    .keyboardShortcut("c", modifiers: [.command, .option])
                Button("Review") {
                    if panelOpen, panelTab == .diff { panelOpen = false } else { panelTab = .diff; panelOpen = true }
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
    }

    /// Where the task's folder opens: the editor, a terminal under the
    /// conversation, Finder, the agent's own terminal; or its path, copied.
    private var openInMenu: some View {
        DropMenu(open: $openInOpen, edge: .trailing, width: 312) {
            HStack(spacing: 5) {
                Text("Open in")
                VectorIcon(glyph: .chevronDown, size: 11, weight: .bold)
                    .foregroundStyle(openInOpen ? (Look.site ? Palette.prompt : Palette.text) : Palette.muted)
                    .rotationEffect(.degrees(openInOpen ? 180 : 0))
                    .animation(.spring(response: 0.2, dampingFraction: 0.85), value: openInOpen)
            }
            .font(Fonts.sans(12.5, .medium))
            .foregroundStyle(openInOpen ? Palette.text : Palette.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background {
                if Look.site {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(openInOpen ? Palette.cream : .clear)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(openInOpen ? Palette.edge : AskInk.wellEdge, lineWidth: openInOpen ? 1.2 : 1)
                        )
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(openInOpen ? AskInk.chip : .clear)
                        .strokeBorder(AskInk.wellEdge)
                }
            }
            .contentShape(Rectangle())
        } header: {
            DropMenuHeader(
                eyebrow: "Open Workspace",
                title: (session.cwd as NSString).abbreviatingWithTildeInPath,
                mono: true
            )
        } content: {
            DropMenuRow("Agentman Editor", glyph: .code) {
                EditorOpener.open(folder: session.cwd, with: openWindow)
            }
            DropMenuRow(terminalShows ? "Hide terminal" : "Terminal", glyph: .terminal, shortcut: "⌃`") {
                toggleTerminal()
            }
            if sideTerminalShows {
                DropMenuRow("Dock terminal at bottom", glyph: .panelBottom) {
                    RightPanel.dockTerminal(.bottom)
                }
            } else {
                DropMenuRow("Dock terminal on side", glyph: .panelRight) {
                    RightPanel.startTerminal(in: session.cwd)
                    RightPanel.dockTerminal(.side)
                }
            }
            DropMenuRow("Finder", glyph: .folder) {
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: session.cwd)
            }
            if session.inject == "tmux" {
                DropMenuRow(title: "\(AgentName.of(session.kind)) terminal", icon: { AgentMark(kind: session.kind, size: 14) }) {
                    showAgentTerminal()
                }
            }
            DropMenuDivider()
            DropMenuRow(
                "Copy terminal command",
                glyph: .copy,
                subtitle: Self.terminalCommand(for: session),
                subtitleMono: true,
                shortcut: "⌥⌘C"
            ) {
                copyTerminalCommand()
            }
        }
        .fixedSize()
        .help("Open project folder")
    }

    private func copyTerminalCommand() {
        Clipboard.copy(Self.terminalCommand(for: session))
    }

    /// Shell command to open or attach this session in any external terminal
    /// (Ghostty, iTerm, Kitty, Terminal.app, etc.).
    nonisolated static func terminalCommand(for session: Session) -> String {
        if session.inject == "tmux", session.state != .ended {
            return "am attach \(shellQuote(session.id))"
        }
        let cdPrefix = "cd \(shellQuote(session.cwd))"
        let nativeID = session.id.split(separator: ":", maxSplits: 1).dropFirst().first.map(String.init) ?? ""
        if !nativeID.isEmpty, !nativeID.hasPrefix("tmux-") {
            switch session.kind {
            case "muse":
                return "\(cdPrefix) && am muse resume \(shellQuote(nativeID))"
            case "claude", "codex", "kiro", "antigravity":
                return "\(cdPrefix) && am \(session.kind) --resume \(shellQuote(nativeID))"
            case "cursor-cli":
                return "\(cdPrefix) && am cursor --resume \(shellQuote(nativeID))"
            default:
                break
            }
        }
        return cdPrefix
    }

    nonisolated static func shellQuote(_ value: String) -> String {
        guard !value.isEmpty else { return "''" }
        let safe = value.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57, 65...90, 97...122, // 0-9, A-Z, a-z
                 45, 46, 47, 58, 64, 95:     // - . / : @ _
                true
            default:
                false
            }
        }
        if safe { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func toggleTerminal() {
        if bottomTerminalShows {
            bottomTerminal = false
        } else if sideTerminalShows {
            panelOpen = false
            panelMaximised = false
        } else {
            RightPanel.showTerminal(in: session.cwd)
        }
    }

    /// The conversation and the box under it, in the window or a panel.
    private var thread: some View {
        VStack(spacing: 0) {
            if let waiting = session.artifactsToReview, waiting > 0 {
                ReviewBar(count: waiting, agent: AgentName.of(session.kind)) {
                    panelTab = .diff
                    panelOpen = true
                }
                .padding(.horizontal, gutter)
                .padding(.top, 10)
                .frame(maxWidth: Self.column)
                .frame(maxWidth: .infinity)
            }
            ZStack {
                if isEmpty {
                    EmptyThread(session: session)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // Just started from the first run: its word first.
                        .overlay(alignment: .top) {
                            if store.onboarding.startedTask == session.id {
                                AllSetNote(agent: AgentName.of(session.kind)) { store.onboarding.startedTask = nil }
                                    .padding(.horizontal, gutter)
                                    .padding(.top, 24)
                                    .frame(maxWidth: Self.column)
                            }
                        }
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            let items = store.threadItems(session.id)
                            LazyVStack(alignment: .leading, spacing: 24) {
                                if store.onboarding.startedTask == session.id {
                                    AllSetNote(agent: AgentName.of(session.kind)) { store.onboarding.startedTask = nil }
                                }
                                if store.hasMore[session.id] == true {
                                    LoadingEarlier()
                                }
                                // A step still running at the end is the working
                                // block's, under the rest: said once.
                                let live = session.state == .busy ? Self.liveStep(items) : nil
                                let shownItems: [ThreadItem] = if let live {
                                    items.last?.id == live ? Array(items.dropLast()) : items.filter { $0.id != live }
                                } else {
                                    items
                                }
                                ForEach(shownItems) { item in
                                    Group {
                                        switch item {
                                        case .message(let message):
                                            MessageRow(message: message)
                                        case .tools(let calls, let said):
                                            ToolRun(calls: calls, said: said)
                                        case .image(_, let path):
                                            ImageThumbnail(sessionId: session.id, path: path,
                                                           label: "Read " + (path as NSString).lastPathComponent, carded: true)
                                        case .images(let calls, let paths, let said):
                                            PicturesRun(sessionId: session.id, calls: calls, paths: paths, said: said)
                                        case .worked(_, let seconds, let steps):
                                            WorkedLine(seconds: seconds, steps: steps)
                                        }
                                    }
                                    .onAppear { if !rowsDrawn { rowsDrawn = true } }
                                    .id(item.id)
                                    .firstMessage(item.id, if: item.id == items.first?.id)
                                }
                                LatestTurnLine(session: session)
                                ForEach(Array((session.queued ?? []).enumerated()), id: \.offset) { _, text in
                                    QueuedBubble(text: text, note: "Waiting for agent",
                                                 onSendNow: canSendNow ? { await store.sendQueuedNow(session.id) } : nil)
                                }
                                ForEach(Array((store.queued[session.id] ?? []).enumerated()), id: \.offset) { _, message in
                                    QueuedBubble(text: message.label, note: message.note ?? "Queued — sends when this turn finishes")
                                }
                                // Below the last message, so following the thread
                                // keeps room above the composer.
                                Color.clear.frame(height: 1).id("end")
                            }
                            .padding(.horizontal, gutter)
                            .padding(.top, 24)
                            .padding(.bottom, 6)
                            .frame(maxWidth: Self.column)
                            .frame(maxWidth: .infinity)
                            .environment(\.imageGallery, ThreadItem.pictures(in: items))
                            .environment(\.liveLimitNotice, TurnNotice.live(in: store.messages[session.id] ?? [], limit: session.limit))
                            .environment(\.threadFolder, session.cwd)
                            .modifier(FinderLinks(folder: session.cwd, applies: !inPanel))
                            .environment(\.threadSkills, slash?.skills ?? [])
                            .environment(\.findMarks, finding?.marks)
                        }
                        .scrollIndicators(.never)
                        .offersQuotes(
                            when: (session.canReceive && session.question == nil) || (!inPanel && !isSideChat),
                            add: (session.canReceive && session.question == nil) ? { text in
                                store.replyQuotes[session.id, default: []].append(ReplyQuote(text: text))
                            } : nil,
                            askSideChat: (!inPanel && !isSideChat) ? { text in
                                store.pendingSideChatDraft[session.id] = text
                                panelTab = .sideChat
                                panelRoute = nil
                                panelOpen = true
                            } : nil
                        )
                        .modifier(FollowsEnd(following: following, earlier: store.hasMore[session.id] == true ? { await store.loadOlder(session.id) } : nil))
                        .modifier(TopFade(ground: inPanel ? EditorInk.code : Palette.paper))
                        .overlay(alignment: .bottom) {
                            JumpToLatestOverlay(following: following, hidden: false) {
                                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("end", anchor: .bottom) }
                            }
                        }
                        .onChange(of: store.messages[session.id]?.last?.id) { old, last in
                            guard let old, last != nil, following.atEnd else { return }
                            // One or two slide in. A conversation's worth
                            // arriving at once is just shown at its end.
                            let few = store.messages[session.id]?.suffix(4).contains { $0.id == old } == true
                            withAnimation(few ? .easeOut(duration: 0.2) : nil) {
                                proxy.scrollTo("end", anchor: .bottom)
                            }
                        }
                        .onChange(of: session.question?.id) { _, id in
                            guard id != nil, following.atEnd else { return }
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("end", anchor: .bottom)
                            }
                        }
                        .onChange(of: followRequest) { _, _ in
                            following.atEnd = true
                            withAnimation(.easeOut(duration: 0.2)) {
                                proxy.scrollTo("end", anchor: .bottom)
                            }
                        }
                        .onChange(of: scrollTarget, initial: true) { _, target in
                            guard let target else { return }
                            withAnimation(.easeOut(duration: 0.25)) {
                                proxy.scrollTo(target.id, anchor: .center)
                            }
                        }
                    }
                    .id(rebuilds)
                    .task(id: (store.messages[session.id]?.isEmpty ?? true) ? "" : session.id) {
                        guard store.messages[session.id]?.isEmpty == false else { return }
                        await drawOrRebuild()
                    }
                }
            }
            .overlay {
                if dropping { DropTarget(label: "Drop images for \(session.name)") }
            }
            .overlay(alignment: .topTrailing) {
                FindBar(finding: $finding, previous: { step(-1) }, next: { step(1) })
                    .padding(.top, 10)
                    .padding(.trailing, 16)
            }
            // Opened from a search: at the message, its words found.
            .task(id: store.jump?.serial) {
                guard let jump = store.jump, jump.sessionId == session.id else { return }
                store.jump = nil
                finding = Finding(query: jump.query)
                let matches = await store.searchThread(session.id, query: jump.query)
                finding = Finding(query: jump.query, searched: jump.query, matches: matches,
                                  index: matches.firstIndex { $0.messageId == jump.messageId })
                await reveal(jump.messageId)
            }
            // Typed into the find bar: the whole conversation searched a
            // moment after typing stops, the newest match shown.
            .task(id: finding?.query) {
                guard let query = finding?.query, query != finding?.searched else { return }
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                let matches = await store.searchThread(session.id, query: query)
                guard !Task.isCancelled, finding?.query == query else { return }
                finding?.searched = query
                finding?.matches = matches
                finding?.index = matches.isEmpty ? nil : matches.count - 1
                if let last = matches.last { await reveal(last.messageId) }
            }
            .background {
                // ⌘F finds in the conversation; not in an editor's
                // panel, where the editor's own find has it.
                if !inPanel {
                    Button("Find in Conversation") {
                        if finding == nil { finding = Finding(query: "") }
                    }
                    .keyboardShortcut("f", modifiers: .command)
                    .opacity(0)
                    .accessibilityHidden(true)
                }
            }

            VStack(spacing: 0) {
                // In an editor's panel: the card the board draws there.
                // Wrapped in small slots so work.changes updates never
                // re-evaluate the entire conversation ScrollView above.
                if inPanel, !isSideChat, !reviewing, session.state == .idle, session.question == nil {
                    PanelReadySlot(work: work) {
                        if let openChanges { openChanges() } else { RightPanel.show(.diff) }
                    }
                }
                // A finished task's changes, while its panel is closed.
                if !inPanel, !panelOpen, session.state == .idle, session.question == nil {
                    ReadyToReviewSlot(session: session, work: work, review: { panelTab = .diff; panelOpen = true },
                                      commit: { committing = .commit })
                }
                if let question = session.question {
                    // What the agent is blocked on takes the message box's
                    // place, docked where the answer is typed, until it is
                    // answered. A long command scrolls inside it. Above the
                    // bar to take over an agent run in a terminal, too.
                    AskCard(session: session, question: question)
                        .id(question.id ?? question.prompt)
                        .transition(.opacity)
                        .padding(.bottom, Self.offersTakeOver(session) || Self.resumable(session) ? 10 : 0)
                }
                let hasStagedSwitch = store.pendingProviderSwitch[session.id] != nil
                let revivable = store.revivable(session)
                if revivable, !hasStagedSwitch {
                    // A message carries it on; or it is started without one.
                    RestingNote(session: session, resuming: resuming) { resume() }
                }
                if Self.resumable(session), !revivable, !hasStagedSwitch {
                    ResumeBar(session: session, resuming: resuming, stillRunning: store.stillRunning.contains(session.id)) {
                        resume()
                    }
                } else if Self.offersTakeOver(session), !hasStagedSwitch {
                    // Started in a terminal: taken over, it is messaged here.
                    TakeOverBar(session: session, moving: moving) { confirmTakeOver = true }
                } else if session.question == nil {
                    ThreadComposerBar(
                        composer: composer,
                        session: session,
                        mentions: mentions,
                        slash: slash,
                        allowCmdSStash: !inPanel,
                        inPanel: inPanel,
                        isSideChat: isSideChat,
                        onDropTargeted: { dropping = $0 },
                        onFollowEnd: { followRequest += 1 },
                        openSideChat: { sideQuestion in
                            panelTab = .sideChat
                            panelRoute = nil
                            panelOpen = true
                            if sideQuestion.isEmpty {
                                store.activeSideChat[session.id] = store.sideChats(for: session.id).first?.id
                            } else {
                                Task {
                                    switch await store.startSideChat(from: session.id, question: sideQuestion) {
                                    case .success: break
                                    case .failure(let problem):
                                        store.actionError[session.id] = problem.message
                                    }
                                }
                            }
                        }
                    )
                }
            }
            .modifier(ComposerFeedback(message: store.actionError[session.id]) {
                store.actionError[session.id] = nil
            })
            .anchorPreference(key: MessageBoxFrame.self, value: .bounds) { $0 }
            .padding(.horizontal, gutter)
            .padding(.top, 4)
            .padding(.bottom, 20)
            .frame(maxWidth: Self.column)
            .frame(maxWidth: .infinity)
        }
        // "Review document" on the Board's card.
        .task(id: store.documentsRequest == session.id) {
            guard store.documentsRequest == session.id else { return }
            store.documentsRequest = nil
            panelTab = .diff
            panelOpen = true
        }
        // `@` offers files, threads and projects; `#` offers pull requests.
        .task(id: "\(session.id)\0\(session.cwd)") {
            if editorMentions == nil, session.canReceive || store.revivable(session), FileManager.default.fileExists(atPath: session.cwd) {
                folderMentions = FileMentions.folder(session.cwd)
            }
            if let activeMentions = mentions {
                let currentId = session.id
                activeMentions.threadsProvider = { [store] in
                    var seen: Set<String> = [currentId]
                    var list: [MentionThread] = []
                    for s in (store.sidebarSessions + store.resting.closed + store.pastSessions) where !s.isHiddenFromLists {
                        if seen.insert(s.id).inserted {
                            list.append(MentionThread(
                                id: s.id, name: s.name, kind: s.kind, cwd: s.cwd,
                                project: ProjectGroups.project(of: s.cwd).name
                            ))
                        }
                    }
                    return list
                }
                activeMentions.projectsProvider = { [store] in
                    var seen: Set<String> = []
                    var list: [MentionProject] = []
                    for group in ProjectGroups.make(store.sidebarSessions.filter { !$0.isHiddenFromLists }, saved: store.library?.projects ?? []) {
                        if seen.insert(group.folder).inserted {
                            list.append(MentionProject(id: group.id, name: group.name, folder: group.folder))
                        }
                    }
                    for folder in store.folders {
                        let proj = ProjectGroups.project(of: folder.path)
                        if seen.insert(folder.path).inserted {
                            list.append(MentionProject(id: proj.id, name: proj.name, folder: folder.path))
                        }
                    }
                    return list
                }
                activeMentions.prsProvider = { [store] query in
                    await store.listPRs(sessionId: currentId, folder: nil, query: query)
                }
                activeMentions.prepare()
            }
        }
        // `/` offers client built-ins (/btw, /side) plus the agent's own commands where supported.
        .task(id: "\(session.id)\0\(SlashCommands.takes(session))\0\(isSideChat)") {
            guard session.canReceive else {
                slash = nil
                return
            }
            let id = session.id
            let takesRemote = SlashCommands.takes(session)
            slash = SlashCommands(
                triggers: SlashCommands.triggers(for: session),
                includeBuiltins: !inPanel && !isSideChat
            ) { [store] in
                guard takesRemote else { return .success([]) }
                return await store.commands(for: id)
            }
            if takesRemote {
                slash?.prefetch()
            }
        }
        // Images dropped anywhere on the conversation wait in the box.
        .onDrop(of: [.fileURL, .image], isTargeted: Binding(get: { dropping }, set: { dropping = $0 && (session.canReceive || store.revivable(session)) })) { providers in
            guard session.canReceive || store.revivable(session) else { return false }
            Task { @MainActor in
                let found = await Attachments.from(providers: providers, files: true)
                composer.appendAttachments(found)
            }
            return true
        }
    }

    private func resume() {
        resuming = true
        Task {
            store.actionError[session.id] = await store.resume(session.id)
            resuming = false
        }
    }

    /// Opens the agent's own terminal in its folder's editor.
    private func removeWorktree(force: Bool) {
        let folder = session.cwd
        Task {
            do {
                try await store.removeWorktree(folder, force: force)
            } catch {
                let problem = error.localizedDescription
                // Work or an agent would be lost: theirs to decide.
                if !force, problem.contains("uncommitted") || problem.contains("still working") {
                    removeWorktreeAnyway = problem
                } else {
                    store.actionError[session.id] = problem
                }
            }
        }
    }

    private func showAgentTerminal() {
        Task {
            switch await store.terminal(for: session.id) {
            case .success(let terminal):
                // In this window's panel, beside the folder's shells.
                EditorRegistry.shared.store(for: session.cwd).showAgentTerminal(terminal, title: session.name)
                RightPanel.showTerminal(in: session.cwd)
            case .failure(let problem):
                store.actionError[session.id] = problem.message
            }
        }
    }

    /// The space at either side of the conversation: less in a panel.
    private var gutter: CGFloat { inPanel ? 14 : 36 }

    /// Muse reopens in place: the daemon lists the session again, and
    /// nothing starts.
    /// OpenCode's service is started when it isn't running.
    private static let resumableKinds: Set<String> = ["claude", "codex", "cursor-cli", "kiro", "antigravity", "muse", "opencode"]

    /// An ended session its agent can reopen, as the phone decides it.
    static func resumable(_ session: Session) -> Bool {
        session.inject == "none" && session.state == .ended && resumableKinds.contains(session.kind)
    }

    /// A session you can only watch that Agentman can take over from its
    /// terminal, so it can be messaged here.
    static func offersTakeOver(_ session: Session) -> Bool {
        !session.canReceive && session.state != .ended && session.handoff == "agentman"
    }

    /// What the title says about a thread that can't be talked to: ended, or
    /// only watched; nil for the rest.
    nonisolated static func stateLabel(_ session: Session) -> (text: String, help: String)? {
        if session.isPaused {
            return ("Paused", "It was open when your Mac or Agentman stopped. Nothing is running. Send a message to continue.")
        }
        if session.state == .ended {
            return ("Ended", "This session has ended. The transcript is read-only.")
        }
        if !session.canReceive {
            return ("Watching", "Started outside Agentman. You can watch it here, or run it with am to message it.")
        }
        return nil
    }

    /// Whether it can be ended now: one in a terminal Agentman can close at
    /// any time, and any other once it has stopped working.
    static func endable(_ session: Session) -> Bool {
        guard session.state != .ended else { return false }
        if session.inject == "tmux" && resumableKinds.contains(session.kind) { return true }
        return session.state == .idle && session.question == nil
    }

    /// What ending it does, for the question that asks.
    static func endNote(_ session: Session) -> String {
        if session.inject == "tmux" && resumableKinds.contains(session.kind) {
            return "Closes the terminal and stops the agent if Agentman started it. Externally opened terminals keep running and are removed from your list. History is kept."
        }
        if session.canReceive {
            return "Removes this session from your list. History is kept and you can resume it later."
        }
        return "Removes this session from your list. If open in a terminal, it keeps running there."
    }

    /// The "…" menu's entry that moves the session: Open in Terminal for one
    /// Agentman runs itself, Take Over for one in Agentman's pane. Only
    /// between turns, as the daemon refuses mid-turn; Take Over asks first,
    /// since it closes a terminal.
    static func handoffItem(_ session: Session, moving: Bool) -> (title: String, enabled: Bool, confirms: Bool)? {
        let working = session.state == .busy || session.question != nil || moving
        switch session.handoff {
        case "terminal":
            return (working ? "Open in Terminal After This Turn" : "Open in Terminal", !working, false)
        case "agentman":
            return (working ? "Take Over After This Turn" : "Take Over from Terminal…", !working, true)
        default:
            return nil
        }
    }

    /// Moves the session to the other side of its handoff. Into a terminal,
    /// that terminal is shown once the session is in it.
    private func move() {
        guard !moving, let handoff = session.handoff else { return }
        moving = true
        Task {
            let problem = await store.handoff(session.id)
            moving = false
            store.actionError[session.id] = problem
            if problem == nil, handoff == "terminal" {
                // The view's copy may predate the move; the store's is current.
                if store.session(session.id)?.inject == "tmux" { showAgentTerminal() } else { showTerminalWhenReady = true }
            }
        }
    }

    /// A conversation with messages that drew none of them, as if it had
    /// none, gets built again: leaving and coming back did the same.
    private func drawOrRebuild() async {
        for _ in 0..<2 {
            try? await Task.sleep(for: .milliseconds(900))
            if Task.isCancelled || rowsDrawn { return }
            Self.log.notice("\(session.kind, privacy: .public) chat has messages but drew none; building it again")
            following = Following()
            rebuilds += 1
        }
    }

    private static let log = Logger(subsystem: "dev.agentman.mac", category: "thread")

    private var isEmpty: Bool {
        (store.messages[session.id] ?? []).isEmpty && (session.queued ?? []).isEmpty &&
            (store.queued[session.id] ?? []).isEmpty && session.question == nil
    }
}

/// Refreshes a task's branch and changes as the agent works, kept in its own
/// tiny view so `activity.at` and `work.reread` never invalidate the thread.
private struct TaskWorkWatcher: View {
    @Environment(AgentsStore.self) private var store
    let sessionID: String
    let cwd: String
    let state: SessionState
    let work: TaskWork

    private struct Key: Equatable {
        let cwd: String
        let state: SessionState
        let activity: Int64?
        let reread: Int
    }

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .task(id: Key(cwd: cwd, state: state, activity: store.activity(sessionID).at, reread: work.reread)) {
                if work.loaded, work.cwd == cwd { try? await Task.sleep(for: .seconds(1)) }
                guard !Task.isCancelled else { return }
                await work.read(store, session: sessionID, cwd: cwd)
            }
    }
}

private struct PanelReadySlot: View {
    let work: TaskWork
    let open: () -> Void

    var body: some View {
        if !work.changes.isEmpty {
            PanelReadyCard(work: work, review: open)
                .padding(.bottom, 8)
                .transition(.opacity)
        }
    }
}

private struct ReadyToReviewSlot: View {
    let session: Session
    let work: TaskWork
    let review: () -> Void
    let commit: () -> Void

    var body: some View {
        if !work.changes.isEmpty {
            ReadyToReviewBar(session: session, work: work, review: review, commit: commit)
                .padding(.bottom, 10)
                .transition(.opacity)
        }
    }
}

/// Composer state owned separately from AgentThreadView's body so each
/// keystroke invalidates only ThreadComposerBar, leaving the conversation,
/// header, and side panels untouched.
@MainActor @Observable
private final class ThreadComposerState {
    var draft = ""
    var attachments: [Attachment] = []
    var sending = false
    var readingPanel = false
    var panel: CommandPanel?
    /// Goes up to put the cursor in the box: "Ask for changes".
    var focusTick = 0

    func appendAttachments(_ found: [Attachment]) {
        attachments.append(contentsOf: found.prefix(max(0, Attachments.maxCount - attachments.count)))
    }
}

private struct ThreadComposerBar: View {
    @Environment(AgentsStore.self) private var store
    @Bindable var composer: ThreadComposerState
    let session: Session
    let mentions: FileMentions?
    let slash: SlashCommands?
    var allowCmdSStash = true
    var inPanel = false
    var isSideChat = false
    let onDropTargeted: (Bool) -> Void
    let onFollowEnd: () -> Void
    var openSideChat: (String) -> Void = { _ in }

    private var stagedSwitch: PendingProviderSwitch? {
        store.pendingProviderSwitch[session.id]
    }

    var body: some View {
        let canAcceptInput = session.canReceive || stagedSwitch != nil || store.revivable(session)
        Composer(
            mentions: mentions,
            text: $composer.draft,
            attachments: canAcceptInput ? $composer.attachments : nil,
            quotes: quotes,
            session: session,
            placeholder: placeholder,
            enabled: canAcceptInput && !composer.sending && !composer.readingPanel && store.status == .connected
                && (session.question == nil || session.question?.takesTypedAnswer == true),
            slash: slash,
            allowCmdSStash: allowCmdSStash,
            allowProviderSwitch: !isSideChat,
            autofocus: !isSideChat,
            focusTick: composer.focusTick,
            onDropTargeted: onDropTargeted,
            onSend: send
        )
        // An unsent draft waits for the user's return, as on the phone.
        .onAppear {
            composer.draft = store.drafts[session.id] ?? ""
            drainPendingAttachments()
        }
        // Words to start the message with, from elsewhere ("Change these
        // lines: " with lines picked in the editor).
        .onChange(of: store.composerPrefill[session.id], initial: true) { _, words in
            guard let words else { return }
            store.composerPrefill[session.id] = nil
            if !composer.draft.hasPrefix(words) { composer.draft = words + composer.draft }
            composer.focusTick += 1
        }
        .onChange(of: store.pendingAttachments[session.id]?.count ?? 0) { _, _ in
            drainPendingAttachments()
        }
        .onChange(of: composer.draft) { _, now in store.saveDraft(now, for: session.id) }
        .sheet(item: Binding(get: { composer.panel.map(PanelItem.init) }, set: { composer.panel = $0?.panel })) { item in
            CommandPanelSheet(panel: item.panel)
        }
    }

    private func drainPendingAttachments() {
        guard let extra = store.pendingAttachments.removeValue(forKey: session.id), !extra.isEmpty else { return }
        composer.appendAttachments(extra)
        composer.focusTick += 1
    }

    private var placeholder: String {
        if store.status != .connected { return "Can't send while Agentman isn't connected" }
        if let staged = stagedSwitch {
            return "Message \(AgentName.of(staged.kind)) to continue this thread"
        }
        if store.revivable(session) { return "Message \(AgentName.of(session.kind)) to continue" }
        if !session.canReceive {
            if session.state == .ended { return "This session has ended" }
            // Muse lets one client drive a session: a terminal has this one.
            if session.kind == "muse" { return "Open in Terminal — close it there to message here" }
            return "Started outside Agentman — run am \(session.kind) to message here"
        }
        if let question = session.question {
            if question.takesTypedAnswer { return "Type an answer, or pick one above" }
            return question.isApproval ? "Approve or deny above to continue" : "Pick an answer above to continue"
        }
        if session.inject == "hook" {
            return "Message \(session.name) (delivers when this turn finishes — run am \(session.kind) for direct input)"
        }
        if session.state == .busy {
            return "Send a follow-up to \(AskCard.shortName(session.kind))…"
        }
        return "Reply to \(AgentName.of(session.kind))"
    }

    /// What is waiting to be quoted in the next message.
    private var quotes: Binding<[ReplyQuote]> {
        let id = session.id
        return Binding(get: { [store] in store.replyQuotes[id] ?? [] }, set: { [store] in store.replyQuotes[id] = $0.isEmpty ? nil : $0 })
    }

    private func send() {
        var text = composer.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !composer.attachments.isEmpty else { return }
        // While a question takes a typed answer, what is typed is the answer.
        if let question = session.question, question.takesTypedAnswer {
            guard !text.isEmpty else { return }
            composer.sending = true
            Task {
                if await store.answer(session.id, question: question, reply: QuestionReply(text: text)) { composer.draft = "" }
                composer.sending = false
            }
            return
        }
        // Client-side `/btw` and `/side` open or ask in an isolated side chat.
        if !inPanel, !isSideChat, case .sideChat(let sideQuestion) = SlashCommands.send(text, commands: slash?.commands ?? []) {
            let quoted = quotes.wrappedValue
            let combined = quoted.isEmpty ? sideQuestion : ReplyQuotes.message(quotes: quoted, words: sideQuestion)
            composer.draft = ""
            if !quoted.isEmpty { quotes.wrappedValue = [] }
            openSideChat(combined)
            return
        }
        // A panel command sent bare is read off the agent's terminal, since it
        // never reaches the transcript; a bare /model would leave a picker
        // open there.
        if let slash, composer.attachments.isEmpty {
            switch SlashCommands.send(text, commands: slash.commands) {
            case .panel(let name):
                composer.readingPanel = true
                Task {
                    switch await store.commandPanel(name, in: session.id) {
                    case .success(let shown):
                        composer.draft = ""
                        composer.panel = shown
                    case .failure(let problem):
                        store.actionError[session.id] = problem.message
                    }
                    composer.readingPanel = false
                }
                return
            case .model:
                store.actionError[session.id] = "Use the model picker, or send /model <name>."
                return
            case .sideChat, .message:
                break
            }
        }
        // Files named with @ in the editor, plus structured @thread/@project/#PR
        // references expanded by the daemon before delivery.
        var mentionRefs: [MentionRef] = []
        if let mentions {
            let resolved = mentions.resolveWithReferences(text, folder: session.cwd)
            text = resolved.text
            mentionRefs = resolved.references
        }
        composer.sending = true
        onFollowEnd()
        let images = Attachments.encoded(composer.attachments)
        let files = composer.attachments.compactMap(\.file)
        Task {
            // Files are named ahead of the words, as the phone sends them.
            var references: [String] = []
            for file in files {
                switch await fileReference(file) {
                case .success(let path): references.append("@" + path)
                case .failure(let problem):
                    store.actionError[session.id] = problem.message
                    composer.sending = false
                    return
                }
            }
            // A slash command has to come first to be one: quotes wait.
            let quoted = text.hasPrefix("/") ? [] : quotes.wrappedValue
            let words = ReplyQuotes.message(quotes: quoted, words: text)
            let message = references.isEmpty ? words
                : references.joined(separator: " ") + (words.isEmpty ? "" : "\n\n" + words)
            if let staged = store.pendingProviderSwitch[session.id], staged.kind != session.kind {
                if let problem = await store.switchAgent(
                    from: session.id,
                    to: staged.kind,
                    model: staged.model,
                    prompt: message,
                    images: images,
                    references: mentionRefs
                ) {
                    store.actionError[session.id] = problem
                } else {
                    composer.draft = ""
                    composer.attachments = []
                    if !quoted.isEmpty { quotes.wrappedValue = [] }
                }
            } else if store.revivable(session) {
                if let problem = await store.revive(session.id, with: message, images: images, references: mentionRefs) {
                    store.actionError[session.id] = problem
                } else {
                    composer.draft = ""
                    composer.attachments = []
                    if !quoted.isEmpty { quotes.wrappedValue = [] }
                }
            } else if await store.send(message, images: images, references: mentionRefs, to: session.id) {
                composer.draft = ""
                composer.attachments = []
                if !quoted.isEmpty { quotes.wrappedValue = [] }
            }
            composer.sending = false
        }
    }

    /// How the agent is given a file: by its own path, which it reads where
    /// it is; or, when that path can't follow an "@" as one word, by the path
    /// of a copy the daemon keeps.
    private func fileReference(_ url: URL) async -> Result<String, TerminalProblem> {
        if !url.path.contains(where: \.isWhitespace) { return .success(url.path) }
        return await store.keepFile(url, for: session.id)
    }
}

/// Made again whenever any agent's session changes, as the view around it
/// reads them all; drawn again only when its own agent changed in what it
/// shows. Drawn each time, its message box, panels and workspace card were
/// remade for news of other agents, and for its own agent's every step:
/// when it last did something, which the panels that refresh by it read
/// from the store's AgentActivity instead.
extension AgentThreadView: Equatable {
    nonisolated static func == (lhs: AgentThreadView, rhs: AgentThreadView) -> Bool {
        lhs.inPanel == rhs.inPanel && lhs.isSideChat == rhs.isSideChat
            && lhs.reviewing == rhs.reviewing && lhs.session.identical(besidesActivityTo: rhs.session)
    }
}

/// The thread's name and where it works, in the title bar. Clicking the
/// name renames the session in place: Return keeps it, Escape or clicking
/// away leaves it as it was.
private struct ThreadTitle: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    /// Goes up to rename it, from the task bar's menu.
    var renameTick = 0
    @State private var editing = false
    @State private var name = ""
    @State private var hovering = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            let _ = ProjectPrefs.shared.revision
            if editing {
                TextField("Name", text: $name)
                    .textFieldStyle(.plain)
                    .font(TextStyle.title)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .frame(width: 320)
                    .background(Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Palette.working.opacity(0.6)))
                    .focused($focused)
                    .onSubmit(save)
                    .onExitCommand { editing = false }
                    .onChange(of: focused) { _, now in
                        if !now { editing = false }
                    }
            } else {
                // The state rides beside the name, rather than at the end of
                // the buttons.
                HStack(spacing: 6) {
                    Button(action: begin) {
                        Text(session.name)
                            .font(Look.site ? Fonts.heading(15) : TextStyle.bodyMedium)
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(hovering ? Palette.fill : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering = $0 }
                    .help(session.originalName.map { "Click to rename · renamed from “\($0)”" } ?? "Click to rename")
                    .accessibilityLabel("Rename \(session.name)")
                    if let label = AgentThreadView.stateLabel(session) {
                        Text(label.text)
                            .font(TextStyle.label)
                            .foregroundStyle(Palette.muted)
                            .padding(.horizontal, 7)
                            .frame(height: 18)
                            .background(Palette.fill, in: Capsule())
                            .fixedSize()
                            .help(label.help)
                    }
                }
            }
            // The project's name (the user's, when they gave one), and the
            // copy's after it.
            Text(ProjectGroups.project(of: session.cwd).name + (Worktrees.worktreeName(of: session.cwd).map { " · " + $0 } ?? ""))
                .font(Look.site ? Fonts.sans(12.5) : TextStyle.caption)
                .foregroundStyle(Palette.faint)
                .lineLimit(1)
                .padding(.leading, 2)
        }
        .contextMenu {
            Button("Rename…", action: begin)
            if let own = session.originalName {
                Button("Reset name to “\(own)”") {
                    Task { await store.rename(session.id, to: "") }
                }
            }
        }
        .onChange(of: session.id) { _, _ in editing = false }
        .onChange(of: renameTick) { _, _ in begin() }
    }

    private func begin() {
        name = session.name
        editing = true
        focused = true
    }

    private func save() {
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        editing = false
        guard !new.isEmpty, new != session.name else { return }
        Task { await store.rename(session.id, to: new) }
    }
}

/// In place of the message box for a session started in a terminal, that
/// Agentman can take over so it is messaged here.
private struct TakeOverBar: View {
    let session: Session
    let moving: Bool
    let takeOver: () -> Void

    var body: some View {
        let working = session.state == .busy || session.question != nil || moving
        HStack(spacing: 12) {
            Image(systemName: "eye")
                .foregroundStyle(Palette.muted)
            VStack(alignment: .leading, spacing: 2) {
                Text("You're watching this session")
                    .font(TextStyle.captionMedium)
                    .foregroundStyle(Palette.text)
                Text(working ? "Running in Terminal. You can take over once this turn finishes."
                             : "Running in Terminal. Take over to message it here (closes its terminal window).")
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
            }
            Spacer()
            Button("Take Over…", action: takeOver)
                .buttonStyle(.brand)
                .disabled(working)
        }
        .padding(14)
        .edged(18, depth: 3)
    }
}

/// Over the message box of a session that isn't running: that writing to it
/// starts it again, and the way to start it without.
struct RestingNote: View {
    let session: Session
    let resuming: Bool
    let resume: () -> Void

    var body: some View {
        HStack(spacing: 7) {
            if session.isPaused { PausedMark() }
            Text(session.isPaused ? "Paused. Send a message to continue." : "Ended. Send a message to continue.")
                .font(TextStyle.caption)
                .foregroundStyle(Palette.muted)
            Spacer(minLength: 8)
            if resuming {
                ProgressView().controlSize(.small)
            } else {
                Button("Resume without a message", action: resume)
                    .buttonStyle(.plain)
                    .font(TextStyle.captionMedium)
                    .foregroundStyle(Palette.textSecondary)
                    .help("Start the agent again and leave it waiting")
            }
        }
        .frame(height: 20)
        .padding(.horizontal, 14)
        .padding(.bottom, 7)
        .accessibilityElement(children: .contain)
    }
}

/// Two bars: a session that stopped with the Mac, and can be carried on.
struct PausedMark: View {
    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<2, id: \.self) { _ in Capsule().frame(width: 2, height: 8) }
        }
        .foregroundStyle(Palette.muted)
        .accessibilityElement()
        .accessibilityLabel("Paused")
    }
}

/// In place of the message box for a session that has ended.
struct ResumeBar: View {
    let session: Session
    let resuming: Bool
    /// Ended here but running on in a terminal the user opened: there is
    /// nothing to resume, and resuming would start a second copy.
    var stillRunning = false
    let resume: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: stillRunning ? "terminal" : "moon.zzz")
                .foregroundStyle(Palette.muted)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(stillRunning ? "Removed from list" : "This session has ended")
                    .font(TextStyle.captionMedium)
                    .foregroundStyle(Palette.text)
                Text(stillRunning ? "Still running in your terminal. Reply there to continue."
                     : "Session ended. Resume to continue this conversation.")
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if !stillRunning {
                Button(action: resume) {
                    if resuming { ProgressView().controlSize(.small) } else { Text("Resume") }
                }
                .buttonStyle(.brand)
                .disabled(resuming)
            }
        }
        .padding(14)
        .edged(18, depth: 3)
    }
}

/// The dev servers an agent runs: open one here, share a link to it, or
/// stop it.
struct ServersMenu: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    let servers: [Server]
    var openPreview: ((URL) -> Void)? = nil
    @State private var open = false
    @State private var stopping: Server?
    @State private var hovering = false

    var body: some View {
        DropMenu(open: $open, edge: .trailing, width: 276) {
            serverLabel
        } header: {
            DropMenuHeader(
                eyebrow: servers.count == 1 ? "Live Dev Server" : "Live Dev Servers",
                title: servers.count == 1 ? Self.heading(servers[0]) : "\(servers.count) running servers"
            ) {
                Circle()
                    .fill(Palette.ok)
                    .frame(width: 8, height: 8)
            } trailing: {
                MenuHeaderPill(text: ports, dot: Palette.ok, tint: Palette.ok)
            }
        } content: {
            ForEach(Array(servers.enumerated()), id: \.element.id) { index, server in
                if index > 0 { DropMenuDivider() }
                serverSection(server, showHeading: servers.count > 1)
            }
        }
        .fixedSize()
        .onHover { hovering = $0 }
        .accessibilityLabel("Dev servers, " + ports)
        .help("Dev servers · " + ports)
        .confirmationDialog(
            stopping.map { "Stop the server on port " + String($0.port) + "?" } ?? "",
            isPresented: Binding(get: { stopping != nil }, set: { if !$0 { stopping = nil } })
        ) {
            Button("Stop server", role: .destructive) {
                if let server = stopping {
                    Task { store.actionError[session.id] = await store.stopServer(session.id, port: server.port) }
                }
                stopping = nil
            }
            Button("Cancel", role: .cancel) { stopping = nil }
        } message: {
            Text("Stops the process permanently. It cannot be restarted from Agentman.")
        }
    }

    @ViewBuilder private func serverSection(_ server: Server, showHeading: Bool) -> some View {
        let browserLabel = openPreview == nil ? "Open in browser" : "Open in external browser"
        if showHeading {
            DropMenuSection(Self.heading(server))
        }
        if let openPreview {
            DropMenuRow("Open in Preview", glyph: .globe) {
                if let url = URL(string: "http://localhost:\(server.port)") { openPreview(url) }
            }
        }
        DropMenuRow(browserLabel, glyph: .externalLink) {
            if let url = URL(string: "http://localhost:\(server.port)") { NSWorkspace.shared.open(url) }
        }
        if let link = server.link {
            DropMenuRow("Copy share link", glyph: .copy) { copy(link) }
            DropMenuRow("Stop sharing", glyph: .eyeOff) { store.unshareServer(session.id, port: server.port) }
        } else {
            DropMenuRow("Share a link…", glyph: .link) { share(server) }
        }
        DropMenuDivider()
        DropMenuRow("Stop server…", glyph: .xCircle, role: .destructive) { stopping = server }
    }

    private var ports: String { servers.map { ":" + String($0.port) }.joined(separator: ", ") }

    private var serverLabel: some View {
        let caption = servers.count == 1 ? ":" + String(servers[0].port) : "\(servers.count)"
        return HStack(spacing: 5) {
            VectorIcon(glyph: .globe, size: 14, weight: .duotone)
                .foregroundStyle(Palette.ok)
            Text(caption)
        }
        .font(Fonts.mono(11.5, .medium))
        .foregroundStyle(hovering ? Palette.text : Palette.textSecondary)
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(hovering ? Palette.fill.opacity(0.55) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
    }

    /// A server as its menu section names it: its page's title, or its
    /// program, and its port, written as a port rather than a number.
    static func heading(_ server: Server) -> String {
        let port = ":" + String(server.port)
        if let title = server.title, !title.isEmpty { return title + " · " + port }
        if let command = server.command, !command.isEmpty { return port + " · " + command }
        return port
    }

    private func share(_ server: Server) {
        Task {
            do {
                let link = try await store.shareServer(session.id, port: server.port)
                copy(link)
                store.actionError[session.id] = nil
            } catch {
                store.actionError[session.id] = error.localizedDescription
            }
        }
    }

    private func copy(_ link: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(link, forType: .string)
    }
}

/// A plan waiting for the user's review, over the thread.
private struct ReviewBar: View {
    let count: Int
    let agent: String
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "list.bullet.clipboard")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.needsYouText)
                Text(count == 1 ? "\(agent) wants you to review a plan" : "\(agent) wants you to review \(count) documents")
                    .font(TextStyle.captionMedium)
                    .foregroundStyle(Palette.text)
                Spacer()
                Text("Review")
                    .font(TextStyle.captionMedium)
                    .foregroundStyle(Palette.needsYouText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(Palette.needsYouWash, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.needsYouEdge))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// "4 files changed", over a thread, opening the agent's changes.
private struct ChangedBar: View {
    let count: Int
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.working)
                Text("\(count) file\(count == 1 ? "" : "s") changed")
                    .font(TextStyle.captionMedium)
                    .foregroundStyle(Palette.text)
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .edged(10, depth: 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("See what changed")
    }
}

/// What a step ran and what came of it: its command, then its output, in a
/// box that scrolls when long.
private struct StepDetail: View {
    let command: String?
    let output: String?
    var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let command, !command.isEmpty {
                Text(command)
                    .font(Fonts.mono(11.5))
                    .foregroundStyle(Palette.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let output = output?.trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty, output != "[image]",
               case let diff = output.contains("@@ -") ? DiffRow.parse(output) : [], !diff.isEmpty {
                // An edit's output is the change it made, read as one.
                DiffView(rows: diff, path: Self.inferredDiffPath(command: command, output: output))
                    .frame(height: min(220, CGFloat(diff.count) * 17 + 16))
                    .background(Palette.toolWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            } else if let output = output?.trimmingCharacters(in: .whitespacesAndNewlines), !output.isEmpty, output != "[image]" {
                ScrollView(showsIndicators: false) {
                    Text(output)
                        .font(Fonts.mono(11))
                        .foregroundStyle(failed ? Palette.errorText : Palette.muted)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                }
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
                .background(Palette.toolWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
    }

    private static func inferredDiffPath(command: String?, output: String) -> String? {
        for line in output.split(separator: "\n", maxSplits: 6) {
            if line.hasPrefix("+++ ") || line.hasPrefix("--- ") {
                var candidate = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                if candidate.hasPrefix("a/") || candidate.hasPrefix("b/") {
                    candidate = String(candidate.dropFirst(2))
                }
                if candidate != "/dev/null", CodeHighlighter.language(for: candidate) != nil {
                    return candidate
                }
            }
        }
        if let command {
            for token in command.split(whereSeparator: { $0.isWhitespace }) {
                let cleaned = String(token).trimmingCharacters(in: CharacterSet(charactersIn: "\"'`,:;()[]"))
                if CodeHighlighter.language(for: cleaned) != nil {
                    return cleaned
                }
            }
        }
        return nil
    }
}

/// An agent with nothing to show yet.
private struct EmptyThread: View {
    let session: Session

    var body: some View {
        VStack(spacing: 10) {
            AgentMark(kind: session.kind, size: 28)
                .opacity(0.9)
            Text("No messages yet")
                .font(TextStyle.bodyMedium)
                .foregroundStyle(Palette.textSecondary)
            Text(session.canReceive ? "Messages and replies will appear here." : "Conversation output will appear here as the agent works.")
                .font(TextStyle.caption)
                .foregroundStyle(Palette.muted)
        }
        .allowsHitTesting(false)
    }
}

struct StateChip: View {
    let state: SessionState

    var body: some View {
        Text(name)
            .font(TextStyle.label)
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(background, in: Capsule())
    }

    private var name: String {
        switch state {
        case .waitingInput: "Needs you"
        case .busy: "Working"
        case .idle: "Idle"
        case .ended, .unknown: "Ended"
        }
    }

    private var foreground: Color {
        switch state {
        case .waitingInput: Palette.needsYouText
        case .busy: Palette.workingText
        default: Palette.muted
        }
    }

    private var background: Color {
        switch state {
        case .waitingInput: Palette.needsYouWash
        case .busy: Palette.workingWash
        default: Palette.fill
        }
    }
}

/// One entry in a conversation.
struct MessageRow: View {
    let message: Message
    @Environment(\.findMarks) private var marks
    @Environment(\.liveLimitNotice) private var liveLimit

    var body: some View {
        content.environment(\.findHighlight, highlight)
    }

    /// The find bar's words, when it is open, and whether this is the
    /// match it shows.
    private var highlight: FindHighlight? {
        guard let marks, !marks.words.isEmpty else { return nil }
        return FindHighlight(words: marks.words, current: marks.current == message.id)
    }

    @ViewBuilder private var content: some View {
        switch message.role {
        case .user:
            if let text = message.text, MessageRow.isCompactionSummary(text) {
                FoldedText(label: "Earlier conversation summary", text: text)
            } else {
                let sent = SentMessage(message.text ?? "", attached: message.images ?? [])
                VStack(alignment: .trailing, spacing: 8) {
                    if !sent.images.isEmpty {
                        SentFiles(paths: sent.images)
                    }
                    if !sent.files.isEmpty {
                        SentFileChips(paths: sent.files)
                    }
                    if sent.handoff != nil || !sent.references.isEmpty {
                        HStack(spacing: 6) {
                            if let handoff = sent.handoff {
                                SentHandoffChip(handoff: handoff)
                            }
                            if !sent.references.isEmpty {
                                SentReferenceChips(references: sent.references)
                            }
                        }
                    }
                    if !sent.text.isEmpty {
                        HStack {
                            Spacer(minLength: 80)
                            QuotedMessage(text: sent.text) { LongText(text: $0) }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 12)
                                .modifier(SentBubble())
                                .contextMenu {
                                    Button("Copy") { Clipboard.copy(sent.text) }
                                }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        case .assistant:
            AgentReply(text: message.text ?? "")
                .opacity(message.isSidechain == true ? 0.6 : 1)
        case .tool:
            ToolRun(calls: [message])
        case .system:
            if message.notice == "handoff" {
                HandoffTimelineDivider(text: message.text ?? "Switched provider", handoff: message.handoff)
            } else if message.notice == "limit", message.id != liveLimit {
                // Over now: a line in the thread, as a compaction is.
                Text("Usage limit reached")
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.faint)
                    .frame(maxWidth: .infinity)
                    .help(message.text ?? "")
            } else if let notice = message.notice, notice == "limit" || notice == "error" {
                TurnNotice(text: message.text ?? "", limit: notice == "limit")
            } else {
                Text(message.text ?? "")
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.faint)
                    .frame(maxWidth: .infinity)
            }
        }
    }
}

/// How a turn ended when it didn't end with a reply: the plan's usage ran
/// out, or the agent's service refused it. Said plainly where the reply
/// would be, so a thread that stops there isn't taken for one still going.
struct TurnNotice: View {
    let text: String
    let limit: Bool

    /// The limit notice that still holds: the newest, while the agent is
    /// out of usage. Once the limit resets or a turn starts, none does.
    static func live(in messages: [Message], limit: AgentLimit?) -> String? {
        guard limit != nil else { return nil }
        return messages.last(where: { $0.notice == "limit" })?.id
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: limit ? "gauge.with.dots.needle.100percent" : "exclamationmark.triangle")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.error)
            VStack(alignment: .leading, spacing: 3) {
                Text(limit ? "Out of usage" : "Turn failed")
                    .font(Fonts.sans(13, .medium))
                    .foregroundStyle(Palette.errorText)
                Text(text)
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.textSecondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(Palette.errorWash, in: RoundedRectangle(cornerRadius: Look.site ? 12 : 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: Look.site ? 12 : 10, style: .continuous)
            .strokeBorder(Palette.error.opacity(0.25)))
        .frame(maxWidth: .infinity, alignment: .leading)
        .contextMenu {
            Button("Copy") { Clipboard.copy(text) }
        }
        .accessibilityElement(children: .combine)
    }
}

extension MessageRow {
    /// The summary Claude Code writes when it compacts a conversation, which
    /// arrives as a message from the user. Newer versions put a note or two
    /// before it, opening with a tag such as
    /// <artifact-content-authored-by-others/>.
    static func isCompactionSummary(_ text: String) -> Bool {
        let opening = "This session is being continued from a previous conversation"
        if text.hasPrefix(opening) { return true }
        return text.hasPrefix("<") && text.prefix(2000).contains("\n" + opening)
    }
}

/// A user's message, clipped to a few lines when it is long, with the way
/// to read the rest.
private struct LongText: View {
    @Environment(\.threadFolder) private var folder
    @Environment(\.threadSkills) private var skills
    @Environment(\.findHighlight) private var highlight
    let text: String
    @State private var open = false
    private var long: Bool { text.count > 700 || text.filter(\.isNewline).count > 10 }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TaggedText(text: text, folder: folder, skills: skills, lineLimit: long && !open ? 8 : nil)
            if long {
                Button(open ? "Show less" : "Show more") {
                    withAnimation(.easeOut(duration: 0.15)) { open.toggle() }
                }
                .buttonStyle(.link)
                .font(TextStyle.caption)
            }
        }
        // The match shown may be past the lines a long message shows.
        .onChange(of: highlight?.current == true, initial: true) { _, current in
            if current, long { open = true }
        }
    }
}

/// Text that rarely needs reading, folded into one quiet line.
private struct FoldedText: View {
    let label: String
    let text: String
    @State private var open = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { open.toggle() }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: "text.alignleft")
                        .font(.system(size: 10, weight: .medium))
                    Text(label)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .font(TextStyle.caption)
                .foregroundStyle(Palette.muted)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                Text(text)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.textSecondary)
                    .textSelection(.enabled)
                    .padding(12)
                    .background(Palette.fill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }
}

/// What a thread shows: messages, with runs of tool calls folded into one
/// line each.
enum ThreadItem: Identifiable {
    case message(Message)
    /// A run of tool calls, with what the agent said just before it.
    case tools([Message], said: String)
    /// An image the agent read, shown as a thumbnail rather than its path.
    case image(Message, path: String)
    /// Images read one after another: one run, the pictures side by side.
    case images([Message], paths: [String], said: String)
    /// A turn that has been followed by another: how long the agent took,
    /// and how many steps it took.
    case worked(after: String, seconds: Int, steps: Int)

    /// Stable row identity: for a run of tool calls or images, the first call's
    /// ID so expanding a run stays open as new calls arrive while the agent works.
    var id: String {
        switch self {
        case .message(let message), .image(let message, _): message.id
        case .tools(let calls, _), .images(let calls, _, _): calls.first?.id ?? ""
        case .worked(let after, _, _): "worked-" + after
        }
    }

    /// Finds the row ID containing `messageId`, including any call folded
    /// inside a multi-call tool or image run.
    static func itemID(containing messageId: String, in items: [ThreadItem]) -> String {
        for item in items {
            switch item {
            case .message(let m), .image(let m, _):
                if m.id == messageId { return item.id }
            case .tools(let calls, _), .images(let calls, _, _):
                if calls.contains(where: { $0.id == messageId }) { return item.id }
            case .worked:
                break
            }
        }
        return messageId
    }

    /// The pictures the agent looked at, in order, each once: what the
    /// image viewer's arrows go through.
    static func pictures(in items: [ThreadItem]) -> [String] {
        var seen = Set<String>()
        var paths: [String] = []
        for item in items {
            switch item {
            case .image(_, let path): if seen.insert(path).inserted { paths.append(path) }
            case .images(_, let run, _): for path in run where seen.insert(path).inserted { paths.append(path) }
            default: break
            }
        }
        return paths
    }

    /// One request and the agent's work on it.
    struct Turn {
        var start: Message?
        var last: Message?
        /// The tools it used.
        var steps = 0

        mutating func add(_ message: Message) {
            if message.startsTurn {
                start = message
            } else if start != nil, message.role != .system {
                last = message
                if message.role == .tool { steps += 1 }
            }
        }

        /// How long the agent took, to the second; nil before it has done
        /// anything, or for a turn too short to mention.
        var seconds: Int? {
            guard let start, let last else { return nil }
            let seconds = Int((last.ts - start.ts) / 1000)
            return seconds >= 1 ? seconds : nil
        }
    }

    /// The latest turn, for the line under the conversation.
    static func latestTurn(in messages: [Message]) -> Turn {
        var turn = Turn()
        for message in messages {
            if message.role == .system && message.notice == "handoff" {
                turn = Turn()
                continue
            }
            if message.startsTurn { turn = Turn() }
            turn.add(message)
        }
        return turn
    }

    /// The picture a read opened: from its summary, which names what it
    /// read. Only a read with no summary is looked for in its text, since a
    /// file's text is what is in it: a README mentioning a screenshot is
    /// still a README read.
    static func picture(read message: Message) -> String? {
        if let summary = message.tool?.summary { return ImageThumbnail.imageFile(inSummary: summary) }
        return ImageThumbnail.imagePath(in: message.text ?? "")
    }

    static func items(from messages: [Message]) -> [ThreadItem] {
        var items: [ThreadItem] = []
        var run: [Message] = []
        var pictures: [(message: Message, path: String)] = []
        var said = ""
        var turn = Turn()
        func flush() {
            if !run.isEmpty {
                items.append(.tools(run, said: said))
                run = []
            }
        }
        func flushPictures() {
            if pictures.count == 1, let only = pictures.first {
                items.append(.image(only.message, path: only.path))
            } else if pictures.count > 1 {
                items.append(.images(pictures.map(\.message), paths: pictures.map(\.path), said: said))
            }
            pictures = []
        }
        for message in messages {
            // Never render a withdrawn streaming preview or let it split a tool run.
            if AgentsStore.isWithdrawn(message) {
                continue
            }
            // A provider handoff divider ends the outgoing provider's turn so
            // its elapsed-time/step summary sits above the divider, never below.
            if message.role == .system && message.notice == "handoff" {
                flush()
                flushPictures()
                if let seconds = turn.seconds, let start = turn.start {
                    items.append(.worked(after: start.id, seconds: seconds, steps: turn.steps))
                }
                turn = Turn()
                said = ""
                items.append(.message(message))
                continue
            }
            // The end of a turn, once there's a next one to mark it.
            if message.startsTurn {
                flush()
                flushPictures()
                if let seconds = turn.seconds, let start = turn.start {
                    items.append(.worked(after: start.id, seconds: seconds, steps: turn.steps))
                }
                turn = Turn()
            }
            turn.add(message)
            if message.role == .tool, ToolKind(message.tool?.name) == .read,
               let path = picture(read: message) {
                flush()
                pictures.append((message, path))
            } else if message.role == .tool {
                flushPictures()
                run.append(message)
            } else {
                flush()
                flushPictures()
                if message.role == .assistant { said = message.text ?? "" }
                items.append(.message(message))
            }
        }
        flush()
        flushPictures()
        return items
    }
}

extension Message {
    /// Whether the user asked for something here, which starts a turn.
    var startsTurn: Bool { role == .user && isSidechain != true }
}

/// How long something took, in the fewest words: 12s, 4m 12s, 1h 5m.
enum WorkDuration {
    static func text(_ seconds: Int) -> String {
        if seconds < 60 { return "\(seconds)s" }
        if seconds < 3600 { return seconds % 60 == 0 ? "\(seconds / 60)m" : "\(seconds / 60)m \(seconds % 60)s" }
        let minutes = seconds / 60
        return minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m"
    }
}

/// How long the agent took and how many steps, in one small line under its
/// work; or, while it works, how long so far.
struct WorkedLine: View {
    let seconds: Int
    var steps = 0
    var live = false

    var body: some View {
        HStack(spacing: 8) {
            if live { Loader(size: 9) }
            Text(text)
                .font(Look.site ? Fonts.mono(11.5) : TextStyle.caption)
                .monospacedDigit()
                .foregroundStyle(Palette.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    static func stepCount(_ steps: Int) -> String { steps == 1 ? "1 step" : "\(steps) steps" }

    var text: String {
        if live { return "Working for " + WorkDuration.text(seconds) }
        return WorkDuration.text(seconds) + (steps > 0 ? " · " + Self.stepCount(steps) : "")
    }

    private var spoken: String {
        if live { return text }
        return "Worked for " + WorkDuration.text(seconds) + (steps > 0 ? ", " + Self.stepCount(steps) : "")
    }
}

/// The latest turn's line: counting while the agent works, and what it came
/// to once it stops. Nothing while it waits on the user.
private struct LatestTurnLine: View {
    @Environment(AgentsStore.self) private var store
    let session: Session

    var body: some View {
        let turn = ThreadItem.latestTurn(in: store.messages[session.id] ?? [])
        if session.state == .busy, let start = turn.start {
            WorkingBlock(session: session, start: start.date)
        } else if session.state != .waitingInput, session.question == nil, let seconds = turn.seconds {
            WorkedLine(seconds: seconds, steps: turn.steps)
        }
    }
}

/// While the agent works, under what it said last: what it's doing now (the
/// step running, or Agentman's word for it), how far through its checklist
/// when it keeps one, how long so far, and the command running. The steps
/// before are in the conversation above; this is only now.
struct WorkingBlock: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    let start: Date

    var body: some View {
        let digest = BoardDigest.make(store.messages[session.id] ?? [])
        let running = digest.steps.last { $0.state == .running }
        let now = store.manager.briefs[session.id]?.now.flatMap { $0.isEmpty ? nil : $0 }
        let title = running?.text ?? now ?? "Working"
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 10) {
                Loader(size: 11)
                Text(title)
                    .font(Fonts.sans(14, .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                if let progress = digest.progress, progress.total > 0 {
                    Text("\(progress.done) of \(progress.total) done")
                        .font(Fonts.sans(13))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .fixedSize()
                }
                Spacer(minLength: 8)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(WorkDuration.text(max(0, Int(context.date.timeIntervalSince(start)))))
                        .font(Fonts.sans(12.5))
                        .monospacedDigit()
                        .foregroundStyle(Palette.faint)
                }
            }
            if running != nil, let command = digest.command {
                HStack(spacing: 8) {
                    Text("$").foregroundStyle(Palette.faint)
                    Text(command).foregroundStyle(Palette.textSecondary).lineLimit(1).truncationMode(.middle)
                }
                .font(Fonts.mono(12))
                .padding(.leading, 21)
                .help(command)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background { RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.fill.opacity(0.6)) }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Working: \(title)")
    }
}

/// Images read one after another: the run's line, and the pictures side by
/// side under it, as Claude's own app shows them.
struct PicturesRun: View {
    let sessionId: String
    let calls: [Message]
    let paths: [String]
    let said: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ToolRun(calls: calls, said: said)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 8) {
                    ForEach(Array(paths.enumerated()), id: \.offset) { _, path in
                        ImageThumbnail(sessionId: sessionId, path: path,
                                       label: "Read " + (path as NSString).lastPathComponent, pictureOnly: true)
                    }
                }
                .padding(.leading, 12)
            }
        }
    }
}

/// A run of tool calls as one quiet line: what was done, in counts, or what
/// is running now. Opened, one tidy row a call.
struct ToolRun: View {
    @Environment(AgentsStore.self) private var store
    let calls: [Message]
    var said = ""
    @State private var open: Bool

    /// Closed, unless asked: a picture of it opened.
    init(calls: [Message], said: String = "", open: Bool = false) {
        self.calls = calls
        self.said = said
        _open = State(initialValue: open)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if calls.count == 1, let call = calls.first {
                ToolCallRow(call: call, pill: true, open: open) { expanded in
                    open = expanded
                }
            } else {
                Button {
                    withAnimation(.easeOut(duration: 0.15)) { open.toggle() }
                } label: {
                    HStack(spacing: 7) {
                        statusIcon
                        Text(summary)
                            .lineLimit(1)
                            .foregroundStyle(Palette.textSecondary)
                        if failures > 0 {
                            Text("· \(failures) failed")
                                .foregroundStyle(Palette.errorText)
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .rotationEffect(.degrees(open ? 90 : 0))
                    }
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
                    .stepPill(open: open)
                }
                .buttonStyle(.plain)
                if open {
                    VStack(alignment: .leading, spacing: 9) {
                        ForEach(calls) { call in
                            ToolCallRow(call: call)
                        }
                    }
                    .padding(.vertical, 2)
                    .stepDetail()
                }
            }
        }
        .toolCard()
        .opacity(calls.allSatisfy { $0.isSidechain == true } ? 0.6 : 1)
        // Once the run has finished, Agentman says what it did and why.
        .task(id: finished ? AgentsStore.toolRunKey(calls) + (store.status == .connected ? "" : "~") : "") {
            guard finished, calls.count > 1 else { return }
            await store.titleTools(calls, said: said)
        }
    }

    private var finished: Bool { !calls.contains { $0.tool?.status == "running" } }

    private var failures: Int { calls.filter { $0.tool?.status == "error" }.count }

    @ViewBuilder private var statusIcon: some View {
        if calls.last?.tool?.status == "running" {
            Loader()
        } else {
            Image(systemName: "wrench.and.screwdriver")
                .font(.system(size: 10, weight: .medium))
        }
    }

    /// What the run did: Agentman's line for it when there is one, its
    /// steps' own words until then, or what is running now.
    private var summary: String {
        if let running = calls.last, running.tool?.status == "running" {
            if let title = running.tool?.title, !title.isEmpty { return title + "…" }
            let kind = ToolKind(running.tool?.name)
            return "\(kind.verb) \(ToolKind.tidy(running.tool?.summary ?? running.text ?? ""))…"
        }
        if let title = store.toolTitle(calls).text, !title.isEmpty {
            return title
        }
        let phrases = Self.phrases(calls.map { ToolKind($0.tool?.name) })
        guard var sentence = phrases.first else { return "Used tools" }
        let rest = phrases.dropFirst().map { $0.prefix(1).lowercased() + $0.dropFirst() }
        if rest.count == 1 {
            sentence += " and " + rest[0]
        } else if rest.count > 1 {
            sentence += ", " + rest.dropLast().joined(separator: ", ") + " and " + rest.last!
        }
        return sentence
    }

    /// Each kind of step once, with how many: tools without a kind of their
    /// own count together ("Used 10 tools"), not one phrase per tool's name.
    nonisolated static func phrases(_ kinds: [ToolKind]) -> [String] {
        var counts: [ToolKind: Int] = [:]
        var order: [ToolKind] = []
        for kind in kinds {
            let kind: ToolKind = if case .other = kind { .other("tool") } else { kind }
            if counts[kind] == nil { order.append(kind) }
            counts[kind, default: 0] += 1
        }
        return order.map { $0.phrase(count: counts[$0] ?? 1) }
    }
}

/// One tool call in a line: what it did in plain words, with the raw
/// command or path a click away.
private struct ToolCallRow: View {
    let call: Message
    /// On its own in the conversation, as a pill; inside an opened run, a
    /// plain row.
    var pill = false
    var onToggle: ((Bool) -> Void)? = nil
    @State private var showRaw: Bool

    init(call: Message, pill: Bool = false, open: Bool = false, onToggle: ((Bool) -> Void)? = nil) {
        self.call = call
        self.pill = pill
        self.onToggle = onToggle
        _showRaw = State(initialValue: open)
    }

    var body: some View {
        if let title = call.tool?.title, !title.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        showRaw.toggle()
                        onToggle?(showRaw)
                    }
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        statusIcon
                        Text(title)
                            .font(TextStyle.caption)
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .modifier(PillIf(pill: pill, open: showRaw))
                }
                .buttonStyle(.plain)
                .help(showRaw ? "Hide the command" : "Show the command")
                if showRaw {
                    if pill {
                        StepDetail(command: call.tool?.summary, output: call.text, failed: call.tool?.status == "error")
                            .stepDetail()
                    } else {
                        StepDetail(command: call.tool?.summary, output: call.text, failed: call.tool?.status == "error")
                            .padding(.leading, 19)
                    }
                }
            }
            .opacity(call.isSidechain == true ? 0.6 : 1)
        } else {
            rawRow
                .modifier(PillIf(pill: pill, open: false))
        }
    }

    @ViewBuilder private var statusIcon: some View {
        let kind = ToolKind(call.tool?.name)
        Group {
            switch call.tool?.status {
            case "running":
                Loader().stepIconBaseline()
            case "error":
                VectorIcon(glyph: .xCircle, size: 13, weight: .duotone).foregroundStyle(Palette.error)
            default:
                AppIcon(symbol: kind.icon, size: 13, weight: .duotone).foregroundStyle(kind.tint)
            }
        }
        .frame(width: 14)
    }

    /// A call from a daemon too old to describe it: its verb and target.
    private var rawRow: some View {
        let kind = ToolKind(call.tool?.name)
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            Group {
                switch call.tool?.status {
                case "running":
                    Loader().stepIconBaseline()
                case "error":
                    VectorIcon(glyph: .xCircle, size: 13, weight: .duotone).foregroundStyle(Palette.error)
                default:
                    AppIcon(symbol: kind.icon, size: 13, weight: .duotone).foregroundStyle(kind.tint)
                }
            }
            .frame(width: 14)
            Text(kind.verb)
                .font(TextStyle.captionMedium)
                .foregroundStyle(Palette.textSecondary)
            let target = ToolKind.tidy(call.tool?.summary ?? call.text ?? "")
            if !target.isEmpty {
                Text(target)
                    .font(Fonts.mono(11.5))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(call.tool?.summary ?? "")
            }
        }
        .opacity(call.isSidechain == true ? 0.6 : 1)
    }
}

extension View {
    /// A tool call's room in the conversation, the width of it.
    func toolCard() -> some View {
        padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A step, closed: a small grey pill, quieter than the reply around it.
    /// A shade deeper while it is open.
    func stepPill(open: Bool) -> some View {
        modifier(StepPill(open: open))
    }

    /// The loader has no text of its own, so beside a step's words it hung
    /// from its top and stretched the pill; its middle sits on the words'.
    func stepIconBaseline() -> some View {
        alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
    }

    /// What an opened step holds, hung under its pill on a thin line.
    func stepDetail() -> some View {
        padding(.leading, 12)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(Palette.line)
                    .frame(width: 1.5)
            }
            .padding(.leading, 12)
    }
}

/// A pill around a step standing on its own; a plain row inside a run.
private struct PillIf: ViewModifier {
    let pill: Bool
    let open: Bool

    func body(content: Content) -> some View {
        if pill {
            content.stepPill(open: open)
        } else {
            content.contentShape(Rectangle())
        }
    }
}

/// What kind of thing a tool call does, by the agent's name for the tool.
enum ToolKind: Hashable {
    case command, read, edit, write, search, web, task, plan, other(String)

    init(_ name: String?) {
        let name = (name ?? "").lowercased()
        switch name {
        case "bash", "shell", "exec_command", "run_shell_command", "local_shell", "terminal", "command": self = .command
        case "read", "read_file", "view", "cat", "notebookread": self = .read
        case "edit", "multiedit", "apply_patch", "str_replace", "str_replace_editor", "notebookedit", "replace": self = .edit
        case "write", "create_file", "write_file": self = .write
        case "grep", "glob", "search", "find", "list", "ls", "codebase_search", "file_search": self = .search
        case "webfetch", "fetch", "websearch", "web_search", "web_fetch": self = .web
        case "task", "agent", "subagent": self = .task
        case "todowrite", "update_plan", "todo_write": self = .plan
        default:
            if name.hasPrefix("mcp__") {
                self = .other(String(name.split(separator: "_").last ?? "tool"))
            } else {
                self = .other(name.isEmpty ? "tool" : name)
            }
        }
    }

    var verb: String {
        switch self {
        case .command: "Ran"
        case .read: "Read"
        case .edit: "Edited"
        case .write: "Wrote"
        case .search: "Searched"
        case .web: "Fetched"
        case .task: "Delegated"
        case .plan: "Planned"
        case .other(let name): "Used " + name
        }
    }

    var icon: String {
        switch self {
        case .command: "terminal"
        case .read: "doc.text"
        case .edit, .write: "pencil"
        case .search: "magnifyingglass"
        case .web: "globe"
        case .task: "person.2"
        case .plan: "checklist"
        case .other: "wrench"
        }
    }

    var tint: Color {
        switch self {
        case .command: Palette.textSecondary
        case .read: Palette.mention
        case .edit, .write: Palette.gitModified
        case .search: Palette.working
        case .web: Palette.ok
        case .task: Palette.skillTag
        case .plan: Palette.prompt
        case .other: Palette.muted
        }
    }

    func phrase(count: Int) -> String {
        let one = count == 1
        switch self {
        case .command: return one ? "Ran a command" : "Ran \(count) commands"
        case .read: return one ? "Read a file" : "Read \(count) files"
        case .edit: return one ? "Edited a file" : "Edited \(count) files"
        case .write: return one ? "Wrote a file" : "Wrote \(count) files"
        case .search: return one ? "Searched once" : "Searched \(count) times"
        case .web: return one ? "Fetched a page" : "Fetched \(count) pages"
        case .task: return one ? "Delegated a task" : "Delegated \(count) tasks"
        case .plan: return "Updated the plan"
        case .other: return one ? "Used a tool" : "Used \(count) tools"
        }
    }

    private static let tmpClaudePattern = try? NSRegularExpression(
        pattern: #"/(?:private/)?tmp/claude-\d+/[^/\s]+/[0-9a-f-]{36}/"#
    )
    private static let homeDirectory = NSHomeDirectory()

    /// A target made readable: home as ~, an agent's own temporary folder
    /// left out (scratchpad/…, tasks/…), and whitespace on one line.
    static func tidy(_ text: String) -> String {
        var text = text.replacingOccurrences(of: homeDirectory, with: "~")
        if text.contains("tmp/claude-"), let regex = tmpClaudePattern {
            let range = NSRange(text.startIndex..., in: text)
            text = regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        }
        return text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }
}

/// A message the agent has not read yet: held until its current step ends,
/// or queued until its turn does.
private struct QueuedBubble: View {
    @Environment(\.threadFolder) private var folder
    @Environment(\.threadSkills) private var skills
    let text: String
    let note: String
    /// Hurries the agent's queue, where the agent can be: Claude Code in
    /// tmux, which reads what it holds on Ctrl-X Ctrl-S.
    var onSendNow: (() async -> Bool)?
    @State private var sending = false

    var body: some View {
        let sent = SentMessage(text)
        let display = sent.text.isEmpty ? (sent.handoff != nil ? "Handing off context…" : text) : sent.text
        HStack {
            Spacer(minLength: 80)
            VStack(alignment: .trailing, spacing: 6) {
                if sent.handoff != nil || !sent.references.isEmpty {
                    HStack(spacing: 6) {
                        if let handoff = sent.handoff {
                            SentHandoffChip(handoff: handoff)
                        }
                        if !sent.references.isEmpty {
                            SentReferenceChips(references: sent.references)
                        }
                    }
                }
                QuotedMessage(text: display) {
                    TaggedText(text: $0, folder: folder, skills: skills, color: Palette.textSecondary, lineSpacing: 0, selectable: false)
                }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Palette.line, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    )
                HStack(spacing: 8) {
                    Text(note)
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.faint)
                    if let onSendNow {
                        Button(sending ? "Sending…" : "Send now") {
                            sending = true
                            Task {
                                _ = await onSendNow()
                                sending = false
                            }
                        }
                        .buttonStyle(.link)
                        .font(TextStyle.caption)
                        .disabled(sending)
                        .help("Send all queued messages now")
                    }
                }
            }
        }
    }
}

/// The box at the foot of a chat. Return sends; Shift-Return starts a new
/// line; it grows to ten lines. With attachments, images can be attached
/// with the button, pasted or dropped, and wait above the words until sent.
struct Composer: View {
    @Environment(\.flatThread) private var flatThread
    @Environment(AgentsStore.self) private var store
    @Environment(\.fileMentions) private var editorMentions
    /// The files for `@`: the editor's, or the thread's own folder's.
    var mentions: FileMentions? = nil
    private var files: FileMentions? { mentions ?? editorMentions }
    @Binding var text: String
    /// Nil for an agent that can't be messaged, so nothing offers images.
    var attachments: Binding<[Attachment]>?
    /// Passages of the conversation going with the message.
    var quotes: Binding<[ReplyQuote]>? = nil
    /// The agent being written to, for its mode and model.
    var session: Session? = nil
    var placeholder: String
    var enabled: Bool
    /// The agent's commands, for `/`, where it takes them.
    var slash: SlashCommands? = nil
    /// Whether bare `⌘S` stashes/restores prompts (disabled inside Editor's panel so `⌘S` saves files).
    var allowCmdSStash = true
    /// Whether the inline provider/model menu lets you switch providers in place.
    var allowProviderSwitch = true
    /// Whether this composer claims initial focus when mounted (disabled for embedded side-chat threads).
    var autofocus = true
    /// Goes up when something wants the cursor here.
    var focusTick = 0
    var onDropTargeted: ((Bool) -> Void)? = nil
    var onSend: () -> Void
    @State private var focused = false
    @State private var confirming: String?
    /// ↑ and ↓: what was said to the agent before.
    @State private var history = PromptHistory()
    @State private var showStashPicker = false
    @State private var statusBanner: String?

    private var canSend: Bool {
        enabled && (!text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(attachments?.wrappedValue.isEmpty ?? true))
    }

    /// What the agent can be switched to, when it offers anything. A model
    /// only with a scope: the agent has to say what a switch touches.
    private var modes: [String] { session?.modes ?? [] }
    private var models: [String] { session?.modelScope == nil ? [] : (session?.models ?? []) }

    private var stagedSwitch: PendingProviderSwitch? {
        session.flatMap { store.pendingProviderSwitch[$0.id] }
    }

    private var confirmingBinding: Binding<Bool> {
        Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })
    }

    private var confirmingTitle: String {
        confirming.map { "Switch to \(SessionLabels.model($0))?" } ?? ""
    }

    var body: some View {
        composerCard
            .task(id: session?.id) {
                history.sessionId = session?.id
                history.loaded = { [store] in store.loadedPrompts($0) }
                history.fetch = { [store] in await store.olderPrompts($0, before: $1) }
            }
            .onChange(of: quotes?.wrappedValue.count ?? 0) { before, now in
                if now > before { focused = true }
            }
            .onChange(of: focusTick) { _, _ in focused = true }
            .onChange(of: store.composerFocusTick) { _, _ in
                if session != nil, autofocus { focused = true }
            }
            .onChange(of: text) { _, _ in
                if showStashPicker { showStashPicker = false }
            }
            .onChange(of: focused) { _, now in
                if !now, showStashPicker { showStashPicker = false }
            }
            .confirmationDialog(confirmingTitle, isPresented: confirmingBinding) {
                Button("Switch") {
                    if let value = confirming { Task { await apply(model: true, value) } }
                    confirming = nil
                }
                Button("Cancel", role: .cancel) { confirming = nil }
            } message: {
                if let value = confirming, let session {
                    Text("\(SessionLabels.model(value)) also becomes the default model for new \(AgentName.of(session.kind)) sessions on your Mac.")
                }
            }
    }

    private var composerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let session, let staged = stagedSwitch {
                StagedProviderBanner(currentKind: session.kind, target: staged) {
                    store.stageProviderSwitch(for: session.id, to: nil)
                }
                .padding(.horizontal, 4)
                .padding(.top, -2)
                .transition(.opacity)
            }
            if let attachments, !attachments.wrappedValue.isEmpty {
                AttachmentStrip(attachments: attachments)
                    .padding(.leading, 5)
                    .padding(.top, -4)
            }
            if let quotes, !quotes.wrappedValue.isEmpty {
                QuoteStrip(quotes: quotes)
                    .padding(.horizontal, 5)
                    .padding(.top, -2)
            }
            MessageField(
                text: $text,
                placeholder: placeholder,
                enabled: enabled,
                focused: $focused,
                autofocus: autofocus,
                onSubmit: { if canSend { sendNow() } },
                onImages: attachments == nil ? nil : { add($0) },
                onDropTargeted: onDropTargeted,
                mentions: files,
                slash: slash,
                history: session?.canReceive == true ? history : nil,
                onStash: { handleStashShortcut() },
                allowCmdSStash: allowCmdSStash && !flatThread,
                onLargePaste: attachments == nil ? nil : { handleLargePaste($0) }
            )
            .opacity(enabled ? 1 : 0.6)
            .fixedSize(horizontal: false, vertical: true)
            .frame(minHeight: 36, alignment: .topLeading)
            .padding(.horizontal, 5)
            // The things to do with a message, under it: attach on the left,
            // what the agent runs as, then send on the right.
            composerControls
        }
        // The text 13 points in from the box's edge and 10 down: room
        // enough, as Agentman's own box has.
        .padding(.horizontal, 8)
        .padding(.top, 10)
        .padding(.bottom, 8)
        // A click on the card around the text, not on a control, goes to
        // the text.
        .background {
            // Beside the code, flat with a light line, as the board draws it.
            if flatThread, Look.site {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(EditorInk.code)
                    .onTapGesture { if enabled { focused = true } }
            } else {
                RoundedRectangle(cornerRadius: 18, style: .continuous).hardShadowFill(Palette.surface, shadow: Palette.edge, depth: 4)
                    .onTapGesture { if enabled { focused = true } }
            }
        }
        .overlay(
            flatThread && Look.site
                ? RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(focused ? Palette.faint : EditorInk.line, lineWidth: 1)
                : RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Look.site ? Palette.edge : (focused ? Palette.fillStrong : Palette.line), lineWidth: Look.site ? 2 : Palette.edgeWidth)
        )
        // The commands for `/`, files/threads/PRs for `@`/`#`, and stashed prompts above the box.
        .overlay(alignment: .top) {
            composerTopPopover
        }
    }

    @ViewBuilder private var composerTopPopover: some View {
        if let slash, slash.isOpen {
            SlashList(slash: slash)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 6)
                .frame(height: 0, alignment: .bottom)
        } else if let files, files.isShown {
            // Hung from the box's top edge, rising from it.
            MentionList(mentions: files)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 6)
                .frame(height: 0, alignment: .bottom)
        } else if showStashPicker {
            PromptStashPopover(
                stash: PromptStash.shared,
                restore: { entry in restoreStash(entry.id) },
                dismiss: { showStashPicker = false }
            )
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 6)
            .frame(height: 0, alignment: .bottom)
        }
    }

    @ViewBuilder private var composerControls: some View {
        HStack(spacing: 6) {
            if let attachments {
                Button(action: attach) {
                    VectorIcon(glyph: .paperclip, size: 17, weight: .bold)
                        .foregroundStyle(Palette.textSecondary)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!enabled || attachments.wrappedValue.count >= Attachments.maxCount)
                .help("Attach images or files (pastes ≥32 KB attach automatically)")
            }
            if !PromptStash.shared.entries.isEmpty {
                Button {
                    showStashPicker.toggle()
                } label: {
                    HStack(spacing: 4) {
                        VectorIcon(glyph: .stash, size: 14, weight: .duotone)
                            .foregroundStyle(Palette.gitModified)
                        Text("\(PromptStash.shared.entries.count)")
                            .font(Fonts.mono(10.5))
                    }
                    .foregroundStyle(showStashPicker ? Palette.text : Palette.muted)
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(showStashPicker ? Palette.fill : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Stashed prompts (\(allowCmdSStash && !flatThread ? "⌘S" : "⇧⌘S"))")
            }
            if let banner = statusBanner {
                Text(banner)
                    .font(Fonts.sans(11))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .transition(.opacity)
            }
            if !modes.isEmpty, let session {
                // Muse's mode is its reasoning effort, unknown until set.
                switchMenu(values: modes, current: session.mode, label: SessionLabels.mode,
                           unset: session.kind == "muse" ? "Effort" : "Choose",
                           help: session.kind == "muse" ? "Change reasoning effort" : "Switch mode") { value in
                    Task { await apply(model: false, value) }
                }
            }
            Spacer(minLength: 8)
            if let session {
                ProviderModelMenu(
                    session: session,
                    enabled: enabled,
                    staged: stagedSwitch,
                    allowProviderSwitch: allowProviderSwitch,
                    selectModel: { value in
                        if session.modelScope == "default" {
                            confirming = value
                        } else {
                            Task { await apply(model: true, value) }
                        }
                    },
                    stageProvider: { kind in
                        store.stageProviderSwitch(for: session.id, to: kind)
                        if kind != nil { focused = true }
                    }
                )
            }
            if attachments != nil {
                VoiceButton(enabled: enabled, onText: { spoken in
                    text = text.adding(spoken: spoken)
                    focused = true
                }, onProblem: { problem in
                    if let id = session?.id { store.actionError[id] = problem }
                })
            }
            sendButton
        }
    }

    private func handleStashShortcut() -> Bool {
        let currentAttachments = attachments?.wrappedValue ?? []
        let currentQuotes = quotes?.wrappedValue ?? []
        let hasContent = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !currentAttachments.isEmpty
            || !currentQuotes.isEmpty
        if hasContent {
            if PromptStash.shared.stash(text: text, attachments: currentAttachments, quotes: currentQuotes, sessionId: session?.id) != nil {
                text = ""
                attachments?.wrappedValue = []
                quotes?.wrappedValue = []
                history.reset()
                showStashPicker = false
                flashStatus("Prompt stashed · \(allowCmdSStash && !flatThread ? "⌘S" : "⇧⌘S") to restore")
                return true
            }
            return false
        }
        let count = PromptStash.shared.entries.count
        if count == 1 {
            restoreStash(nil)
            return true
        } else if count > 1 {
            showStashPicker.toggle()
            return true
        }
        return false
    }

    private func restoreStash(_ id: UUID?) {
        let currentAttachments = attachments?.wrappedValue ?? []
        let currentQuotes = quotes?.wrappedValue ?? []
        let hasExisting = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !currentAttachments.isEmpty
            || !currentQuotes.isEmpty
        guard let restored = PromptStash.shared.pop(id) else { return }
        if hasExisting {
            PromptStash.shared.stash(text: text, attachments: currentAttachments, quotes: currentQuotes, sessionId: session?.id)
        }
        text = restored.text
        if let attachments {
            attachments.wrappedValue = restored.attachments
        }
        if let quotes {
            quotes.wrappedValue = restored.quotes
        }
        history.reset()
        focused = true
        flashStatus(hasExisting ? "Swapped with stashed prompt" : "Restored stashed prompt")
    }

    private func handleLargePaste(_ pasted: String) -> Bool {
        guard let attachments, attachments.wrappedValue.count < Attachments.maxCount,
              let file = Attachments.make(pastedText: pasted) else { return false }
        add([file])
        let kb = max(1, (pasted.utf8.count + 512) / 1024)
        flashStatus("Attached \(kb) KB paste as file (⇧⌘V pastes inline)")
        return true
    }

    private func flashStatus(_ message: String) {
        statusBanner = message
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            if statusBanner == message { statusBanner = nil }
        }
    }

    private func switchMenu(values: [String], current: String?, label: @escaping (String) -> String,
                            unset: String = "Choose", help: String,
                            choose: @escaping (String) -> Void) -> some View {
        ComposerSwitchMenu(
            values: values,
            current: current,
            label: label,
            unset: unset,
            eyebrow: unset == "Effort" ? "Reasoning Effort" : "Mode",
            help: help,
            enabled: enabled,
            choose: choose
        )
    }

    private func apply(model: Bool, _ value: String) async {
        guard let session else { return }
        let problem = await store.switchSession(session.id, model: model, to: value)
        store.actionError[session.id] = problem
    }

    private func add(_ found: [Attachment]) {
        guard let attachments else { return }
        let room = Attachments.maxCount - attachments.wrappedValue.count
        withAnimation(.easeOut(duration: 0.12)) {
            attachments.wrappedValue.append(contentsOf: found.prefix(max(0, room)))
        }
    }

    private func attach() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.item]
        panel.allowsMultipleSelection = true
        panel.message = "Choose images or files to send"
        if panel.runModal() == .OK {
            add(panel.urls.compactMap(Attachments.make(anyFile:)))
        }
    }

    /// Sends, and the history lets go: the next ↑ starts from what was
    /// just said.
    private func sendNow() {
        history.reset()
        onSend()
    }

    /// Send; or Stop while the agent works and nothing is typed, as T3
    /// Code has it, where the eyes already are.
    @ViewBuilder private var sendButton: some View {
        if let session, session.state == .busy, session.canReceive,
           text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           attachments?.wrappedValue.isEmpty ?? true {
            Button { store.interrupt(session.id) } label: {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .frame(width: 8, height: 8)
                    Text("Stop")
                }
            }
            .buttonStyle(.brandSecondary)
            .help("Stop current turn")
            .accessibilityLabel("Stop current turn")
        } else {
            Button(action: sendNow) {
                VectorIcon(glyph: .arrowUp, size: 15.5, weight: .bold)
                    .foregroundStyle(canSend ? Color.white : Palette.muted)
                    .frame(width: 28, height: 28)
                    .look {
                        $0.background {
                            Circle().hardShadowFill(canSend ? Palette.flood : Palette.fillStrong, shadow: Palette.edge, depth: canSend ? 2 : 0)
                        }
                        .overlay(Circle().strokeBorder(canSend ? Palette.edge : .clear, lineWidth: Palette.edgeWidth))
                    } classic: {
                        $0.background(canSend ? Palette.working : Palette.fillStrong, in: Circle())
                    }
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .opacity(enabled ? 1 : 0.4)
            .keyboardShortcut(.return, modifiers: .command)
            .help("Send")
        }
    }
}

/// An agent's reply, with Copy beside it when the pointer is over it, in a
/// narrow column of its own so it never moves the thread, and in its
/// context menu.
private struct AgentReply: View {
    let text: String
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            HStack(alignment: .top, spacing: 6) {
                MarkdownView(text)
                    .equatable()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .quotable()
                Button {
                    Clipboard.copy(text)
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    VectorIcon(glyph: copied ? .check : .copy, size: 12.5)
                        .foregroundStyle(copied ? Palette.ok : Palette.muted)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovering || copied ? 1 : 0)
                .help(copied ? "Copied" : "Copy reply")
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .contextMenu {
                Button("Copy") { Clipboard.copy(text) }
            }
        }
    }
}

enum Clipboard {
    @MainActor static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}


/// An error follows the composer's rounded silhouette, with its own dismiss action.
struct ComposerFeedback: ViewModifier {
    let message: String?
    var radius: CGFloat = 18
    let dismiss: () -> Void

    func body(content: Content) -> some View {
        VStack(spacing: 0) {
            if let message {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 12, weight: .medium))
                        .padding(.top, 4)
                    // Wrapped to the box's width, four lines at most. Not
                    // fixedSize: a split view asks its panes how small they
                    // can be at almost no width, where a fixed-height text
                    // runs a letter a line, and the window's content grew
                    // taller than the window.
                    Text(message)
                        .font(TextStyle.caption)
                        .lineLimit(4)
                        .help(message)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 2)
                    Button(action: dismiss) {
                        VectorIcon(glyph: .close, size: 11)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Dismiss error")
                    .accessibilityLabel("Dismiss error")
                }
                .foregroundStyle(Palette.errorText)
                .padding(.leading, 16)
                .padding(.trailing, 8)
                .padding(.top, 4)
                .padding(.bottom, 4)
            }
            content
        }
        .background(message == nil ? Color.clear : Palette.errorWash, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
        .overlay {
            if message != nil {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Palette.error.opacity(0.3), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
    }
}

extension EnvironmentValues {
    /// A thread drawn flat, without the window's edges: beside the code in
    /// the editor, where the board draws its bubbles and steps as soft
    /// fills.
    @Entry var flatThread = false
}

/// What the user sent: cream with the site's edge, or flat beside the code.
private struct SentBubble: ViewModifier {
    @Environment(\.flatThread) private var flat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        if flat, Look.site {
            content.background(EditorInk.row, in: shape)
        } else {
            content.look {
                $0.edged(18, fill: Palette.bubble, depth: 2)
            } classic: {
                $0.background(Palette.bubble, in: shape)
            }
        }
    }
}

private struct StepPill: ViewModifier {
    @Environment(\.flatThread) private var flat
    let open: Bool

    @ViewBuilder func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 13, style: .continuous)
        let padded = content.padding(.horizontal, 10).padding(.vertical, 5)
        if !Look.site {
            padded.background(open ? Palette.fill.mix(with: Palette.text, by: 0.06) : Palette.fill, in: shape).contentShape(shape)
        } else if flat {
            padded.background(open ? EditorInk.row : EditorInk.row.opacity(0.6), in: shape).contentShape(shape)
        } else {
            padded.edged(13, fill: open ? Palette.bubble : Palette.surface).contentShape(shape)
        }
    }
}
