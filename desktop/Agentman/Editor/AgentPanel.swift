import SwiftUI

/// What an editor's agent panel shows: every agent and Agentman to pick
/// from, Agentman's conversation, or one agent's thread.
enum PanelRoute: Hashable {
    case agents
    case agentman
    case agent(String)
}

/// Agentman at the side of the code, in the manner of Cursor's and
/// Copilot's chat panes: it opens on the agent working in the editor's
/// folder; Back lists every agent and Agentman itself, and any of them can
/// be read and written to from here. `@` in its message box names files in
/// the folder.
struct AgentPanel: View {
    @Environment(AgentsStore.self) private var agents
    let editor: EditorStore

    var body: some View {
        let route = editor.panelRoute ?? .agents
        VStack(spacing: 0) {
            PanelHeader(editor: editor, route: route)
            Group {
                switch route {
                case .agents:
                    PanelAgentList(folder: editor.root.path) { editor.panelRoute = $0 }
                case .agentman:
                    ManagerChatView(inPanel: true)
                        .environment(\.openURL, OpenURLAction { [editor] in editor.followReplyLink($0, folder: nil) })
                        .onAppear { agents.showInPanel(nil) }
                        .onDisappear { agents.hideFromPanel(nil) }
                case .agent(let id):
                    if let next = agents.successor(of: id) {
                        // Cleared or switched in its terminal: follow it.
                        Color.clear.onAppear { editor.panelRoute = .agent(next) }
                    } else if let session = agents.session(id) {
                        AgentThreadView(session: session, inPanel: true, openChanges: { editor.review() },
                                        reviewing: editor.reviewPath != nil)
                            .equatable()
                            .environment(\.openURL, OpenURLAction { [editor] in editor.followReplyLink($0, folder: session.cwd) })
                            .id(id)
                            .onAppear { agents.showInPanel(id) }
                            .onDisappear { agents.hideFromPanel(id) }
                    } else {
                        PanelGone { editor.panelRoute = .agents }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(EditorInk.code)
        .environment(\.flatThread, true)
        .environment(\.fileMentions, editor.mentions)
        .task { editor.mentions.prepare() }
        // Images open full size over the editor, not Agentman's window.
        .environment(\.lightboxPlace, editor.root.path)
        // Lines picked in the code: to the agent shown, or the folder's.
        .onChange(of: editor.linesForAgent, initial: true) { _, lines in
            guard let lines else { return }
            editor.linesForAgent = nil
            var id: String?
            if case .agent(let shown) = editor.panelRoute { id = shown }
            if id == nil, let agent = Self.agent(for: editor.root.path, in: agents.sessions) {
                id = agent.id
                editor.panelRoute = .agent(agent.id)
            }
            guard let id else { return editor.flash("No agent is working in this folder") }
            agents.replyQuotes[id, default: []].append(ReplyQuote(text: lines.text, label: lines.label, raw: true))
            if let ask = lines.ask ?? (lines.edit ? "Change these lines: " : nil) { agents.composerPrefill[id] = ask }
        }
        // A file from the sidebar's menu, named at the start of the message.
        .onChange(of: editor.fileForAgent, initial: true) { _, path in
            guard let path else { return }
            editor.fileForAgent = nil
            let agent = shown ?? Self.agent(for: editor.root.path, in: agents.sessions)
            guard let agent else { return editor.flash("No agent is working in this folder") }
            editor.panelRoute = .agent(agent.id)
            agents.composerPrefill[agent.id] = Self.mention(path, root: editor.root.path, cwd: agent.cwd) + " "
        }
        .onAppear {
            // For screenshots and tests: the list, Agentman, or an agent.
            if editor.panelRoute == nil, let shown = ProcessInfo.processInfo.environment["AGENTMAN_PANEL"] {
                editor.panelRoute = shown == "agents" ? .agents : shown == "agentman" ? .agentman : .agent(shown)
            }
            if editor.panelRoute == nil {
                editor.panelRoute = Self.agent(for: editor.root.path, in: agents.sessions).map { .agent($0.id) } ?? .agents
            }
        }
    }

    /// The agent whose thread the panel is on.
    private var shown: Session? {
        if case .agent(let id) = editor.panelRoute { agents.session(id) } else { nil }
    }

    /// A file as a message names it: with @, from the agent's own folder
    /// when the file is in it; a path with a space in it, which @ would end
    /// at, in backticks.
    nonisolated static func mention(_ path: String, root: String, cwd: String) -> String {
        let full = URL(fileURLWithPath: root).appendingPathComponent(path).standardizedFileURL.path
        let base = URL(fileURLWithPath: cwd).standardizedFileURL.path
        let named = full.hasPrefix(base + "/") ? String(full.dropFirst(base.count + 1)) : full
        return named.contains(where: \.isWhitespace) ? "`\(named)`" : "@" + named
    }

    /// The agent working on a folder: one running in it, in a folder inside
    /// it, or in one around it; one that needs the user first, then one at
    /// work, then the folder's own, then the latest to do anything.
    static func agent(for folder: String, in sessions: [Session]) -> Session? {
        let folder = URL(fileURLWithPath: folder).standardizedFileURL.path
        let related = sessions.filter { session in
            let cwd = URL(fileURLWithPath: session.cwd).standardizedFileURL.path
            return session.state != .ended && (cwd == folder || cwd.hasPrefix(folder + "/") || folder.hasPrefix(cwd + "/"))
        }
        func rank(_ state: SessionState) -> Int {
            switch state {
            case .waitingInput: 0
            case .busy: 1
            case .idle: 2
            default: 3
            }
        }
        return related.min { a, b in
            if rank(a.state) != rank(b.state) { return rank(a.state) < rank(b.state) }
            let aHere = URL(fileURLWithPath: a.cwd).standardizedFileURL.path == folder
            let bHere = URL(fileURLWithPath: b.cwd).standardizedFileURL.path == folder
            if aHere != bHere { return aHere }
            return (a.lastActivity ?? .distantPast) > (b.lastActivity ?? .distantPast)
        }
    }
}

/// The panel's title row, as tall as the tab strip beside it: Back to the
/// list, what is open, and the ways out.
private struct PanelHeader: View {
    @Environment(AgentsStore.self) private var agents
    @Environment(\.openWindow) private var openWindow
    let editor: EditorStore
    let route: PanelRoute
    @State private var confirmNewChat = false
    @State private var overTitle = false

    var body: some View {
        HStack(spacing: 6) {
            // The name is the way to every agent and Agentman.
            if route == .agents {
                title.padding(.leading, 6)
            } else {
                Button { editor.panelRoute = .agents } label: {
                    HStack(spacing: 5) {
                        title
                        Image(systemName: "chevron.down")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(Palette.muted)
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(overTitle ? EditorInk.row : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { overTitle = $0 }
                .help("Switch agent: all agents and Agentman")
            }
            Spacer(minLength: 6)
            if case .agent(let id) = route, let session = agents.session(id) {
                PanelState(session: session)
            }
            switch route {
            case .agentman:
                if !agents.manager.entries.isEmpty {
                    HeaderButton(symbol: "plus.bubble", help: "Start a new conversation with Agentman") { confirmNewChat = true }
                }
                HeaderButton(symbol: "arrow.up.forward.app", help: "Open Agentman in its window") {
                    openWindow(id: "main")
                    agents.openAgentmanChat()
                }
            case .agent(let id):
                HeaderButton(symbol: "arrow.up.forward.app", help: "Open this agent in Agentman's window") {
                    openWindow(id: "main")
                    agents.selection = .agent(id)
                }
            case .agents:
                EmptyView()
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background(EditorInk.side)
        .overlay(alignment: .bottom) { Rectangle().fill(EditorInk.line).frame(height: 1) }
        .confirmationDialog("Start a new chat?", isPresented: $confirmNewChat) {
            Button("New Chat") {
                Task { agents.manager.problem = await agents.manager.reset() }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ManagerChatView.newChatMessage)
        }
    }

    @ViewBuilder private var title: some View {
        switch route {
        case .agents:
            Text("Agents")
                .font(Fonts.heading(13))
                .foregroundStyle(Palette.text)
        case .agentman:
            HStack(spacing: 7) {
                AgentmanBadge(size: 18)
                Text("Agentman")
                    .font(Fonts.heading(13))
                    .foregroundStyle(Palette.text)
                if agents.manager.thinking {
                    Text("Thinking…")
                        .font(Fonts.sans(11.5))
                        .foregroundStyle(Palette.muted)
                }
            }
        case .agent(let id):
            if let session = agents.session(id) {
                HStack(spacing: 7) {
                    AgentMark(kind: session.kind, size: 14)
                    Text(session.name)
                        .font(Fonts.sans(13, .medium))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .layoutPriority(1)
                }
            }
        }
    }
}

/// How the agent stands, at the header's end: done once its turn is over,
/// working, waiting on you.
private struct PanelState: View {
    let session: Session

    var body: some View {
        HStack(spacing: 5) {
            switch session.state {
            case .busy:
                Loader(size: 9)
                Text("Working").foregroundStyle(Palette.muted)
            case .waitingInput:
                Circle().fill(Palette.needsYou).frame(width: 6, height: 6)
                Text("Needs you").foregroundStyle(Palette.needsYouText)
            case .idle:
                Text("Done").foregroundStyle(Palette.muted)
            default:
                Text(PanelAgentList.state(session)).foregroundStyle(Palette.faint)
            }
        }
        .font(Fonts.sans(12))
        .lineLimit(1)
        .fixedSize()
    }
}

/// A small icon button in the panel's header.
private struct HeaderButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            AppIcon(symbol: symbol, size: 13.5)
                .foregroundStyle(hovering ? Palette.text : Palette.muted)
                .frame(width: 24, height: 24)
                .background(hovering ? EditorInk.row : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Agentman, then the agents in the editor's folder, then the rest.
private struct PanelAgentList: View {
    @Environment(AgentsStore.self) private var agents
    @Environment(\.openWindow) private var openWindow
    let folder: String
    let choose: (PanelRoute) -> Void

    var body: some View {
        let running = agents.sessions.filter { $0.state != .ended }
        let here = running.filter { Self.related($0.cwd, folder) }
        let elsewhere = running.filter { !Self.related($0.cwd, folder) }
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 2) {
                AgentmanRow { choose(.agentman) }
                    .padding(.bottom, 8)
                heading("This folder")
                ForEach(here) { row($0) }
                PanelRow {
                    openWindow(id: "main")
                    agents.newAgent(in: folder)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .frame(width: 20)
                        Text(here.isEmpty ? "Start an agent here" : "Start another agent here")
                            .font(Fonts.sans(13))
                            .foregroundStyle(Palette.textSecondary)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                }
                .help("Opens New Agent in Agentman, set to this folder")
                if !elsewhere.isEmpty {
                    heading("Elsewhere")
                        .padding(.top, 10)
                    ForEach(elsewhere) { row($0) }
                }
            }
            .padding(10)
        }
        .scrollIndicators(.never)
    }

    private func heading(_ text: String) -> some View {
        Text(text.uppercased())
            .font(TextStyle.label)
            .foregroundStyle(Palette.faint)
            .padding(.horizontal, 10)
            .padding(.bottom, 4)
    }

    private func row(_ session: Session) -> some View {
        PanelRow { choose(.agent(session.id)) } label: {
            AgentRow(session: session)
        }
        .help((session.cwd as NSString).abbreviatingWithTildeInPath)
    }

    static func related(_ cwd: String, _ folder: String) -> Bool {
        let cwd = URL(fileURLWithPath: cwd).standardizedFileURL.path
        let folder = URL(fileURLWithPath: folder).standardizedFileURL.path
        return cwd == folder || cwd.hasPrefix(folder + "/") || folder.hasPrefix(cwd + "/")
    }

    /// An agent's state in a word or two.
    static func state(_ session: Session) -> String {
        switch session.state {
        case .waitingInput: "Needs you"
        case .busy: "Working"
        case .idle: "Idle"
        case .ended: "Ended"
        case .unknown: ""
        }
    }
}

/// Agentman at the top of the list: its mark, what it has to say, and
/// anything new.
private struct AgentmanRow: View {
    @Environment(AgentsStore.self) private var agents
    let action: () -> Void

    var body: some View {
        PanelRow(action: action) {
            HStack(spacing: 10) {
                AgentmanBadge(size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Agentman")
                        .font(Fonts.sans(13.5, .medium))
                        .foregroundStyle(Palette.text)
                    Text(summary)
                        .font(Fonts.sans(11.5))
                        .foregroundStyle(attention ? Palette.needsYouText : Palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
        }
        .edged(12, depth: 2)
    }

    private var attention: Bool {
        !agents.manager.openCards.isEmpty || !agents.needsYou.isEmpty
    }

    /// The same line as the sidebar's Agentman row; when there's nothing
    /// to say, what this row is for.
    private var summary: String {
        let line = AgentmanCard.summary(decisions: agents.manager.openCards.count, waiting: agents.needsYou.count,
                                        unread: agents.viewingManager ? 0 : agents.manager.unread.count,
                                        working: agents.working.count, connected: agents.status == .connected)
        return line == "All quiet" ? "Ask about any of your agents" : line
    }
}

/// A row that highlights under the pointer and opens what it names.
private struct PanelRow<Label: View>: View {
    let action: () -> Void
    @ViewBuilder var label: Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(hovering ? Palette.fill : .clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// An agent that ended while its thread was open in the panel.
private struct PanelGone: View {
    let back: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text("This agent is no longer running.")
                .font(TextStyle.body)
                .foregroundStyle(Palette.textSecondary)
            Button("All Agents", action: back)
                .buttonStyle(EditorButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The edge between the editor and the panel: drag it to resize the panel, or
/// double-click to reset to its default width. Backed by an AppKit NSView
/// over the panel's own first 5pt, never over the code, where Monaco's
/// WKWebView would take its hover and drag events.
struct ColumnDivider: View {
    @Binding var width: Double
    let maximum: Double
    var defaultWidth: Double = 400
    @State private var start: Double?
    @State private var hovering = false
    @State private var dragging = false

    static let minimum = 300.0

    static func clamped(_ value: Double, maximum: Double) -> Double {
        min(max(value, Self.minimum), max(maximum, Self.minimum))
    }

    var body: some View {
        ZStack(alignment: .leading) {
            Color.clear
            Rectangle()
                .fill(dragging ? EditorInk.accent.opacity(0.6) : hovering ? Palette.muted.opacity(0.45) : EditorInk.line)
                .frame(width: dragging || hovering ? 2 : 1)
            ResizeDragHandle(
                axis: .horizontal,
                onStart: {
                    start = Self.clamped(width, maximum: maximum)
                },
                onDelta: { delta in
                    let from = start ?? Self.clamped(width, maximum: maximum)
                    start = from
                    width = Self.clamped(from + Double(delta), maximum: maximum)
                },
                onEnd: { start = nil },
                onDoubleClick: {
                    width = Self.clamped(defaultWidth, maximum: maximum)
                },
                onHover: { hovering = $0 },
                onDragging: { dragging = $0 }
            )
        }
        .frame(width: 5)
        .accessibilityHidden(true)
    }
}
