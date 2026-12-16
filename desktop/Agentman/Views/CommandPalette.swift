import AppKit
import SwiftUI

/// ⌘K: every agent and everything the app does, by a few letters, in the
/// manner of the command menus in Linear, Raycast and Slack; and whatever
/// was typed can go to Agentman as a question.
struct CommandPalette: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsTab") private var settingsTab = "general"
    /// The editor it is open over; nil over the main window. There, agents
    /// and Agentman open in the editor's panel, and the rest brings the main
    /// window forward.
    var editor: EditorStore? = nil
    /// What is typed when it opens; tests open it with a search.
    var query = ""
    /// What the conversations said, for what was typed a moment ago.
    @State private var said: MessageSearchResults?
    @State private var searching: Task<Void, Never>?
    @State private var typedQuery = ""

    /// What the box says before anything is typed.
    static let placeholder = "Search tasks, messages, or commands…"

    /// One thing the palette can do.
    struct Command {
        let item: PaletteItem
        /// Extra words it answers to, beyond its title.
        var keywords = ""
        let run: () -> Void
    }

    /// What a comparison run types into it (AGENTMAN_TEST_PALETTE, Debug
    /// builds only; TestSnapshot.swift).
    private static var testQuery: String {
        #if DEBUG
        ProcessInfo.processInfo.environment["AGENTMAN_TEST_PALETTE"] ?? ""
        #else
        ""
        #endif
    }

    var body: some View {
        PaletteView(
            placeholder: Self.placeholder,
            results: results,
            choose: { item in
                store.showPalette = false
                if item.id.hasPrefix("ask:") {
                    ask(String(item.id.dropFirst(4)))
                } else if item.id.hasPrefix("newtask:") {
                    newTask(String(item.id.dropFirst(8)))
                } else if let said, let hit = said.hits.first(where: { "said:" + $0.id == item.id }) {
                    // The message, found in the whole thread: the main window's.
                    if editor != nil { openWindow(id: "main") }
                    store.open(hit, query: said.query)
                } else {
                    if editor != nil, !Self.staysInEditor(item.id) { openWindow(id: "main") }
                    commands(for: "").first { $0.item.id == item.id }?.run()
                }
            },
            dismiss: { store.showPalette = false },
            typed: search,
            status: pending ? "Searching conversations…" : nil,
            commandSubmit: { typed in
                let words = typed.trimmingCharacters(in: .whitespaces)
                guard !words.isEmpty else { return }
                store.showPalette = false
                newTask(words)
            },
            query: query.isEmpty ? Self.testQuery : query
        )
        .task { await store.loadFolders() }
    }

    /// The conversations are searched a moment after typing stops.
    private func search(_ query: String) {
        searching?.cancel()
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        typedQuery = trimmed
        guard AgentsStore.searchable(trimmed) else {
            said = nil
            return
        }
        searching = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            let results = await store.searchMessages(trimmed, limit: 20)
            guard !Task.isCancelled else { return }
            said = results
        }
    }

    private var pending: Bool {
        AgentsStore.searchable(typedQuery) && said?.query != typedQuery
    }

    /// Conversations whose messages have the words, under the tasks,
    /// leaving out a task already listed by its name.
    private func saidRows(listed: [PaletteItem]) -> [PaletteItem] {
        guard let said else { return [] }
        let shown = Set(listed.map(\.id))
        return said.hits.compactMap { hit in
            guard let session = hit.session, !shown.contains("agent:" + session.id) else { return nil }
            let project = ProjectGroups.project(of: session.cwd).name
            let when = hit.date.map { " · " + Relative.short($0) } ?? ""
            return PaletteItem(id: "said:" + hit.id, title: session.name, detail: project + when,
                               icon: "text.bubble", snippet: SearchWords.snippet(hit, query: said.query),
                               section: "In conversations")
        }
    }

    /// What a search shows: what is typed matched against the tasks, what
    /// their conversations said, and what can be done, in that order; with
    /// nothing typed, the tasks that matter now and the usual places. A
    /// question goes to Agentman first.
    private func results(_ query: String) -> [PaletteItem] {
        let all = commands(for: query)
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            let here = all.filter { $0.item.id.hasPrefix("here-") }
            let tasks = all.filter { $0.item.id.hasPrefix("agent:") }.prefix(8)
            let usual = ["new", "agentman", "agentman-chat", "usage", "away", "settings", "pair"]
            let doing = usual.compactMap { id in all.first { $0.item.id == id } }
            return (here + tasks + doing).map { Self.grouped($0.item) }
        }
        let ranked = all
            .filter { !$0.item.id.hasPrefix("ask:") && !$0.item.id.hasPrefix("newtask:") }
            .compactMap { command in
                [Fuzzy.score(trimmed, command.item.title), Fuzzy.score(trimmed, command.keywords)].compactMap { $0 }.max()
                    .map { (command.item, $0) }
            }
            .sorted { $0.1 > $1.1 }
            .map { Self.grouped($0.0) }
        let here = ranked.filter { $0.id.hasPrefix("here-") }
        let tasks = Array(ranked.filter { $0.id.hasPrefix("agent:") }.prefix(12))
        let said = saidRows(listed: tasks)
        let extra = all.map(\.item).filter { $0.id.hasPrefix("newtask:") || $0.id.hasPrefix("ask:") }.map(Self.grouped)
        let question = trimmed.hasSuffix("?") || trimmed.split(separator: " ").count >= 4
        let asking = extra.filter { $0.id.hasPrefix("ask:") }, starting = extra.filter { $0.id.hasPrefix("newtask:") }
        let doing = (question ? asking + starting : starting + asking)
            + ranked.filter { !$0.id.hasPrefix("here-") && !$0.id.hasPrefix("agent:") }.prefix(8)
        // A question, or nothing else found: what can be done comes first.
        if question || (tasks.isEmpty && said.isEmpty) {
            return doing + here + tasks + said
        }
        return here + tasks + said + doing
    }

    /// A row with the heading of its group: the task open now, the tasks,
    /// and what can be done.
    nonisolated static func grouped(_ item: PaletteItem) -> PaletteItem {
        var item = item
        if item.section == nil {
            item.section = item.id.hasPrefix("here-") ? "This task" : item.id.hasPrefix("agent:") ? "Tasks" : "Actions"
        }
        return item
    }

    /// The New task page, with what was typed in its box.
    private func newTask(_ words: String) {
        if editor != nil { openWindow(id: "main") }
        store.newTaskWords = words
        store.selection = .newAgent
    }

    private func ask(_ question: String) {
        openAgentman()
        Task { _ = await store.manager.send(question) }
    }

    /// What, chosen over an editor, happens in the editor itself.
    nonisolated static func staysInEditor(_ id: String) -> Bool {
        id.hasPrefix("agent:") || id == "agentman" || id == "agentman-chat" || id == "usage" || id.hasPrefix("editor:") || id == "open-folder"
    }

    private func openAgent(_ id: String) {
        if let editor {
            editor.panelRoute = .agent(id)
            editor.showAgentPanel = true
        } else {
            store.selection = .agent(id)
        }
    }

    private func openAgentman() {
        if let editor {
            editor.panelRoute = .agentman
            editor.showAgentPanel = true
        } else {
            store.selection = .manager
        }
    }

    private func commands(for query: String) -> [Command] {
        var commands: [Command] = []
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty {
            commands.append(Command(item: PaletteItem(id: "newtask:" + trimmed, title: "New task: “\(trimmed)”",
                                                      icon: "plus", shortcut: "⌘↩")) { newTask(trimmed) })
        }
        if !trimmed.isEmpty, store.manager.settings?.keySet == true {
            // The question rides in the row's id, to be asked when chosen.
            commands.append(Command(item: PaletteItem(id: "ask:" + trimmed, title: "Ask Agentman: “\(trimmed)”",
                                                      icon: "sparkles", tint: Palette.working)) { ask(trimmed) })
        }

        // The task open now, first; not over an editor, which has its own.
        if editor == nil, case .agent(let id) = store.selection, let session = store.session(id) {
            let folder = session.cwd
            commands.append(Command(item: PaletteItem(id: "here-editor", title: "Open Project in Editor", detail: session.name,
                                                      icon: "chevron.left.forwardslash.chevron.right")) {
                EditorOpener.open(folder: folder, with: openWindow)
            })
            commands.append(Command(item: PaletteItem(id: "here-terminal", title: "Open Terminal in Project", detail: session.name, icon: "terminal")) {
                RightPanel.showTerminal(in: folder)
            })
            commands.append(Command(item: PaletteItem(id: "here-rename", title: "Rename…", detail: session.name, icon: "pencil")) {
                store.renaming = id
            })
            commands.append(Command(item: PaletteItem(id: "here-sidechat", title: "Open Side Chat (/btw)", detail: session.name, icon: "bubble.left.and.bubble.right"), keywords: "btw side question") {
                RightPanel.show(.sideChat)
            })
            commands.append(Command(item: PaletteItem(id: "here-preview", title: "Toggle Preview Browser (⇧⌘B)", detail: session.name, icon: "globe"), keywords: "browser preview localhost inspect element screenshot ask changes console") {
                RightPanel.toggle(.preview)
            })
            commands.append(Command(item: PaletteItem(id: "here-fork", title: "Fork Thread", detail: session.name, icon: "arrow.triangle.branch")) {
                Task { store.actionError[id] = await store.forkSession(id) }
            })
            for kind in NewAgentView.kinds where kind != session.kind {
                commands.append(Command(
                    item: PaletteItem(id: "here-switch-\(kind)", title: "Switch to \(AgentName.of(kind))", detail: session.name, agentKind: kind),
                    keywords: "switch provider handoff \(kind) \(AgentName.of(kind))"
                ) {
                    store.stageProviderSwitch(for: id, to: kind)
                })
            }
        }

        // Tasks: those that need you first, then those working, then the
        // latest, then those paused and closed; each with how it stands.
        let rank: (Session) -> Int = {
            AgentsStore.filterState($0) == .waitingInput ? 0 : $0.state == .busy ? 1 : $0.isPaused ? 3 : $0.state == .ended ? 4 : 2
        }
        let tasks = (store.sidebarSessions + store.resting.closed).filter { !$0.isHiddenFromLists }.sorted {
            (rank($0), -($0.lastActivityAt ?? 0)) < (rank($1), -($1.lastActivityAt ?? 0))
        }
        for session in tasks {
            let project = ProjectGroups.project(of: session.cwd).name
            let (status, tint) = Self.standing(session)
            commands.append(Command(
                item: PaletteItem(id: "agent:" + session.id, title: session.name, detail: project,
                                  agentKind: session.kind, status: status, statusTint: tint),
                keywords: session.cwd + " " + project + " " + AgentName.of(session.kind)
            ) {
                openAgent(session.id)
            })
        }

        commands.append(Command(item: PaletteItem(id: "new", title: "New task", icon: "plus", shortcut: "⌘N")) {
            store.selection = .newAgent
        })
        commands.append(Command(item: PaletteItem(id: "agentman", title: "Today", detail: "Agents needing attention", icon: "sun.max"),
                                keywords: "home inbox agentman") {
            openAgentman()
        })
        commands.append(Command(item: PaletteItem(id: "agentman-chat", title: "Talk to Agentman", icon: "bubble.left.and.text.bubble.right"),
                                keywords: "chat conversation ask") {
            if let editor {
                editor.panelRoute = .agentman
                editor.showAgentPanel = true
            } else {
                store.openAgentmanChat()
            }
        })
        commands.append(Command(item: PaletteItem(id: "usage", title: "Usage", detail: "Spend and plan limits", icon: "chart.xyaxis.line"),
                                keywords: "cost tokens spend money limits") {
            if let editor { editor.showUsage = true } else { store.selection = .usage }
        })
        commands.append(Command(item: PaletteItem(id: "away", title: "Catch-Up Summary", icon: "clock.arrow.circlepath"),
                                keywords: "summary catch up") {
            store.showAway(since: store.away.last?.since ?? Date().addingTimeInterval(-3600))
        })
        commands.append(Command(item: PaletteItem(id: "open-folder", title: "Open a Folder in the Editor…",
                                                  icon: "chevron.left.forwardslash.chevron.right", shortcut: "⌘O")) {
            if let folder = EditorOpener.chooseFolder() { EditorOpener.open(folder: folder, with: openWindow) }
        })
        for folder in store.folders.prefix(8) {
            let name = (folder.path as NSString).lastPathComponent
            commands.append(Command(item: PaletteItem(id: "editor:" + folder.path, title: "Open \(name) in the Editor",
                                                      detail: (folder.path as NSString).abbreviatingWithTildeInPath,
                                                      icon: "chevron.left.forwardslash.chevron.right"), keywords: folder.path) {
                EditorOpener.open(folder: folder.path, with: openWindow)
            })
            commands.append(Command(item: PaletteItem(id: "terminal:" + folder.path, title: "Open a Terminal in \(name)",
                                                      detail: (folder.path as NSString).abbreviatingWithTildeInPath,
                                                      icon: "terminal"), keywords: folder.path + " shell") {
                EditorOpener.openTerminal(folder: folder.path, with: openWindow)
            })
        }

        commands.append(Command(item: PaletteItem(id: "settings", title: "Settings", icon: "gearshape", shortcut: "⌘,")) {
            store.showSettings()
        })
        commands.append(Command(item: PaletteItem(id: "pair", title: "Connect a Device…", detail: "Pair phone or tablet", icon: "qrcode"),
                                keywords: "pair phone iphone ipad qr code") {
            store.pairingRequested = true
            store.showSettings(.devices)
        })
        for page in SettingsPage.allCases {
            commands.append(Command(item: PaletteItem(id: "settings:" + page.rawValue, title: "Settings: \(page.title)", icon: page.icon),
                                    keywords: "preferences") {
                store.showSettings(page)
            })
        }
        for (value, title) in [("light", "Light Appearance"), ("dark", "Dark Appearance"), ("system", "Match System Appearance")] {
            commands.append(Command(item: PaletteItem(id: "appearance:" + value, title: title, icon: "circle.lefthalf.filled"),
                                    keywords: "theme mode") {
                UserDefaults.standard.set(value, forKey: "appearance")
                Appearance.apply(value)
            })
        }
        return commands
    }

    /// How a task stands, for its row's end.
    nonisolated static func standing(_ session: Session) -> (String?, Color) {
        if AgentsStore.filterState(session) == .waitingInput { return ("needs you", Palette.needsYouText) }
        if session.state == .busy { return ("working", Palette.muted) }
        if session.limit != nil { return ("out of usage", Palette.errorText) }
        if session.isPaused { return ("paused", Palette.faint) }
        if session.state == .ended { return ("ended", Palette.faint) }
        return (session.lastActivity.map { Relative.short($0) }, Palette.faint)
    }
}
