import AppKit
import SwiftUI

/// Agentman's page: every agent as a card, in a column for what it wants
/// from the user, with Agentman's brief above and a box to ask it anything
/// floating below. Its conversation opens beside the columns. Quiet on
/// purpose: one size of type on a card, and colour only where a state is.
struct BoardView: View {
    /// Agentman's conversation, beside the columns.
    static let chatWidth: CGFloat = 380
    private static let margin: CGFloat = 20
    private static let gap: CGFloat = 10
    /// Columns stretch between these, and scroll sideways rather than get
    /// too narrow to read.
    private static let narrowest: CGFloat = 264
    private static let widest: CGFloat = 400
    /// What the columns' last cards keep clear of the floating box.
    private static let askClearance: CGFloat = 92
    private static let searchWidth: CGFloat = 380

    @Environment(AgentsStore.self) private var store
    @Environment(\.detailHeaderLeading) private var headerLeading
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(AgentColors.settingKey) private var colorBy: AgentColorBy = .none
    @State private var chatAutofocus = ChatAutofocus()
    @State private var draft = ""
    @State private var attachments: [Attachment] = []
    @State private var sending = false
    @State private var dropping = false
    @State private var confirmNewChat = false
    @State private var colorMenuOpen = false
    @State private var folderMenuOpen = false
    @FocusState private var searchFocused: Bool

    private var manager: ManagerStore { store.manager }

    var body: some View {
        let sections = store.board
        let outlined = store.boardChatOpen ? BoardSections.mentioned(in: manager.entries, sessions: store.sessions) : []
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                topBar
                GeometryReader { geometry in
                    board(sections, outlined: outlined, room: geometry.size)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity)
            // In New, the Board's page has a tint of the site's orange.
            .background(Look.site ? Palette.boardTint : Color.clear)
            .overlay(alignment: .bottom) {
                if !store.boardChatOpen {
                    ask.transition(.opacity)
                }
            }
            if store.boardChatOpen {
                chat
                    .frame(width: Self.chatWidth)
                    .transition(.move(edge: .trailing))
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: store.boardChatOpen)
        .task(id: store.search) { await store.refreshMessageHits() }
        .environment(\.chatAutofocus, chatAutofocus)
        .sheet(item: Binding(get: { store.boardCommitSession.map(BoardCommitTarget.init) }, set: { store.boardCommitSession = $0?.id })) { target in
            BoardCommitSheet(sessionId: target.id)
        }
        .confirmationDialog("Start a new chat?", isPresented: $confirmNewChat) {
            Button("New Chat") {
                Task { manager.problem = await manager.reset() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ManagerChatView.newChatMessage)
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            if headerLeading > 0 {
                Text("Agentman")
                    .font(Fonts.sans(13, .medium))
                    .foregroundStyle(Palette.textSecondary)
            }
            Spacer()
            HandledButton()
            TonightButton()
            DropMenu(open: $colorMenuOpen, edge: .trailing, width: 220) {
                VectorIcon(glyph: .palette, size: 14)
                    .foregroundStyle(colorMenuOpen ? (Look.site ? Palette.prompt : Palette.text) : (colorBy == .none ? Palette.muted : Palette.text))
                    .frame(width: 28, height: 28)
                    .background {
                        if colorMenuOpen {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill(Look.site ? Palette.cream : Palette.fill.opacity(0.65))
                                .overlay {
                                    if Look.site {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Palette.edge, lineWidth: 1.2)
                                    }
                                }
                        }
                    }
                    .contentShape(Rectangle())
            } header: {
                DropMenuHeader(eyebrow: "Appearance", title: "Color agents by")
            } content: {
                ForEach(AgentColorBy.allCases) { choice in
                    DropMenuRow(choice.title, glyph: .palette, checked: choice == colorBy) {
                        colorBy = choice
                    }
                }
            }
            .fixedSize()
            .help("Color agents by state, project or folder")
            .accessibilityLabel("Color agents by")
            folderMenu
                .padding(.trailing, 4)
            if !manager.schedules.isEmpty { SchedulesButton() }
            ChromeButton(symbol: "square.and.pencil", help: "New agent") { store.selection = .newAgent }
            if !store.boardChatOpen {
                ChromeButton(symbol: "bubble.left.and.bubble.right", help: "Open the conversation with Agentman") {
                    store.boardChatOpen = true
                }
                .overlay(alignment: .topTrailing) {
                    if !manager.unread.isEmpty {
                        Circle()
                            .fill(Palette.needsYou)
                            .frame(width: 7, height: 7)
                            .padding(4)
                            .accessibilityLabel("New from Agentman")
                    }
                }
            }
        }
        .padding(.leading, 16 + headerLeading)
        .padding(.trailing, 12)
        .frame(height: 32)
        .windowTopBar()
    }

    /// The sidebar's search, as the sidebar steps aside here: agents by name,
    /// folder or branch, and everything said in their conversations.
    private var searchField: some View {
        @Bindable var store = store
        return HStack(spacing: 8) {
            VectorIcon(glyph: .search, size: 14)
                .foregroundStyle(searchFocused ? Palette.text : Palette.muted)
            TextField("Search agents and messages", text: $store.search)
                .textFieldStyle(.plain)
                .font(Fonts.sans(14))
                .focused($searchFocused)
                .accessibilityLabel("Search agents and messages")
                .onExitCommand {
                    store.search = ""
                    searchFocused = false
                }
            if !store.search.isEmpty {
                Button {
                    store.search = ""
                } label: {
                    VectorIcon(glyph: .xCircle, size: 14)
                        .foregroundStyle(Palette.faint)
                }
                .buttonStyle(.plain)
                .help("Clear the search")
                .accessibilityLabel("Clear the search")
            } else if !searchFocused {
                Text("⌘F")
                    .font(Fonts.sans(11.5, .medium))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 6)
                    .frame(height: 20)
                    .background(Palette.boardWell, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .look {
            $0.edged(10, fill: Palette.surface)
        } classic: {
            $0.background(Palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(searchFocused ? Palette.text.opacity(0.35) : Palette.line))
                .shadow(color: .black.opacity(0.06), radius: 12, y: 3)
        }
        .background {
            Button("Search the Board") { searchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var folderMenu: some View {
        DropMenu(open: $folderMenuOpen, edge: .trailing, width: 260) {
            HStack(spacing: 5) {
                Text(store.folderFilter.map { ($0 as NSString).lastPathComponent } ?? "All folders")
                    .lineLimit(1)
                VectorIcon(glyph: .chevronDown, size: 9.5, weight: .bold)
                    .foregroundStyle(folderMenuOpen ? (Look.site ? Palette.prompt : Palette.text) : Palette.muted)
                    .rotationEffect(.degrees(folderMenuOpen ? 180 : 0))
                    .animation(.spring(response: 0.2, dampingFraction: 0.85), value: folderMenuOpen)
            }
            .font(Fonts.sans(12))
            .foregroundStyle(folderMenuOpen ? Palette.text : Palette.textSecondary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(folderMenuOpen && Look.site ? Palette.cream : Palette.surface, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(folderMenuOpen && Look.site ? Palette.edge : Palette.line))
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } header: {
            DropMenuHeader(eyebrow: "Filter", title: "Show folder")
        } content: {
            DropMenuRow("All Folders", glyph: .layoutGrid, checked: store.folderFilter == nil) {
                store.folderFilter = nil
            }
            if !store.folderChoices.isEmpty {
                DropMenuSection("Workspaces")
                ForEach(store.folderChoices, id: \.self) { path in
                    DropMenuRow(Worktrees.label(path), glyph: .folder, checked: store.folderFilter == path) {
                        store.folderFilter = path
                    }
                }
            }
            DropMenuDivider()
            DropMenuRow("Choose a Folder…", glyph: .folderPlus) { FolderPicker.choose(for: store) }
        }
        .fixedSize()
        .help("Show one folder's agents")
        .task { await store.loadFolders() }
    }

    /// The brief, and the columns under it, sharing their edges.
    private func board(_ sections: BoardSections, outlined: Set<String>, room: CGSize) -> some View {
        let found = store.boardSearch
        let column = max(Self.narrowest, min(Self.widest, (room.width - Self.margin * 2 - Self.gap * 2) / 3))
        let width = column * 3 + Self.gap * 2
        let scrolls = width + Self.margin * 2 > room.width
        return VStack(alignment: .leading, spacing: 0) {
            // The headline, and the search at the columns' far edge, with
            // room left between them however narrow the window.
            let row = min(width, room.width - Self.margin * 2)
            HStack(alignment: .center, spacing: 32) {
                brief(sections)
                    .frame(maxWidth: .infinity, alignment: .leading)
                searchField
                    .frame(width: min(Self.searchWidth, row * 0.45))
            }
            .frame(width: row)
            .frame(maxWidth: .infinity)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: Self.gap) {
                    BoardColumn(kind: .needsYou, sessions: sections.needsYou, outlined: outlined, found: found, offers: manager.offers, clearance: clearance)
                        .frame(width: column)
                    BoardColumn(kind: .working, sessions: sections.working, outlined: outlined, found: found, missions: manager.runningMissions, clearance: clearance)
                        .frame(width: column)
                    BoardColumn(kind: .idle, sessions: sections.idle, outlined: outlined, found: found, hidden: sections.hidden, clearance: clearance)
                        .frame(width: column)
                }
                .padding(.horizontal, Self.margin)
                .frame(minWidth: room.width)
                // Cards leave one column and arrive in the next as agents move.
                .animation(reduceMotion ? nil : .spring(duration: 0.35), value: sections.layout)
            }
            .scrollIndicators(.never)
            .scrollDisabled(!scrolls)
        }
    }

    private var clearance: CGFloat { store.boardChatOpen ? 12 : Self.askClearance }

    private func brief(_ sections: BoardSections) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(store.boardSearch.map { Self.headline(of: $0, shown: sections.shown) }
                ?? sections.headline(connected: store.status == .connected && store.sessionsLoaded))
                .font(Look.site ? Fonts.display(22) : Fonts.sans(20, .semibold))
                .tracking(Look.site ? 0 : -0.2)
                .foregroundStyle(Palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            HStack(spacing: 8) {
                Text(detail(sections))
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if showsStart(sections) {
                    BoardLink(link: .init(title: "New agent", symbol: "plus") { store.selection = .newAgent })
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .accessibilityElement(children: .combine)
    }

    /// With nothing on the Board at all, the way to put something there.
    private func showsStart(_ sections: BoardSections) -> Bool {
        store.search.trimmingCharacters(in: .whitespaces).isEmpty && sections.shown == 0 && sections.hidden.isEmpty && store.status == .connected && store.sessionsLoaded
    }

    nonisolated static func headline(of found: BoardSearch, shown: Int) -> String {
        switch shown {
        case 0: found.searching ? "Searching for \u{201C}\(found.query)\u{201D}" : "No agent matches \u{201C}\(found.query)\u{201D}"
        case 1: "1 agent matches \u{201C}\(found.query)\u{201D}"
        default: "\(shown) agents match \u{201C}\(found.query)\u{201D}"
        }
    }

    nonisolated static func detail(of found: BoardSearch) -> String {
        if found.searching { return found.indexing ? "Indexing conversations…" : "Searching messages…" }
        switch found.past.count {
        case 0: return " "
        case 1: return "Also found in 1 past conversation."
        default: return "Also found in \(found.past.count) past conversations."
        }
    }

    private func detail(_ sections: BoardSections) -> String {
        if let found = store.boardSearch { return Self.detail(of: found) }
        if showsStart(sections) { return "Start an agent to see it here." }
        return sections.detail.isEmpty ? " " : sections.detail
    }

    /// One box to ask Agentman, floating over the columns' foot.
    private var ask: some View {
        ManagerBox(draft: $draft, attachments: $attachments, dropping: $dropping, sending: sending, keepsFooter: false, send: send)
            .frame(maxWidth: 620)
            .shadow(color: .black.opacity(0.07), radius: 18, y: 6)
            // Agentman's toasts keep clear of it.
            .anchorPreference(key: MessageBoxFrame.self, value: .bounds) { $0 }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Self.margin)
            .padding(.bottom, 16)
    }

    private func send() {
        let message = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty || !attachments.isEmpty, !sending else { return }
        sending = true
        let images = attachments
        store.boardChatOpen = true
        Task {
            if await manager.send(message, images: images) {
                draft = ""
                attachments = []
            }
            sending = false
        }
    }

    private var chat: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Text("Agentman")
                    .font(Fonts.sans(13, .medium))
                    .foregroundStyle(Palette.textSecondary)
                Spacer()
                if !manager.entries.isEmpty {
                    ChromeButton(symbol: "plus.bubble", help: "Start a new conversation with Agentman") {
                        confirmNewChat = true
                    }
                }
                ChromeButton(symbol: "xmark", help: "Close the conversation") {
                    store.boardChatOpen = false
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 12)
            .frame(height: 32)
            .windowTopBar()
            ManagerChatView(inPanel: true)
        }
        .background(Palette.paper)
        .overlay(alignment: .leading) {
            Rectangle().fill(Palette.line).frame(width: 1)
        }
    }
}

/// Which agent the Board's commit modal is for.
struct BoardCommitTarget: Identifiable {
    let id: String
}

/// What Agentman has approved by itself today, each with the way to have it
/// ask next time.
private struct HandledButton: View {
    @Environment(AgentsStore.self) private var store
    @State private var open = false

    var body: some View {
        let handled = store.manager.handledToday
        if !handled.isEmpty {
            Button { open.toggle() } label: {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle")
                        .font(.system(size: 11))
                    Text("\(handled.count) handled")
                        .font(Fonts.sans(12))
                        .monospacedDigit()
                }
                .foregroundStyle(Palette.muted)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("What Agentman approved for you today")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Approved for you today")
                            .font(Fonts.sans(13, .medium))
                            .foregroundStyle(Palette.text)
                            .padding(.bottom, 8)
                        ForEach(handled) { entry in
                            HandledRow(entry: entry)
                        }
                    }
                    .padding(14)
                }
                .frame(width: 400)
                .frame(maxHeight: 420)
            }
        }
    }
}

private struct HandledRow: View {
    @Environment(AgentsStore.self) private var store
    let entry: ManagerEntry
    @State private var asked = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(CompactCard.inline(entry.text))
                .font(Fonts.sans(12.5))
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let approved = entry.approved {
                Button(asked ? "Will ask" : "Ask next time") {
                    Task { asked = await store.manager.alwaysAsk(about: approved) == nil }
                }
                .buttonStyle(.link)
                .font(Fonts.sans(12))
                .disabled(asked)
            }
        }
        .padding(.vertical, 5)
    }
}

/// What a column holds, and how it says so.
enum BoardColumnKind {
    case needsYou, working, idle

    var title: String {
        switch self {
        case .needsYou: "Needs you"
        case .working: "Working"
        case .idle: "Idle"
        }
    }

    var empty: String {
        switch self {
        case .needsYou: "Nothing needs you"
        case .working: "Nothing running"
        case .idle: "No idle agents"
        }
    }
}

private struct BoardColumn: View {
    @Environment(AgentsStore.self) private var store
    let kind: BoardColumnKind
    let sessions: [Session]
    let outlined: Set<String>
    /// The search, when one is running.
    var found: BoardSearch?
    var hidden: [Session] = []
    /// What Agentman offers the user, above the agents waiting on them.
    var offers: [ManagerCard] = []
    /// The teams at work, above the agents doing their parts.
    var missions: [Mission] = []
    let clearance: CGFloat
    @State private var shipping = false
    @State private var hiddenMenuOpen = false

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView {
                LazyVStack(spacing: 6) {
                    ForEach(missions) { mission in
                        BoardMission(mission: mission)
                    }
                    ForEach(offers) { offer in
                        CompactCard(card: offer) { await store.manager.dismiss(offer) }
                            .environment(\.roomyChoices, true)
                            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.line))
                            .transition(.scale(scale: 0.97).combined(with: .opacity))
                    }
                    ForEach(sessions) { session in
                        BoardCard(session: session, kind: kind, outlined: outlined.contains(session.id), match: found?.bySession[session.id])
                            .transition(.scale(scale: 0.97).combined(with: .opacity))
                    }
                    if kind == .idle, let found, !found.past.isEmpty {
                        BoardPastHits(hits: found.past, query: found.query)
                    }
                    if sessions.isEmpty, offers.isEmpty, missions.isEmpty, kind != .idle || (found?.past.isEmpty ?? true) {
                        Text(found == nil ? kind.empty : "No matches")
                            .font(Fonts.sans(12))
                            .foregroundStyle(Palette.boardMuted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 20)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 2)
            }
            .contentMargins(.bottom, clearance, for: .scrollContent)
            .scrollIndicators(.never)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.boardWell, in: UnevenRoundedRectangle(topLeadingRadius: 10, topTrailingRadius: 10, style: .continuous))
    }

    private var header: some View {
        HStack(spacing: 7) {
            if Look.site {
                siteTitle
            } else {
                glyph.frame(width: 14, height: 14)
                Text(kind.title)
                    .font(Fonts.sans(13, .medium))
                    .foregroundStyle(Palette.text)
                Text("\(sessions.count + offers.count)")
                    .font(Fonts.sans(13))
                    .monospacedDigit()
                    .foregroundStyle(Palette.boardMuted)
            }
            Spacer()
            if !hidden.isEmpty { hiddenMenu }
            if kind == .idle, !sessions.isEmpty {
                Button { shipping = true } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.circle")
                            .font(.system(size: 11))
                        Text("Ship")
                            .font(Fonts.sans(12))
                    }
                    .foregroundStyle(Palette.boardMuted)
                    .frame(height: 22)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Commit, push and open pull requests for finished agents")
                .sheet(isPresented: $shipping) { ShipSheet(sessions: sessions) }
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
    }

    /// Colour and motion only while the column holds something.
    /// The column's name in the site's mono capitals with its count; what
    /// needs you on an orange chip, the one loud thing on the Board.
    @ViewBuilder private var siteTitle: some View {
        let words = Text("\(kind.title) · \(sessions.count + offers.count)")
            .font(Fonts.eyebrow)
            .tracking(1.2)
            .textCase(.uppercase)
            .monospacedDigit()
        if kind == .needsYou {
            words
                .foregroundStyle(Palette.onFlood)
                .padding(.horizontal, 10)
                .frame(height: 22)
                .background(Palette.flood, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
        } else {
            glyph.frame(width: 14, height: 14)
            words.foregroundStyle(Palette.text)
        }
    }

    @ViewBuilder private var glyph: some View {
        switch (kind, sessions.isEmpty && offers.isEmpty) {
        case (.needsYou, false):
            Image(systemName: "exclamationmark.circle.fill")
                .font(.system(size: 13))
                .foregroundStyle(Palette.needsYou)
        case (.working, false):
            Loader(size: 11)
        default:
            Image(systemName: "circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.faint)
        }
    }

    private var hiddenMenu: some View {
        DropMenu(open: $hiddenMenuOpen, edge: .trailing, width: 248) {
            HStack(spacing: 4) {
                VectorIcon(glyph: .eyeOff, size: 11.5)
                Text("\(hidden.count) hidden")
                    .font(Fonts.sans(12))
            }
            .foregroundStyle(hiddenMenuOpen ? Palette.text : Palette.boardMuted)
            .padding(.horizontal, 6)
            .frame(height: 22)
            .background(hiddenMenuOpen ? (Look.site ? Palette.cream : Palette.fill) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        } header: {
            DropMenuHeader(eyebrow: "Hidden on Board", title: "\(hidden.count) hidden")
        } content: {
            ForEach(hidden) { session in
                DropMenuRow(title: session.name, icon: { AgentMark(kind: session.kind, size: 14) }) {
                    store.showOnBoard(session.id)
                }
            }
            DropMenuDivider()
            DropMenuRow("Show All", glyph: .eye) { store.showAllOnBoard() }
        }
        .fixedSize()
        .help("Hidden agents reappear automatically when they need input.")
    }
}

/// One agent: where it is, what it is called, and what it wants, answerable
/// or followable on the spot. Clicking anywhere else opens its conversation.
/// Conversations that have ended and said what was searched for, at the foot
/// of the last column: they aren't on the Board, but they are what was asked.
private struct BoardPastHits: View {
    @Environment(AgentsStore.self) private var store
    let hits: [SearchHit]
    let query: String
    private static let shown = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("In past conversations")
                .font(Fonts.sans(12))
                .foregroundStyle(Palette.boardMuted)
                .padding(.horizontal, 8)
                .padding(.top, 10)
                .padding(.bottom, 4)
            ForEach(hits.prefix(Self.shown)) { hit in
                Button {
                    store.open(hit, query: query)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(hit.session?.name ?? "Conversation")
                            .font(Fonts.sans(13, .medium))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Text(SearchWords.snippet(hit, query: query))
                            .font(Fonts.sans(12))
                            .foregroundStyle(Palette.textSecondary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(hit.snippet)
            }
        }
    }
}

struct BoardCard: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: Session
    let kind: BoardColumnKind
    let outlined: Bool
    /// What a search found in its conversation, which a click opens at.
    var match: SearchHit?
    @AppStorage(AgentColors.settingKey) private var colorBy: AgentColorBy = .none
    @State private var hovering = false
    @State private var menuOpen = false
    @State private var git: GitState?

    private static var shape: RoundedRectangle { RoundedRectangle(cornerRadius: Look.site ? 12 : 9, style: .continuous) }

    private var brief: Brief? { store.manager.briefs[session.id] }

    var body: some View {
        let digest = BoardDigest.make(store.messages[session.id] ?? [])
        VStack(alignment: .leading, spacing: 9) {
            VStack(alignment: .leading, spacing: 5) {
                meta(digest)
                if let mission = store.manager.mission(of: session.id) {
                    Text(mission.goal)
                        .font(Fonts.sans(12))
                        .foregroundStyle(Palette.workingText)
                        .lineLimit(1)
                }
                Button(action: open) {
                    Text(session.name)
                        .font(Look.site ? Fonts.heading(14.5) : Fonts.sans(13.5, .medium))
                        .foregroundStyle(Palette.text)
                        .underline(hovering)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(.plain)
                .help("Open \(session.name)")
                if let match {
                    Text(SearchWords.snippet(match, query: store.messageHits?.query ?? ""))
                        .font(Fonts.sans(12))
                        .foregroundStyle(Palette.textSecondary)
                        .lineLimit(2)
                        .help(match.snippet)
                }
            }
            switch kind {
            case .needsYou: needsYou(digest)
            case .working: working(digest)
            case .idle: idle(digest)
            }
            if let problem = store.actionError[session.id] {
                Text(problem)
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.errorText)
                    .lineLimit(2)
            }
        }
        .padding(Look.site ? 12 : 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .look { $0.siteCard(needsYou: kind == .needsYou, tint: tint) } classic: {
            $0.background(tint?.opacity(0.08) ?? .clear, in: Self.shape)
                .background(Palette.surface, in: Self.shape)
                .overlay(Self.shape.strokeBorder(tint?.opacity(hovering ? 0.75 : 0.45) ?? (hovering ? Palette.fillStrong : Palette.line)))
        }
        .overlay {
            // The cards Agentman's answer is about.
            if outlined { Self.shape.strokeBorder(Palette.working, lineWidth: 1.5) }
        }
        .shadow(color: .black.opacity(Look.site ? 0 : 0.025), radius: 1.5, y: 1)
        .contentShape(Self.shape)
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .agentContextMenu(width: 260) {
            cardMenuHeader
        } content: {
            cardMenuItems
        }
        .onAppear { store.watch(session.id) }
        .onDisappear { store.unwatch(session.id) }
        // What is left to commit, read again whenever it did something and
        // whenever a button here has finished.
        .task(id: gitReadKey) {
            guard kind == .idle else { return }
            git = try? await store.git(.gitStatus, session: session.id)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: "Open conversation", open)
    }

    private var gitReadKey: String? {
        guard kind == .idle else { return nil }
        let run = store.boardGitRuns[session.id]
        let settled = run.flatMap { $0.isRunning ? nil : $0.id.uuidString } ?? ""
        return "\(session.cwd)/\(session.lastActivityAt ?? 0)/\(settled)/\(store.boardGitChanged[session.id] ?? 0)"
    }

    private var tint: Color? { AgentColors.color(for: session, by: colorBy) }

    private func open() {
        if let match, let query = store.messageHits?.query {
            store.open(match, query: query)
        } else {
            store.selection = .agent(session.id)
        }
    }

    private func meta(_ digest: BoardDigest) -> some View {
        HStack(spacing: 5) {
            FolderMark(session: session, size: 14)
            Text(Worktrees.label(session.cwd))
                .font(Look.site ? Fonts.eyebrow : Fonts.sans(12))
                .tracking(Look.site ? 0.6 : 0)
                .textCase(Look.site ? .uppercase : nil)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let when = kind == .working ? digest.turnStarted : session.lastActivity {
                Text(Relative.short(when)).monospacedDigit()
            }
            // The menu takes the mark's place under the pointer, so the
            // mark sits at the card's edge the rest of the time.
            ZStack {
                AgentMark(kind: session.kind, size: 13)
                    .opacity(hovering || menuOpen ? 0 : 1)
                DropMenu(open: $menuOpen, edge: .trailing, width: 260) {
                    VectorIcon(glyph: .moreHorizontal, size: 13.5)
                        .foregroundStyle(menuOpen ? (Look.site ? Palette.prompt : Palette.text) : Palette.muted)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                } header: {
                    cardMenuHeader
                } content: {
                    cardMenuItems
                }
                .fixedSize()
                .opacity(hovering || menuOpen ? 1 : 0)
                .help("More for this agent")
                .accessibilityLabel("More for \(session.name)")
            }
        }
        .font(Fonts.sans(12))
        .foregroundStyle(Palette.muted)
    }

    @ViewBuilder private var cardMenuHeader: some View {
        DropMenuHeader(eyebrow: AgentName.of(session.kind), title: session.name) {
            AgentMark(kind: session.kind, size: 17)
        } trailing: {
            MenuHeaderPill.status(session.state)
        }
    }

    @ViewBuilder private var cardMenuItems: some View {
        let level = FolderTrust.level(for: session.cwd, in: store.manager.settings)
        let levelTitle = FolderTrust.levels.first { $0.id == level }?.title
        DropMenuRow("Open Conversation", glyph: .arrowUpRight, action: open)
        if kind != .needsYou {
            DropMenuRow("Hide from the Board", glyph: .eyeOff) { store.hideFromBoard(session.id) }
        }
        DropMenuSubmenu(title: "Trust This Folder", glyph: .shieldCheck, detail: levelTitle, width: 224) {
            DropMenuSection("Approval Level")
            ForEach(FolderTrust.levels, id: \.id) { option in
                DropMenuRow(option.title, checked: option.id == level) {
                    Task { await store.manager.setTrust(option.id, for: session.cwd) }
                }
            }
        }
        if kind == .idle {
            DropMenuRow("Archive", glyph: .stash) { store.archive(session.id) }
        }
        if AgentThreadView.endable(session) {
            DropMenuDivider()
            DropMenuRow("End Session…", glyph: .xCircle, role: .destructive) { store.confirmEnd = session.id }
        }
    }

    // MARK: - Needs you

    @ViewBuilder private func needsYou(_ digest: BoardDigest) -> some View {
        let card = store.manager.openCards.first { $0.sessionId == session.id && ($0.kind == "question" || $0.kind == "needs_you") }
        if let question = session.question {
            briefLine()
            line(question.title ?? "Needs your answer", lines: 3)
            if let detail = question.detail, !detail.isEmpty {
                CodeBox(text: detail, compact: true)
            }
            QuestionNotice(question: question)
            if !question.prompt.isEmpty, !question.promptRepeatsDetail {
                line(question.prompt, lines: 4)
            }
            QuestionChoices(question: question, suggested: card?.questionId == question.id ? card?.suggested : nil) { reply in
                await store.answer(session.id, question: question, reply: reply)
            }
            .environment(\.compactChoices, true)
            .environment(\.roomyChoices, true)
            .id(question.id ?? question.prompt)
            // In New the choices are buttons: in line with the card's words,
            // clear of the colour strip down its edge.
            .padding(.horizontal, Look.site ? 0 : -5)
        } else if let card {
            line(card.title, lines: 3)
            if let question = card.question {
                QuestionChoices(question: question, suggested: card.suggested, typedPrompt: "Or reply to Agentman") { reply in
                    await store.manager.reply(to: card, with: reply) == nil
                }
                .environment(\.compactChoices, true)
                .environment(\.roomyChoices, true)
                .id(card.id)
                .padding(.horizontal, Look.site ? 0 : -5)
            } else {
                BoardReply(placeholder: "Reply to Agentman") { text in
                    await store.manager.reply(to: card, with: QuestionReply(text: text)) == nil
                }
            }
        } else {
            // Its question is at the end of what it said, and the brief says
            // what it's all about.
            let need = brief?.needsYou.flatMap { $0.isEmpty ? nil : $0 } ?? digest.asked ?? "Waiting for your answer"
            line(need, lines: 5)
            briefLine(unlike: need)
            if session.canReceive {
                BoardReply(placeholder: "Reply to \(session.name)") { text in
                    await store.send(text, to: session.id)
                }
            }
        }
    }

    // MARK: - Working

    @ViewBuilder private func working(_ digest: BoardDigest) -> some View {
        if let summary = brief?.summary ?? brief?.goal, !summary.isEmpty {
            line(summary, lines: 3)
        }
        if let now = brief?.now, !now.isEmpty, now != brief?.summary {
            line(now, lines: 2)
        }
        if !digest.steps.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(digest.steps) { step in
                    BoardStep(step: step)
                }
            }
        }
        if let progress = digest.progress {
            BoardProgress(progress: progress)
        }
        if let command = digest.command {
            Text(command)
                .font(Fonts.mono(11.5))
                .foregroundStyle(Palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .help(command)
        }
    }

    // MARK: - Idle

    @ViewBuilder private func idle(_ digest: BoardDigest) -> some View {
        if let limit = session.limit {
            Label(limit.label, systemImage: "gauge.with.dots.needle.100percent")
                .font(Fonts.sans(12, .medium))
                .foregroundStyle(Palette.errorText)
                .lineLimit(1)
                .help(limit.text)
        }
        if let text = brief?.summary ?? digest.said, !text.isEmpty {
            line(text, lines: 4)
        }
        if let check = store.manager.verifications[session.id] {
            BoardCheck(check: check)
        }
        let run = store.boardGitRuns[session.id]
        let action = GitAction.quick(git)
        let showsGit = run != nil || (git != nil && !action.isIdle)
        let opening = opening
        let elsewhere = elsewhere
        if showsGit || !opening.isEmpty || !elsewhere.isEmpty {
            FlowLayout(spacing: 5) {
                ForEach(opening) { BoardLink(link: $0) }
                if showsGit {
                    BoardGitChip(session: session, action: action, state: git)
                }
                ForEach(elsewhere) { BoardLink(link: $0) }
            }
        }
        if case .failed(_, let detail, _)? = run?.phase {
            Text(detail)
                .font(Fonts.sans(12))
                .foregroundStyle(Palette.errorText)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .help(detail)
        }
    }

    /// Goes to the agent's changes: before the button that commits them.
    private var opening: [BoardLink.Item] {
        guard let changes = git?.changes, changes > 0 else { return [] }
        let id = session.id
        return [.init(title: changes == 1 ? "Review 1 file" : "Review \(changes) files", symbol: "plus.forwardslash.minus") { [store] in
            store.selection = .agent(id)
            RightPanel.show(.diff)
        }]
    }

    /// The other places a card goes.
    private var elsewhere: [BoardLink.Item] {
        var links: [BoardLink.Item] = []
        let id = session.id
        if !session.cwd.isEmpty {
            let folder = session.cwd
            links.append(.init(title: "View", symbol: "chevron.left.forwardslash.chevron.right") { [openWindow] in
                EditorOpener.open(folder: folder, with: openWindow)
            })
        }
        if let documents = session.artifactsToReview, documents > 0 {
            links.append(.init(title: documents == 1 ? "Review document" : "Review \(documents) documents", symbol: "doc.text") { [store] in
                store.documentsRequest = id
                store.selection = .agent(id)
            })
        }
        for server in (session.servers ?? []).prefix(2) {
            if let url = URL(string: "http://localhost:\(server.port)") {
                links.append(.init(title: "localhost:\(server.port)", symbol: "globe") { NSWorkspace.shared.open(url) })
            }
        }
        return links
    }

    /// A card's one size of running text.
    private func line(_ text: String, lines: Int) -> some View {
        BoardText(text: text, lines: lines)
    }

    /// What Agentman's brief says the agent is doing, when there is one and
    /// it adds to what the card already says.
    @ViewBuilder private func briefLine(unlike other: String? = nil) -> some View {
        if let summary = brief?.summary, !summary.isEmpty, summary != other {
            line(summary, lines: 3)
        }
    }
}

/// Text on a card, cut to a few lines with the rest a click away.
private struct BoardText: View {
    let text: String
    let lines: Int
    @State private var open = false

    /// About how many characters fill a line of a column.
    private static let lineLength = 58

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(CompactCard.inline(text))
                .font(Fonts.sans(12.5))
                .foregroundStyle(Palette.textSecondary)
                .lineSpacing(1.5)
                .lineLimit(open ? nil : lines)
                .fixedSize(horizontal: false, vertical: true)
                .help(open ? "" : text)
            if text.count > lines * Self.lineLength {
                Button(open ? "Less" : "More") { open.toggle() }
                    .buttonStyle(.plain)
                    .font(Fonts.sans(12, .medium))
                    .foregroundStyle(Palette.muted)
            }
        }
    }
}

/// A team at work: its goal, how far along it is, and who is waiting.
private struct BoardMission: View {
    let mission: Mission

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(mission.goal)
                .font(Fonts.sans(13, .medium))
                .foregroundStyle(Palette.text)
                .lineLimit(2)
            Text(mission.progress)
                .font(Fonts.sans(12))
                .monospacedDigit()
                .foregroundStyle(Palette.boardMuted)
            ForEach(mission.tasks.filter { $0.state == "planned" }) { task in
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.system(size: 9))
                        .foregroundStyle(Palette.faint)
                    Text(task.title)
                        .font(Fonts.sans(12))
                        .foregroundStyle(Palette.boardMuted)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 5)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// What Agentman found checking the agent's finished work.
private struct BoardCheck: View {
    let check: Verification

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                icon.frame(width: 13)
                Text(CompactCard.inline(check.summary ?? fallback))
                    .font(Fonts.sans(12.5, .medium))
                    .foregroundStyle(tint)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(check.issues ?? [], id: \.self) { issue in
                Text(CompactCard.inline(issue))
                    .font(Fonts.sans(12.5))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 19)
            }
            if check.sentBack == true {
                Text("Sent back for fixes")
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.muted)
                    .padding(.leading, 19)
            }
        }
        .help(check.output ?? check.summary ?? fallback)
        .accessibilityElement(children: .combine)
    }

    private var fallback: String {
        switch check.state {
        case "verified": "Verified"
        case "passed": "Tests pass"
        case "concerns": "Needs review"
        case "failed": "Tests failing"
        default: "Verifying changes…"
        }
    }

    @ViewBuilder private var icon: some View {
        switch check.state {
        case "verified", "passed":
            Image(systemName: "checkmark.seal.fill").font(.system(size: 11)).foregroundStyle(Palette.ok)
        case "concerns":
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).foregroundStyle(Palette.needsYou)
        case "failed":
            Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Palette.error)
        default:
            Loader(size: 10)
        }
    }

    private var tint: Color {
        switch check.state {
        case "concerns": Palette.needsYouText
        case "failed": Palette.errorText
        case "verified", "passed": Palette.text
        default: Palette.muted
        }
    }
}

/// One step of the turn an agent is on.
private struct BoardStep: View {
    let step: BoardDigest.Step

    var body: some View {
        HStack(spacing: 7) {
            icon.frame(width: 12, height: 12)
            Text(step.text)
                .font(Fonts.sans(12.5))
                .foregroundStyle(color)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(step.text)
        }
    }

    @ViewBuilder private var icon: some View {
        switch step.state {
        case .done:
            Image(systemName: "checkmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.faint)
        case .running:
            Loader(size: 10)
        case .failed:
            Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.errorText)
        }
    }

    private var color: Color {
        switch step.state {
        case .done: Palette.muted
        case .running: Palette.text
        case .failed: Palette.errorText
        }
    }
}

/// How far through its checklist an agent is.
private struct BoardProgress: View {
    let progress: BoardDigest.Progress

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.fill)
                    Capsule()
                        .fill(Palette.working)
                        .frame(width: geometry.size.width * CGFloat(progress.done) / CGFloat(max(1, progress.total)))
                }
            }
            .frame(height: 4)
            Text(line)
                .font(Fonts.sans(12.5))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line)
    }

    private var line: String {
        let count = "\(progress.done) of \(progress.total)"
        return progress.now.map { "\(count) · \($0)" } ?? count
    }
}

/// Something to do with an idle agent, a click away, as a small chip.
struct BoardLink: View {
    struct Item: Identifiable {
        let title: String
        let symbol: String
        let action: () -> Void
        var id: String { title }
    }

    let link: Item
    /// Asking to be sure, before something that can't be taken back.
    var warns = false
    @State private var hovering = false
    private static let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

    var body: some View {
        Button(action: link.action) {
            HStack(spacing: 5) {
                AppIcon(symbol: link.symbol, size: 13, weight: .bold)
                    .foregroundStyle(warns ? Palette.needsYouText : hovering ? Palette.text : Palette.textSecondary)
                Text(link.title)
                    .font(Fonts.sans(12))
                    .foregroundStyle(warns ? Palette.needsYouText : hovering ? Palette.text : Palette.textSecondary)
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(warns ? Palette.needsYouWash : hovering ? Palette.fill : .clear, in: Self.shape)
            .overlay(Self.shape.strokeBorder(warns ? Palette.needsYouEdge : Palette.line))
            .contentShape(Self.shape)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Commit opens its modal; push and open a pull request are done from the
/// card, where the chip says what it is doing, then what came of it. A push
/// to a default branch asks once, on the chip itself.
private struct BoardGitChip: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    let action: GitAction
    let state: GitState?
    @State private var armed = false
    private static let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

    private var run: BoardGitRun? { store.boardGitRuns[session.id] }

    var body: some View {
        HStack(spacing: 5) {
            switch run?.phase {
            case .running(let words)?:
                status(words, help: words) { Loader(size: 10) }
            case .done(let words, let detail, let url)?:
                status(words, color: Palette.ok, help: detail) {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 10)).foregroundStyle(Palette.ok)
                }
                if let link = url.flatMap(URL.init(string:)) {
                    BoardLink(link: .init(title: "View PR", symbol: "arrow.up.right") { NSWorkspace.shared.open(link) })
                }
            case .failed(let title, let detail, let retry)?:
                status(title, color: Palette.errorText, help: detail) {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 10)).foregroundStyle(Palette.error)
                }
                BoardLink(link: .init(title: "Retry", symbol: "arrow.clockwise") { store.perform(retry, on: session.id) })
                BoardLink(link: .init(title: "Open", symbol: "arrow.up.right") { openAgent() })
                    .help("Open the agent thread to do this")
                Button { store.boardGitRuns[session.id] = nil } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Palette.faint)
                        .frame(width: 16, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss")
            case nil:
                BoardLink(link: .init(title: title, symbol: armed ? "exclamationmark.triangle" : action.symbol, action: press), warns: armed)
                    .help(armed ? "Click again to push to \(state?.branch ?? "this branch")" : title)
            }
        }
        .animation(.easeOut(duration: 0.12), value: run?.phase)
        // Unconfirmed, it goes back to what it was.
        .task(id: armed) {
            guard armed else { return }
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            armed = false
        }
    }

    /// Committing is always just that here: the modal offers the push.
    private var title: String {
        if case .commit = action { return "Commit" }
        guard armed, let branch = state?.branch else { return action.label }
        return "\(action.label) to \(branch)?"
    }

    private func press() {
        if case .commit = action {
            store.boardCommitSession = session.id
            return
        }
        if action.pushesToProtected(state), !armed {
            armed = true
            return
        }
        armed = false
        store.perform(action, on: session.id)
    }

    private func openAgent() {
        store.boardGitRuns[session.id] = nil
        store.selection = .agent(session.id)
        store.gitActionRequest = session.id
    }

    private func status<Icon: View>(_ words: String, color: Color = Palette.textSecondary, help: String, @ViewBuilder icon: () -> Icon) -> some View {
        HStack(spacing: 4) {
            icon()
            Text(words)
                .font(Fonts.sans(12))
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .frame(height: 22)
        .overlay(Self.shape.strokeBorder(Palette.line))
        .help(help)
        .accessibilityElement(children: .combine)
    }
}

/// A line back, for an agent waiting with nothing to pick from.
private struct BoardReply: View {
    let placeholder: String
    let send: (String) async -> Bool
    @State private var text = ""
    @State private var busy = false

    private var typed: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(Fonts.sans(12.5))
                .onSubmit(reply)
            Button(action: reply) {
                VectorIcon(glyph: .arrowUp, size: 11, lineWidth: 1.7)
                    .foregroundStyle(Palette.onInverse)
                    .frame(width: 20, height: 20)
                    .background(Palette.inverse.opacity(typed ? 1 : 0.2), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(!typed || busy)
            .accessibilityLabel("Send")
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .frame(height: 28)
        .background(Palette.fill.opacity(0.6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .disabled(busy)
    }

    private func reply() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !busy else { return }
        busy = true
        Task {
            if await send(words) { text = "" }
            busy = false
        }
    }
}

extension View {
    /// A Board card in New: calm, an ink edge on white; loud only when it
    /// needs you, cream with a heavier edge on the site's orange shadow. The
    /// folder or project colour, if one is chosen, is a strip inside its
    /// left edge.
    func siteCard(needsYou: Bool, tint: Color?) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return background {
            shape.hardShadowFill(needsYou ? Palette.bubble : Palette.surface, shadow: Palette.flood, depth: needsYou ? 4 : 0)
        }
        .overlay {
            // Inside the card: its own shape, kept to a strip down the left
            // edge, so the strip follows the rounded corners and the ink
            // edge is drawn over it.
            if let tint {
                shape.fill(tint)
                    .mask(alignment: .leading) { Rectangle().frame(width: 6) }
                    .allowsHitTesting(false)
            }
        }
        .overlay(shape.strokeBorder(Palette.edge, lineWidth: needsYou ? 2 : Palette.edgeWidth))
    }
}
