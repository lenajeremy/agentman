import SwiftUI

/// Today, the app's home: what needs you first, as cards you can answer
/// right there; then what finished since you last looked, to review; and
/// when nothing needs you, what is working and what finished today. One
/// column, one heading that says how things stand, and a box at the foot to
/// ask Agentman anything, its conversation opening beside the page.
struct TodayView: View {
    /// Agentman's conversation, beside the page.
    static let chatWidth: CGFloat = 380
    /// The column's width: a card's lines stay easy to read.
    static let column: CGFloat = 680
    /// What the column's foot keeps clear of the floating box.
    private static let askClearance: CGFloat = 110

    @Environment(AgentsStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var chatAutofocus = ChatAutofocus()
    @State private var draft = ""
    @State private var attachments: [Attachment] = []
    @State private var sending = false
    @State private var dropping = false
    @State private var confirmNewChat = false

    private var manager: ManagerStore { store.manager }

    var body: some View {
        let _ = ProjectPrefs.shared.revision
        let today = store.today
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                topBar
                ScrollView {
                    page(today)
                        .frame(maxWidth: Self.column)
                        .padding(.horizontal, 28)
                        .padding(.top, 36)
                        .padding(.bottom, store.boardChatOpen ? 28 : Self.askClearance)
                        .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.automatic)
            }
            .frame(minWidth: 0, maxWidth: .infinity)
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
        .animation(reduceMotion ? nil : .spring(duration: 0.35), value: today.layout)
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
            Spacer()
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
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(height: 32)
        .windowTopBar()
    }

    @ViewBuilder private func page(_ today: TodayAgents) -> some View {
        let connected = store.status == .connected
        let loaded = store.sessionsLoaded
        VStack(alignment: .leading, spacing: 14) {
            heading(today, connected: connected, loaded: loaded)
                .padding(.bottom, 10)
            ForEach(today.needsYou) { session in
                // An agent's own question, as in its task; what else needs
                // you (Agentman's question about it, or its last words) on
                // its card.
                if let question = session.question {
                    AskCard(session: session, question: question, place: .today)
                        .id("\(session.id)/\(question.id ?? question.prompt)")
                } else {
                    BoardCard(session: session, kind: .needsYou, outlined: false)
                }
            }
            if !today.ready.isEmpty {
                TodayLabel(title: "Ready to review", tint: Palette.ok)
                    .padding(.top, today.needsYou.isEmpty ? 0 : 14)
                TodayList(sessions: today.ready, kind: .review)
            }
            if today.needsYou.isEmpty, !today.working.isEmpty {
                TodayLabel(title: "Working now", tint: Palette.muted)
                    .padding(.top, today.ready.isEmpty ? 0 : 14)
                TodayList(sessions: today.working, kind: .working)
            }
            if today.needsYou.isEmpty, today.ready.isEmpty, !today.finished.isEmpty {
                TodayLabel(title: "Finished today", tint: Palette.muted)
                    .padding(.top, today.working.isEmpty ? 0 : 14)
                TodayList(sessions: today.finished, kind: .finished)
            }
        }
    }

    private func heading(_ today: TodayAgents, connected: Bool, loaded: Bool) -> some View {
        let words = today.words(connected: connected, loaded: loaded)
        return VStack(alignment: .leading, spacing: 6) {
            if today.needsYou.isEmpty, connected, loaded {
                Image(systemName: "checkmark")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Palette.ok)
                    .frame(width: 38, height: 38)
                    .background(Palette.ok.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .padding(.bottom, 8)
                    .accessibilityHidden(true)
            }
            // In a space, which one: Today shows only its agents.
            if let space = ProjectPrefs.shared.space {
                HStack(spacing: 6) {
                    SpaceMark(space: space, size: 13)
                    Text(space.name)
                        .font(TextStyle.captionMedium)
                }
                .foregroundStyle(Palette.muted)
                .help("Showing \(space.name) only. ⌃0 shows every space.")
            }
            Text(words.title)
                .font(Look.site ? Fonts.display(30) : Fonts.sans(26, .semibold))
                .tracking(Look.site ? -0.4 : -0.5)
                .foregroundStyle(Palette.text)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Text(words.detail)
                    .font(Fonts.sans(14.5))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                if words.offersStart {
                    BoardLink(link: .init(title: "New task", symbol: "plus") { store.newAgent(in: nil) })
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    /// One box to ask Agentman, floating over the page's foot.
    private var ask: some View {
        ManagerBox(draft: $draft, attachments: $attachments, dropping: $dropping, sending: sending, keepsFooter: false, send: send)
            .frame(maxWidth: Self.column)
            .shadow(color: .black.opacity(0.07), radius: 18, y: 6)
            // Agentman's toasts keep clear of it.
            .anchorPreference(key: MessageBoxFrame.self, value: .bounds) { $0 }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 28)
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

/// A section's name on Today: the site's mono label in New, a quiet
/// heading in Classic.
private struct TodayLabel: View {
    let title: String
    let tint: Color

    var body: some View {
        Text(title)
            .eyebrow(tint, classic: Fonts.sans(13, .medium))
            .padding(.horizontal, 2)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Agents in short, one row each, opening with a click: to review, its
/// name and what it did in a line, with a Review button; working, its name
/// and what it is doing now; finished, its name and when.
private struct TodayList: View {
    enum Kind { case review, working, finished }

    let sessions: [Session]
    let kind: Kind

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(sessions.enumerated()), id: \.element.id) { index, session in
                if index > 0 {
                    Rectangle().fill(Palette.line).frame(height: 1).padding(.leading, 40)
                }
                if kind == .review {
                    TodayReviewRow(session: session)
                } else {
                    TodayListRow(session: session, finished: kind == .finished)
                }
            }
        }
        .look {
            $0.background(Palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.line))
        } classic: {
            $0.background(Palette.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.line))
        }
    }
}

/// An agent that finished something you haven't seen: what it did, in a
/// line, and the button to go and look.
private struct TodayReviewRow: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 11) {
            AgentMark(kind: session.kind, size: 14)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.name)
                    .font(Fonts.sans(13.5, .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                if let summary {
                    Text(inlineMarkdown(summary))
                        .font(Fonts.sans(13))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .help(summary)
                }
            }
            Spacer(minLength: 12)
            Button("Review", action: open)
                .buttonStyle(.brandSecondary)
                .help("Open \(session.name) to see what it did")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 56)
        .background { Rectangle().fill(Color.primary.opacity(hovering ? 0.03 : 0)) }
        .contentShape(Rectangle())
        .onTapGesture(perform: open)
        .onHover { hovering = $0 }
        // Its conversation, for what it said last when there's no brief.
        .onAppear { store.watch(session.id) }
        .onDisappear { store.unwatch(session.id) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: "Review", open)
    }

    /// Agentman's summary of it, or else what it said last: one line.
    private var summary: String? {
        let brief = store.manager.briefs[session.id]?.summary
        let text = brief.flatMap { $0.isEmpty ? nil : $0 } ?? BoardDigest.make(store.messages[session.id] ?? []).said
        return text.map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }
    }

    private func open() {
        store.selection = .agent(session.id)
    }
}

private struct TodayListRow: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    let finished: Bool
    @State private var hovering = false

    var body: some View {
        Button { store.selection = .agent(session.id) } label: {
            HStack(spacing: 11) {
                AgentMark(kind: session.kind, size: 14)
                    .frame(width: 16)
                Text(session.name)
                    .font(Fonts.sans(13.5, .medium))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text(line)
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if finished {
                    if let last = session.lastActivity {
                        Text(last.formatted(date: .omitted, time: .shortened))
                            .font(TextStyle.caption)
                            .monospacedDigit()
                            .foregroundStyle(Palette.faint)
                    }
                } else {
                    TaskMark(session: session)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 42)
            .background { Rectangle().fill(Color.primary.opacity(hovering ? 0.03 : 0)) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open \(session.name)")
    }

    /// What it is doing now, from Agentman's brief; or its project.
    private var line: String {
        let project = ProjectGroups.project(of: session.cwd).name
        if !finished, let now = store.manager.briefs[session.id]?.now, !now.isEmpty { return now }
        return project
    }
}

/// The agents Today shows, sorted into its parts: asking (needs you),
/// finished something not seen yet (ready to review), working, and the rest
/// that finished today. Archived agents are left out unless they ask.
struct TodayAgents: Equatable {
    var needsYou: [Session] = []
    var ready: [Session] = []
    var working: [Session] = []
    var finished: [Session] = []

    /// `waiting` are the agents Agentman has an open question about: they
    /// need you too, unless they are busy again.
    static func make(_ sessions: [Session], archived: (Session) -> Bool, waiting: Set<String> = [], news: (Session) -> Bool,
                     now: Date = .now) -> TodayAgents {
        var today = TodayAgents()
        let morning = Calendar.current.startOfDay(for: now)
        for session in sessions where session.state != .ended && !session.isHiddenFromLists {
            let state = AgentsStore.filterState(session)
            if state == .waitingInput || (waiting.contains(session.id) && state != .busy) {
                today.needsYou.append(session)
            } else if archived(session) {
                continue
            } else if state == .busy {
                today.working.append(session)
            } else if session.state == .idle, news(session) {
                today.ready.append(session)
            } else if let last = session.lastActivity, last >= morning {
                today.finished.append(session)
            }
        }
        let recent: (Session, Session) -> Bool = { ($0.lastActivityAt ?? 0) > ($1.lastActivityAt ?? 0) }
        // What has waited longest first; the rest, the latest first.
        today.needsYou.sort { ($0.lastActivityAt ?? 0) < ($1.lastActivityAt ?? 0) }
        today.ready.sort(by: recent)
        today.working.sort(by: recent)
        today.finished.sort(by: recent)
        return today
    }

    /// Which agent is where, for animating moves between the parts.
    var layout: [String] {
        needsYou.map { "n" + $0.id } + ready.map { "r" + $0.id } + working.map { "w" + $0.id } + finished.map { "f" + $0.id }
    }

    struct Words: Equatable {
        var title: String
        var detail: String
        /// Nothing at all going on: the way to start something.
        var offersStart = false
    }

    /// The heading and the line under it: how things stand, in words.
    func words(connected: Bool, loaded: Bool) -> Words {
        if !connected { return Words(title: "Not connected", detail: "Agentman can't reach am serve on this Mac right now.") }
        if !loaded { return Words(title: "Today", detail: "Loading agents…") }
        let asking = needsYou.count, done = ready.count, busy = working.count
        if asking > 0 {
            let title = asking == 1 ? "1 agent needs you" : "\(asking) agents need you"
            var parts: [String] = []
            if done > 0 { parts.append(done == 1 ? "1 more is done and ready to review." : "\(done) more are done and ready to review.") }
            if busy > 0 { parts.append(busy == 1 ? "1 is still working." : "\(busy) are still working.") }
            return Words(title: title, detail: parts.isEmpty ? "Reply here, or open an agent to view the full thread." : parts.joined(separator: " "))
        }
        if done > 0 {
            let title = done == 1 ? "1 agent finished" : "\(done) agents finished"
            let rest = busy == 0 ? "Nothing else is running." : busy == 1 ? "1 is still working." : "\(busy) are still working."
            return Words(title: title, detail: "Review \(done == 1 ? "its" : "their") changes. " + rest)
        }
        if busy > 0 {
            return Words(title: "Nothing needs you",
                         detail: (busy == 1 ? "1 agent is working." : "\(busy) agents are working.") + " You'll be notified when one finishes or needs input.")
        }
        return Words(title: "Nothing needs you", detail: "No agents are working right now.", offersStart: true)
    }
}
