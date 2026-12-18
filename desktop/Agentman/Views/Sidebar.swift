import SwiftUI

/// The sidebar: New task and Today on top, then each project with the agents
/// working in it, one mark beside each for how it stands: an orange dot when
/// it needs you, the loader while it works, a tick when it finished
/// something you haven't looked at yet. Pinned agents come first in their
/// project. The filter shows one project alone, and under its agents what
/// ran there before, the archived too. Folded (⌃⌘S), the sidebar is the
/// rail (SidebarRail): the same things as tiles.
struct Sidebar: View {
    @Environment(\.windowHeaderLeading) private var headerLeading
    @Environment(AgentsStore.self) private var store
    @AppStorage(Sidebar.hiddenKey) private var hidden = false
    /// The project whose name is being edited in place.
    @State private var renamingProject: String?
    @AppStorage(Sidebar.closedKey) private var closedProjects = ""
    /// The project about to be taken off, with paused sessions in it.
    @State private var removing: ProjectGroup?

    /// For pictures: the filter's menu open.
    nonisolated(unsafe) static var pictureFilterMenu = false

    // Its width as T3 Code's: dragged, kept, double-click for the default;
    // never so wide that the conversation is squeezed.
    static let widthKey = "sidebarWidth"
    /// Folded into the rail.
    static let hiddenKey = "sidebarHidden"
    /// The projects folded shut, their keys a line each.
    static let closedKey = "sidebarClosedProjects"
    static let defaultWidth: Double = 264
    static let minWidth: Double = 208

    static func clamp(_ width: Double, window: CGFloat) -> CGFloat {
        CGFloat(min(max(width, minWidth), max(minWidth, Double(window) - 640)))
    }

    private var closed: Set<String> {
        Set(closedProjects.split(separator: "\n").map(String.init))
    }

    var body: some View {
        // The whole list, whatever was typed in search before: searching is
        // ⌘K's now.
        let sections = SidebarSections.make(store.sidebarSessions, choices: store.sidebarChoices)
        // Pinned agents first in their project. Names and pictures the user
        // set show at once.
        let prefs = ProjectPrefs.shared
        let _ = prefs.revision
        // Every project saved, with an agent in it or not. What closed there
        // or is archived shows only when filtered to it.
        let live = ProjectGroups.make(sections.pinned + sections.needsYou + sections.working + sections.active,
                                      saved: store.library?.projects ?? [], closed: store.resting.listedClosed)
        let filter = store.projectFilter
        // Unfiltered, every project at work but the hidden; filtered, the
        // one, hidden or not, with what ran there before.
        // ...and, in a space, only its projects.
        let groups = live.filter { !prefs.hidden.contains($0.id) && prefs.inSpace($0.id) }
        let chosen = filter.map { filter in
            live.first { $0.id == filter.id }
                ?? ProjectGroup(id: filter.id, name: ProjectGroups.project(of: filter.folder).name, folder: filter.folder,
                                sessions: [], colour: ProjectGroups.colourIndex(for: filter.id))
        }
        let earlier = filter.map { filter in
            ProjectGroups.earlier(
                in: chosen, archived: sections.archived.filter { ProjectGroups.project(of: $0.cwd).id == filter.id },
                recorded: (store.earlierByProject[filter.id] ?? []).filter { !$0.isHiddenFromLists })
        } ?? []
        let closed = closed
        let order = chosen.map { $0.sessions.map(\.id) + earlier.map(\.id) }
            ?? ProjectGroups.shown(groups: groups, closed: closed, earlier: nil).map(\.id)
        List {
            if let group = chosen {
                ProjectHeader(group: group, open: true, renaming: $renamingProject) {}
                    .agentContextMenu(width: 262) {
                        projectMenuHeader(group)
                    } content: {
                        projectMenu(group)
                    }
                ForEach(group.sessions) { row($0) }
                if !earlier.isEmpty {
                    EarlierHeading(count: earlier.count)
                    ForEach(earlier) { row($0) }
                } else if group.sessions.isEmpty, store.earlierByProject[group.id] != nil {
                    NothingHere(folder: group.folder)
                }
            } else {
                ForEach(groups) { group in
                    // With nothing in it to fold, a project opens on what
                    // ran there before.
                    ProjectHeader(group: group, open: !closed.contains(group.id), renaming: $renamingProject) {
                        if group.sessions.isEmpty { store.projectFilter = ProjectFilter(folder: group.folder) } else { toggle(group.id) }
                    }
                        .agentContextMenu(width: 262) {
                            projectMenuHeader(group)
                        } content: {
                            projectMenu(group)
                        }
                    if !closed.contains(group.id) {
                        ForEach(group.sessions) { row($0) }
                    }
                }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 18)
        // Filtered: what ran in the project before, read again as its agents
        // change, from every folder it has worked in, its old copies too.
        .task(id: "\(filter?.id ?? "")·\(chosen?.sessions.count ?? 0)·\(sections.archived.count)") {
            guard let filter else { return }
            await store.loadFolders()
            let known = store.folders.map(\.path).filter { ProjectGroups.project(of: $0).id == filter.id }
            await store.loadEarlier(project: filter.id, folders: [filter.folder] + (chosen?.sessions.map(\.cwd) ?? []) + known)
        }
        .confirmationDialog(
            removing.map { "Remove \($0.name) from the sidebar?" } ?? "",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button("Remove", role: .destructive) {
                if let id = removing?.id { Task { await store.removeProject(id) } }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("Its paused sessions go with it. Their conversations and the folder stay on your Mac, and the project comes back when you start a task there.")
        }
        .onMoveCommand { move($0, ids: order) }
        .scrollContentBackground(.hidden)
        .background(Palette.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 2) {
                    Spacer(minLength: 0)
                    ChromeButton(symbol: "magnifyingglass", help: "Search agents and messages (⌘K)") { store.showPalette = true }
                    ChromeButton(symbol: "sidebar.left", help: "Hide sidebar (⌃⌘S)") { hidden = true }
                }
                .padding(.leading, headerLeading)
                .padding(.trailing, 10)
                .frame(height: 32)
                NewTaskButton()
                    .padding(.horizontal, SidebarMetrics.margin)
                TodayRow()
                    .padding(.horizontal, SidebarMetrics.margin)
                // Above the list, so its menu opens over it.
                if !live.isEmpty || !sections.archived.isEmpty || filter != nil || !store.folders.isEmpty {
                    // Projects whose agents are all archived too: their
                    // folders may be past the daemon's recent ones.
                    ProjectsHeading(choices: FilterChoice.make(live: live, archived: ProjectGroups.make(sections.archived),
                                                               past: store.pastProjects(besides: Set(live.map(\.id))), hidden: prefs.hidden)) {
                        startInAnotherProject()
                    }
                    .padding(.horizontal, SidebarMetrics.margin)
                    .zIndex(1)
                }
            }
            .padding(.bottom, 2)
            .background(Palette.sidebar)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                GettingStarted()
                ConnectionFooter()
            }
        }
        .task { await store.loadFolders() }
        // The branch each agent is on, kept current as agents switch: the
        // thread's header and the workspace read it.
        .task {
            while !Task.isCancelled {
                await store.readBranches()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .overlay {
            if let space = prefs.space, groups.isEmpty, filter == nil, store.sessionsLoaded {
                EmptySpace(space: space)
            } else if store.sessions.isEmpty, live.isEmpty, store.status == .connected, filter == nil {
                if Look.site {
                    EmptySidebar { store.selection = .newAgent }
                        .padding(.top, 90)
                } else {
                    ContentUnavailableView {
                        Label("No agents yet", systemImage: "sparkles")
                    } description: {
                        Text("Start one here, or with am claude or am codex in a terminal.")
                    } actions: {
                        SmallButton(title: "New Task", symbol: "plus", primary: true) { store.selection = .newAgent }
                    }
                    .padding(.top, 120)
                }
            }
        }
    }

    @ViewBuilder private func projectMenuHeader(_ group: ProjectGroup) -> some View {
        DropMenuHeader(
            eyebrow: "Project",
            title: group.name,
            subtitle: (group.folder as NSString).abbreviatingWithTildeInPath
        ) {
            ProjectTile(group: group, size: 22)
        } trailing: {
            MenuHeaderPill(text: group.sessions.isEmpty ? "No tasks" : group.sessions.count == 1 ? "1 task" : "\(group.sessions.count) tasks")
        }
    }

    /// A project's menu, on its name.
    @ViewBuilder private func projectMenu(_ group: ProjectGroup) -> some View {
        let prefs = ProjectPrefs.shared
        DropMenuRow("New Task in \(group.name)", glyph: .newChat) { store.newAgent(in: group.folder) }
        DropMenuSection("Appearance")
        DropMenuRow("Rename…", glyph: .annotatePen) { renamingProject = group.id }
        DropMenuRow("Choose Picture…", glyph: .image) { prefs.choosePicture(for: group.id) }
        if prefs.icons[group.id] != nil {
            DropMenuRow("Remove Picture", glyph: .trash, role: .destructive) { prefs.removePicture(of: group.id) }
        }
        if !prefs.spaces.isEmpty {
            DropMenuSection("Space")
            ForEach(prefs.spaces) { space in
                DropMenuRow(title: space.name, checked: prefs.spaceOf[group.id] == space.id, icon: {
                    SpaceMark(space: space, size: 13)
                }) { prefs.move(group.id, to: space.id) }
            }
            DropMenuRow("No Space", symbol: "circle.dashed", checked: prefs.spaceOf[group.id] == nil) { prefs.move(group.id, to: "") }
        }
        DropMenuSection("Visibility")
        DropMenuToggle(
            title: "Folder notifications",
            glyph: .bell,
            isOn: Binding(
                get: { !NotificationPolicy.isMuted(group.folder) },
                set: { on in NotificationPolicy.setMuted(group.folder, !on) }
            )
        )
        if prefs.hidden.contains(group.id) {
            DropMenuRow("Show Project", glyph: .eye) { withAnimation(.easeOut(duration: 0.15)) { prefs.setHidden(group.id, false) } }
        } else {
            DropMenuRow("Hide Project", glyph: .eyeOff) { withAnimation(.easeOut(duration: 0.15)) { prefs.setHidden(group.id, true) } }
        }
        // Saved until it is removed. Not with an agent running in it, which
        // would keep it there.
        if store.library?.projects.contains(where: { $0.id == group.id }) == true, group.sessions.allSatisfy(\.isPaused) {
            DropMenuRow("Remove from Sidebar", glyph: .trash, role: .destructive) {
                if group.sessions.isEmpty { Task { await store.removeProject(group.id) } } else { removing = group }
            }
        }
    }

    private func toggle(_ project: String) {
        var shut = closed
        if shut.contains(project) { shut.remove(project) } else { shut.insert(project) }
        withAnimation(.easeOut(duration: 0.15)) {
            closedProjects = shut.sorted().joined(separator: "\n")
        }
    }

    /// A task in a folder not listed yet: pick it, then say what to do.
    private func startInAnotherProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Start a Task Here"
        panel.message = "Pick the project folder for a new task."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.newAgent(in: url.path)
    }

    private func row(_ session: Session, showProject: Bool = false) -> some View {
        TaskRow(session: session, showProject: showProject)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 1, leading: 10, bottom: 1, trailing: 10))
            .agentContextMenu(width: 268) {
                DropMenuHeader(
                    eyebrow: AgentName.of(session.kind),
                    title: session.name
                ) {
                    AgentMark(kind: session.kind, size: 17)
                } trailing: {
                    if session.isPaused { MenuHeaderPill(text: "Paused") } else { MenuHeaderPill.status(session.state) }
                }
            } content: {
                DropMenuSection("Thread")
                if store.revivable(session) {
                    DropMenuRow("Resume", glyph: .history) {
                        Task {
                            store.selection = .agent(session.id)
                            store.actionError[session.id] = await store.resume(session.id)
                        }
                    }
                }
                DropMenuRow("Rename…", glyph: .annotatePen) { store.renaming = session.id }
                if let own = session.originalName {
                    DropMenuRow("Reset name", glyph: .undo, subtitle: "“\(own)”") {
                        Task { await store.rename(session.id, to: "") }
                    }
                }
                DropMenuRow("Fork Thread", glyph: .gitFork) {
                    Task { _ = await store.forkSession(session.id) }
                }
                DropMenuSubmenu(title: "Switch Provider", glyph: .handoff, width: 224) {
                    DropMenuSection("Continue thread on")
                    ForEach(NewAgentView.kinds.filter { $0 != session.kind }, id: \.self) { kind in
                        DropMenuRow(title: AgentName.of(kind), icon: { AgentMark(kind: kind, size: 14) }) {
                            store.selection = .agent(session.id)
                            store.stageProviderSwitch(for: session.id, to: kind)
                        }
                    }
                }
                DropMenuSection("Organize")
                // One that closed is in neither list until it is resumed.
                if store.sidebarSessions.contains(where: { $0.id == session.id }) {
                    if store.isPinned(session.id) {
                        DropMenuRow("Unpin", glyph: .pin) { store.unpin(session.id) }
                    } else {
                        DropMenuRow("Pin", glyph: .pin) { store.pin(session.id) }
                    }
                    if store.isArchived(session) {
                        DropMenuRow("Unarchive", glyph: .stash) { store.unarchive(session.id) }
                    } else {
                        DropMenuRow("Archive", glyph: .stash) { store.archive(session.id) }
                    }
                }
                // Agentman speaks for the agents while it is on;
                // this one can speak for itself as well.
                if store.manager.on, session.state != .ended {
                    DropMenuToggle(
                        title: "Notify about this agent",
                        glyph: .bell,
                        isOn: Binding(
                            get: { session.alerts == true },
                            set: { on in Task { await store.setAlerts(session.id, on) } }
                        )
                    )
                }
                DropMenuToggle(
                    title: "Folder notifications",
                    glyph: .bell,
                    isOn: Binding(
                        get: { !NotificationPolicy.isMuted(session.cwd) },
                        set: { on in NotificationPolicy.setMuted(session.cwd, !on) }
                    )
                )
                if session.isPaused {
                    DropMenuDivider()
                    DropMenuRow("Close Session", glyph: .xCircle) { Task { store.actionError[session.id] = await store.end(session.id) } }
                }
                if AgentThreadView.endable(session) {
                    DropMenuDivider()
                    DropMenuRow("End Session…", glyph: .xCircle, role: .destructive) { store.confirmEnd = session.id }
                }
            }
    }

    /// Up and down step through the agents as listed; up from the first
    /// opens Today.
    private func move(_ direction: MoveCommandDirection, ids: [String]) {
        guard !ids.isEmpty, direction == .up || direction == .down else { return }
        guard case .agent(let current) = store.selection, let at = ids.firstIndex(of: current) else {
            if direction == .down { store.selection = .agent(ids[0]) }
            return
        }
        if direction == .down {
            if at + 1 < ids.count { store.selection = .agent(ids[at + 1]) }
        } else {
            store.selection = at == 0 ? .manager : .agent(ids[at - 1])
        }
    }
}

/// The one way to start work: the window's darkest button, so it is never
/// hard to find. ⌘N does the same.
private struct NewTaskButton: View {
    @Environment(AgentsStore.self) private var store
    @State private var hovering = false

    var body: some View {
        Button { store.newAgent(in: nil) } label: {
            HStack(spacing: 9) {
                VectorIcon(glyph: .plus, size: 15, weight: .bold)
                Text("New task")
                    .font(Fonts.sans(13.5, .medium))
                Spacer(minLength: 4)
                Text("⌘N")
                    .font(Fonts.sans(11.5))
                    .foregroundStyle(SidebarInk.faint)
            }
            .foregroundStyle(SidebarInk.text)
            .padding(.horizontal, 11)
            .frame(height: 32)
            .background(SidebarInk.fill.opacity(hovering ? 0.88 : 1), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Start a new task (⌘N)")
        .accessibilityLabel("New task")
    }
}

/// The New task button's colours: ink with white on it, turned round in
/// the dark.
enum SidebarInk {
    static let fill = Color(light: 0x161210, dark: 0xF2ECE6)
    static let text = Color(light: 0xFFFFFF, dark: 0x161210)
    static let faint = Color(light: 0x8F8F8F, dark: 0x7A746E)
}

/// Today: what needs you, and Agentman's say on the rest. Its count is what
/// waits on you: agents asking, and Agentman's own decisions.
private struct TodayRow: View {
    @Environment(AgentsStore.self) private var store
    @State private var hovering = false

    var body: some View {
        Button { store.selection = .manager } label: {
            HStack(spacing: 10) {
                AgentmanBadge(size: 18)
                Text("Today")
                    .font(Fonts.sans(13.5, .medium))
                    .foregroundStyle(Palette.text)
                Spacer(minLength: 4)
                if waiting > 0 {
                    Text(String(waiting))
                        .font(Fonts.sans(11, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 18, minHeight: 18)
                        .background(Palette.needsYou, in: Capsule())
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background { SidebarHighlight(selected: selected, hovering: hovering, radius: 9) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Today (⌥⌘0)")
        .accessibilityLabel(waiting > 0 ? "Today, \(waiting) need you" : "Today")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var selected: Bool { store.selection == .manager || store.selection == nil }
    /// The agents asking, as Today lists them.
    private var waiting: Int { store.today.needsYou.count }
}

/// The open row's card, and the pointer's fainter one, for what sits outside
/// the list: Today, a project's tile in the rail.
struct SidebarHighlight: View {
    var selected: Bool
    var hovering: Bool
    var radius: CGFloat = 8

    var body: some View {
        if Look.site, selected {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .hardShadowFill(Palette.surface, shadow: Palette.edge, depth: 2)
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
        } else {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(Color.primary.opacity(selected ? 0.08 : hovering ? 0.05 : 0))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(selected ? 0.08 : 0)))
        }
    }
}

/// "Projects"; the filter, which shows one project alone with what ran
/// there before; and the + that starts a task in a folder not listed yet.
private struct ProjectsHeading: View {
    @Environment(AgentsStore.self) private var store
    let choices: [FilterChoice]
    let add: () -> Void
    @State private var open = Sidebar.pictureFilterMenu
    @State private var width: CGFloat = 240

    var body: some View {
        HStack(spacing: 4) {
            Text("Projects")
                .font(Fonts.sans(12.5, .medium))
                .foregroundStyle(Palette.muted)
            Spacer(minLength: 4)
            if let filter = store.projectFilter {
                FilterChip(name: choices.first { $0.id == filter.id }?.group.name ?? ProjectGroups.project(of: filter.folder).name) {
                    store.projectFilter = nil
                }
            }
            // The card as wide as the heading and under it, not run off the
            // sidebar's edge: its right edge past the + to the heading's.
            DropMenu(open: $open, edge: .trailing, width: max(width, 250), shift: 4 + 20 + SidebarMetrics.inset) {
                VectorIcon(glyph: .filter, size: 14.5, weight: store.projectFilter != nil ? .duotone : .bold)
                    .foregroundStyle(store.projectFilter != nil ? (Look.site ? Palette.prompt : Palette.working) : (open ? Palette.text : Palette.textSecondary))
                    .frame(width: 22, height: 20)
                    .background(open ? AskInk.chip : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .contentShape(Rectangle())
            } header: {
                DropMenuHeader(eyebrow: "Filter", title: "Show agents in")
            } content: {
                DropMenuRow("All projects", glyph: .layoutGrid, checked: store.projectFilter == nil) {
                    store.projectFilter = nil
                }
                if !choices.isEmpty {
                    DropMenuSection("Projects")
                    ScrollView {
                        VStack(spacing: 2) {
                            ForEach(choices) { choice in
                                DropMenuRow(
                                    title: choice.group.name,
                                    note: choice.hidden ? "hidden" : nil,
                                    trailing: choice.active > 0 ? "\(choice.active) active" : nil,
                                    checked: store.projectFilter?.id == choice.id,
                                    icon: { ProjectTile(group: choice.group, size: 16) }
                                ) {
                                    store.projectFilter = ProjectFilter(folder: choice.group.folder)
                                }
                            }
                        }
                    }
                    .scrollIndicators(.automatic)
                    .frame(maxHeight: 300)
                }
                DropMenuDivider()
                DropMenuRow("Choose a folder…", glyph: .folder) { chooseFolder() }
            }
            .help("Filter to one project, including past sessions")
            .accessibilityLabel("Filter by project")
            Button(action: add) {
                VectorIcon(glyph: .plus, size: 14.5, weight: .bold)
                    .foregroundStyle(Palette.textSecondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Start a task in another project")
            .accessibilityLabel("Start a task in another project")
        }
        .padding(.horizontal, SidebarMetrics.inset)
        .background { GeometryReader { proxy in Color.clear.onAppear { width = proxy.size.width }
            .onChange(of: proxy.size.width) { _, now in width = now } } }
        .padding(.top, 6)
    }

    /// Any folder: what ran there, even with nothing listed for it.
    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Show"
        panel.message = "Pick a folder to see the agents that worked in it."
        panel.directoryURL = URL(fileURLWithPath: store.projectFilter?.folder ?? NSHomeDirectory())
        guard panel.runModal() == .OK, let url = panel.url else { return }
        store.projectFilter = ProjectFilter(folder: url.path)
    }
}

/// The project the sidebar is filtered to, beside the filter; × shows them
/// all again.
private struct FilterChip: View {
    let name: String
    let clear: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: clear) {
            HStack(spacing: 5) {
                Text(name)
                    .font(Fonts.sans(12, .medium))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                VectorIcon(glyph: .close, size: 9.5, lineWidth: 1.6)
                    .foregroundStyle(hovering ? Palette.text : Palette.muted)
            }
            .padding(.leading, 8)
            .padding(.trailing, 7)
            .frame(height: 20)
            .background(AskInk.chip, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Show all projects")
        .accessibilityLabel("Filtered to \(name). Click to show all projects")
    }
}

/// A project's name over its agents, with its tile. Clicking folds it; shut,
/// it says how many agents it holds and whether one needs you. With none,
/// there is nothing to fold, and clicking shows what ran there before.
private struct ProjectHeader: View {
    let group: ProjectGroup
    let open: Bool
    @Binding var renaming: String?
    let toggle: () -> Void
    @State private var hovering = false
    @State private var name = ""
    @FocusState private var editing: Bool

    var body: some View {
        HStack(spacing: 9) {
            ProjectTile(group: group, size: 18)
            if renaming == group.id {
                // Return keeps it; Escape, or leaving it, doesn't; empty
                // gives back the folder's name.
                TextField("Name", text: $name)
                    .textFieldStyle(.plain)
                    .font(Fonts.sans(13.5, .semibold))
                    .focused($editing)
                    .onSubmit {
                        ProjectPrefs.shared.rename(group.id, to: name)
                        renaming = nil
                    }
                    .onExitCommand { renaming = nil }
                    .onAppear {
                        name = group.name
                        DispatchQueue.main.async { editing = true }
                    }
                    .onChange(of: editing) { _, now in if !now, renaming == group.id { renaming = nil } }
            } else {
                Text(group.name)
                    .font(Fonts.sans(13.5, .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if !open {
                if group.sessions.contains(where: { AgentsStore.filterState($0) == .waitingInput }) {
                    Circle().fill(Palette.needsYou).frame(width: 7, height: 7)
                }
                if !group.sessions.isEmpty {
                    Text(String(group.sessions.count))
                        .font(TextStyle.caption)
                        .monospacedDigit()
                        .foregroundStyle(Palette.faint)
                }
            }
            if !group.sessions.isEmpty {
                VectorIcon(glyph: .forward, size: 10.5)
                    .foregroundStyle(Palette.faint)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .opacity(hovering || !open ? 1 : 0)
            }
        }
        .padding(.horizontal, SidebarMetrics.inset)
        .frame(height: 30)
        .padding(.top, 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: toggle)
        .onHover { hovering = $0 }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits([.isHeader, .isButton])
        .accessibilityValue(open ? "Open" : "Closed")
    }
}

/// A project's tile: its folder's logo when it has one, else its first
/// letter on a colour of its own, the same each time.
struct ProjectTile: View {
    let group: ProjectGroup
    var size: CGFloat = 18

    /// As many as ProjectGroups.colourCount.
    private static let colours: [Color] = [
        Color(light: 0xFF6A2B, dark: 0xFF7D45), Color(light: 0x3268F5, dark: 0x5B86FF),
        Color(light: 0x12A66A, dark: 0x2BC784), Color(light: 0x7C5CFF, dark: 0x9A80FF),
        Color(light: 0xE0457B, dark: 0xF06A96), Color(light: 0x0E9AA7, dark: 0x2CB9C5),
        Color(light: 0xC98A0B, dark: 0xE0A52E),
    ]

    var body: some View {
        if let image = ProjectPrefs.shared.picture(for: group.id) ?? logo {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
                .accessibilityHidden(true)
        } else {
            Text(String(group.name.prefix(1)).lowercased())
                .font(Fonts.sans(size * 0.6, .bold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Self.colours[group.colour % Self.colours.count], in: RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
                .accessibilityHidden(true)
        }
    }

    private var logo: NSImage? {
        for session in group.sessions + group.closed {
            if let image = FolderLogos.image(cwd: session.cwd, icon: session.folderIcon) { return image }
        }
        return nil
    }

}

/// Filtered to a project, over what ran there before.
private struct EarlierHeading: View {
    let count: Int

    var body: some View {
        HStack(spacing: 6) {
            Text("Earlier").font(Fonts.sans(12.5))
            Text(String(count)).font(Fonts.sans(11.5)).foregroundStyle(Palette.faint)
            Spacer(minLength: 0)
        }
        .foregroundStyle(Palette.muted)
        .padding(.leading, TaskRow.indent + 18)
        .padding(.top, 6)
        .frame(height: 30)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Filtered to a folder no agent has worked in.
private struct NothingHere: View {
    @Environment(AgentsStore.self) private var store
    let folder: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("No sessions in this project yet.")
                .font(Fonts.sans(12.5))
                .foregroundStyle(Palette.muted)
            Button("New task here") { store.newAgent(in: folder) }
                .buttonStyle(.plain)
                .font(Fonts.sans(12.5, .medium))
                .foregroundStyle(Palette.text)
        }
        .padding(.leading, TaskRow.indent + 18)
        .padding(.vertical, 6)
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

/// One agent under its project: its logo, its name, and its mark. Earlier
/// ones, out of their project, name it on the right.
private struct TaskRow: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    var showProject = false
    @AppStorage(AgentColors.settingKey) private var colorBy: AgentColorBy = .none
    @State private var hovering = false

    /// Under the project's name: past its tile and the gap.
    static let indent: CGFloat = SidebarMetrics.inset + 27

    var body: some View {
        // Archived, its colour goes grey with the rest of it.
        let archived = store.isArchived(session) || (session.state == .ended && !session.isPaused)
        let tint = AgentColors.color(for: session, by: colorBy).map { archived ? Palette.faint : $0 }
        HStack(spacing: 8) {
            AgentMark(kind: session.kind, size: 13, muted: archived)
            if store.renaming == session.id {
                RenameField(session: session)
            } else {
                Text(session.name)
                    .font(Fonts.sans(13.5, selected ? .medium : .regular))
                    .foregroundStyle(archived ? Palette.muted : Palette.text)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            let sides = store.sideChats(for: session.id)
            if !sides.isEmpty {
                HStack(spacing: 3) {
                    VectorIcon(glyph: .sideChat, size: 12.5, weight: .duotone)
                        .foregroundStyle(Palette.skillTag.opacity(0.85))
                    if sides.count > 1 {
                        Text("\(sides.count)").font(Fonts.mono(9.5))
                    }
                }
                .foregroundStyle(Palette.faint)
                .help("\(sides.count) side chat\(sides.count == 1 ? "" : "s")")
            }
            if store.isPinned(session.id) {
                VectorIcon(glyph: .pin, size: 11.5, weight: .duotone)
                    .foregroundStyle(Palette.gitModified)
                    .rotationEffect(.degrees(45))
                    .accessibilityLabel("Pinned")
            }
            if showProject {
                Text(ProjectGroups.project(of: session.cwd).name)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
            }
            TaskMark(session: session)
        }
        .padding(.leading, showProject ? SidebarMetrics.inset + 2 : Self.indent)
        .padding(.trailing, SidebarMetrics.inset + 2)
        .frame(height: 30)
        .contentShape(Rectangle())
        .onTapGesture { store.selection = .agent(session.id) }
        .onHover { hovering = $0 }
        // The box starts where the task does, just before its mark, not at
        // the sidebar's edge under its project's tile.
        .listRowBackground(RowHighlight(selected: selected, hovering: hovering, tint: tint,
                                        leading: showProject ? RowHighlight.edge : RowHighlight.edge + Self.indent - 8))
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { store.selection = .agent(session.id) }
    }

    private var selected: Bool { store.selection == .agent(session.id) }

    /// What the mark means, and what it asks while it needs you.
    private var help: String {
        if AgentsStore.filterState(session) == .waitingInput {
            return session.question?.title ?? session.question?.prompt ?? "Waiting for your answer"
        }
        if session.isPaused { return "\(session.name): paused. Open it and send a message to continue." }
        if let limit = session.limit, session.state != .busy { return limit.label }
        if session.state == .busy { return "\(session.name): working" }
        if session.originalName != nil { return "Renamed from “\(session.originalName ?? "")”" }
        return session.name
    }
}

/// How an agent stands, in the fewest pixels: an orange dot when it needs
/// you, the loader while it works, a struck red ring while it is out of
/// usage, a green tick when it finished something you haven't seen, and
/// nothing when there is nothing to say.
struct TaskMark: View {
    let session: Session

    var body: some View {
        Group {
            if AgentsStore.filterState(session) == .waitingInput {
                Circle().fill(Palette.needsYou).frame(width: 7, height: 7)
                    .accessibilityLabel("Needs you")
            } else if session.isPaused {
                PausedMark()
            } else if session.state == .busy {
                Loader(size: 10)
                    .accessibilityLabel("Working")
            } else if session.limit != nil {
                StateDot(state: .outOfUsage)
            } else if SeenAgents.shared.hasNews(session) {
                VectorIcon(glyph: .check, size: 11, lineWidth: 1.7)
                    .foregroundStyle(Palette.ok)
                    .accessibilityLabel("Finished")
            }
        }
        .frame(width: 12, height: 12)
    }
}

/// Behind a row: grey with a hairline edge while it is open, fainter under
/// the pointer, as Agentman's card is. The colour the user picked for its
/// folder or project, if any, is a thin bar on the sidebar's own edge, out
/// of the row's way.
private struct RowHighlight: View {
    var selected: Bool
    var hovering: Bool
    var tint: Color?
    /// Where the box starts, from the sidebar's edge.
    var leading: CGFloat = RowHighlight.edge

    /// The list's own margin: a row's box goes no nearer the sides.
    static let edge: CGFloat = 10

    var body: some View {
        highlight
            .overlay(alignment: .leading) {
                if let tint {
                    UnevenRoundedRectangle(bottomTrailingRadius: 1, topTrailingRadius: 1, style: .continuous)
                        .fill(tint)
                        .frame(width: 4)
                        .padding(.vertical, 9)
                        .accessibilityHidden(true)
                }
            }
    }

    /// In New, the open row is a card of its own: raised on the cream, its
    /// shadow kept inside the row so the list doesn't cut it off.
    @ViewBuilder private var highlight: some View {
        if Look.site, selected {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .hardShadowFill(Palette.surface, shadow: Palette.edge, depth: 3)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth)
                )
                .padding(.leading, leading)
                .padding(.trailing, Self.edge)
                .padding(.top, 1)
                .padding(.bottom, 4)
        } else {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.primary.opacity(selected ? 0.10 : hovering ? 0.05 : 0))
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(selected ? 0.10 : 0))
                )
                .padding(.leading, leading)
                .padding(.trailing, Self.edge)
                .padding(.vertical, 1)
        }
    }
}

/// Every row's mark sits in one column, so every name starts at the same
/// edge, and Agentman's above them.
private enum SidebarMetrics {
    static let mark: CGFloat = 22
    static let gap: CGFloat = 10
    /// Inside the selection's highlight, so a row's contents keep clear of
    /// its edges as they do of its top and bottom.
    static let inset: CGFloat = 5
    /// A section's title starts where the marks do.
    static let header: CGFloat = 7
    /// The list's highlight stops this far from the sidebar's sides, and
    /// Agentman's card does too.
    static let margin: CGFloat = 10
    /// The List's own room beside a row, inside the row's insets. What sits
    /// below the List adds it to line up with the rows.
    static let list: CGFloat = 8
}

/// Agentman, pinned at the top: its mark, what it has to say, and anything
/// new since the user last looked.
struct AgentmanCard: View {
    @Environment(AgentsStore.self) private var store
    @State private var hovering = false

    var body: some View {
        Button {
            store.selection = .manager
        } label: {
            HStack(spacing: 11) {
                AgentmanBadge(size: 19)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Agentman")
                        .font(Fonts.sans(13, .medium))
                        .foregroundStyle(Palette.text)
                    Text(summary)
                        .font(Fonts.sans(12))
                        .foregroundStyle(attention ? Palette.needsYouText : Palette.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .look {
                $0.edged(12, fill: background, depth: selected ? 5 : 4, lineWidth: 2)
            } classic: {
                $0.background(background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(Palette.line.opacity(selected ? 1 : 0))
                    )
            }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .padding(.horizontal, SidebarMetrics.margin)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .help("Agentman (⌥⌘0)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var selected: Bool {
        store.selection == .manager || store.selection == nil
    }

    /// Agentman's own card, in the site's cream with the edge; a shade
    /// deeper while it is open or under the pointer. In the Classic theme,
    /// grey like a selected row when it is open; otherwise a card of its
    /// own, white on a light sidebar, so it never passes for the selection.
    private var background: Color {
        if Look.site {
            return selected || hovering ? Palette.cream.mix(with: Palette.edge, by: 0.06) : Palette.cream
        }
        if selected { return Palette.fill }
        return hovering ? Palette.fill.opacity(0.6) : .clear
    }

    /// What arrived since the user last looked at the conversation.
    private var unread: Int {
        store.viewingManager ? 0 : store.manager.unread.count
    }

    private var attention: Bool {
        store.manager.openCards.count > 0 || !store.needsYou.isEmpty
    }

    /// One line, the most pressing thing first: what Agentman needs you to
    /// decide, agents waiting on you, what it said since you last looked,
    /// who is working. One number, in words; there used to be a badge too,
    /// counting something else.
    private var summary: String {
        Self.summary(decisions: store.manager.openCards.count, waiting: store.needsYou.count, unread: unread,
                     working: store.working.count, connected: store.status == .connected)
    }

    nonisolated static func summary(decisions: Int, waiting: Int, unread: Int, working: Int, connected: Bool) -> String {
        if decisions > 0 { return decisions == 1 ? "1 thing needs you" : "\(decisions) things need you" }
        if waiting > 0 { return waiting == 1 ? "1 agent needs you" : "\(waiting) agents need you" }
        if unread > 0 { return unread == 1 ? "1 new message" : "\(unread) new messages" }
        if working > 0 { return working == 1 ? "1 agent working" : "\(working) agents working" }
        // Quiet is only known while connected.
        return connected ? "All quiet" : "Not connected"
    }
}

/// The desktop app's own icon, including its macOS optical inset.
struct AgentmanBadge: View {
    var size: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Image(nsImage: NSImage(named: NSImage.applicationIconName) ?? NSImage())
            .resizable()
            .interpolation(.high)
            .scaledToFit()
            .frame(width: size, height: size)
            // Its black square sank into a dark window; a faint light edge,
            // following its own shape, keeps it there.
            .shadow(color: .white.opacity(scheme == .dark ? 0.35 : 0), radius: 0.6)
            .accessibilityHidden(true)
    }
}

struct AgentRow: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    /// What a search found in its conversation, shown under it.
    var match: SearchHit?
    var query = ""

    /// The dot's column, and the room after it: the second line starts under
    /// the title.
    private static let dot: CGFloat = 9
    private static let afterDot: CGFloat = 8

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            // What and when: its state, its title, how long since it last
            // did anything.
            HStack(spacing: Self.afterDot) {
                StateDot(state: dotState)
                    .frame(width: Self.dot, height: Self.dot)
                if store.renaming == session.id {
                    RenameField(session: session)
                } else {
                    Text(session.name)
                        .font(Fonts.sans(13.5, .medium))
                        .foregroundStyle(session.state == .ended || store.isArchived(session) ? Palette.muted : Palette.text)
                        .lineLimit(1)
                        .help(session.originalName.map { "Renamed from “\($0)”" } ?? session.name)
                }
                Spacer(minLength: 4)
                when
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
            }
            // Who and where: the agent's logo, then its folder and branch,
            // or what it asks while it needs you.
            HStack(spacing: 6) {
                AgentMark(kind: session.kind, size: 12, muted: store.isArchived(session))
                place
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .font(TextStyle.caption)
            .padding(.leading, Self.dot + Self.afterDot)
            if let match {
                Text(SearchWords.snippet(match, query: query))
                    .font(TextStyle.caption)
                    .lineLimit(2)
                    .help(match.snippet)
                    .padding(.leading, Self.dot + Self.afterDot)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, SidebarMetrics.inset)
        .accessibilityElement(children: .combine)
    }

    private var waiting: Bool { AgentsStore.filterState(session) == .waitingInput }

    private var dotState: StateDot.Kind {
        if waiting { return .needsYou }
        if session.state == .busy { return .working }
        return session.limit != nil ? .outOfUsage : .idle
    }

    /// What it asks, while it needs you.
    private var detail: String {
        session.question?.title ?? session.question?.prompt ?? "Waiting for your answer"
    }

    /// Its folder, then what it asks while it needs you, or its branch and
    /// the dev servers it runs.
    private var place: Text {
        let folder = Worktrees.label(session.cwd)
        if waiting {
            return Text("\(folder) · \(detail)").foregroundStyle(Palette.needsYouText)
        }
        // When it's back is what matters while it's out, so it has the line.
        if let limit = session.limit, session.state != .busy {
            return Text(limit.label).foregroundStyle(Palette.errorText)
        }
        var line = Text(folder)
        if let branch = store.branches[session.cwd] {
            line = line + Text(" · \(branch)")
        }
        if let servers = session.servers, !servers.isEmpty {
            line = line + Text(" · ") + Text(servers.map { ":\($0.port)" }.joined(separator: " ")).font(Fonts.mono(10.5))
        }
        return line.foregroundStyle(Palette.muted)
    }

    /// At the top right: how long since it last did anything, or that it
    /// has ended.
    @ViewBuilder private var when: some View {
        if session.state == .ended, match == nil {
            Text("Ended")
        } else if let last = session.lastActivity {
            Text(Relative.short(last)).monospacedDigit()
        }
    }
}

/// An agent's state, before its title, in the same colours everywhere:
/// orange when it needs you, the loader turning while it works, a grey
/// ring while it waits for something to do.
struct StateDot: View {
    enum Kind { case needsYou, working, idle, outOfUsage }
    let state: Kind

    var body: some View {
        switch state {
        case .needsYou:
            Circle()
                .fill(Palette.needsYou)
                .frame(width: 8, height: 8)
                .accessibilityLabel("Needs you")
        case .working:
            Loader(size: 9)
        case .idle:
            Circle()
                .strokeBorder(Palette.faint, lineWidth: 1.5)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
        case .outOfUsage:
            // A red ring, struck through: stopped until its plan resets.
            ZStack {
                Circle().strokeBorder(Palette.error, lineWidth: 1.5)
                Rectangle().fill(Palette.error).frame(width: 1.5, height: 9).rotationEffect(.degrees(45))
            }
            .frame(width: 8, height: 8)
            .accessibilityLabel("Out of usage")
        }
    }
}

/// Whether the app can reach `am serve`, and which version it is; while the
/// app sets the daemon up by itself, how that goes; and when am serve is
/// newer than the app, the update that matches it (AppCatchUp), a click
/// away.
struct ConnectionFooter: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @AppStorage("settingsTab") private var settingsTab = "general"

    var body: some View {
        if quiet {
            // All well: nothing to say, so only the two buttons.
            // The spaces beside the two buttons, or on a line above them
            // when there are more than fit there.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 6) {
                    SettingsButton()
                    UsageButton()
                    Spacer(minLength: 10)
                    SpaceSwitcher()
                }
                VStack(alignment: .leading, spacing: 8) {
                    SpaceSwitcher(scrolls: true)
                    HStack(spacing: 6) {
                        SettingsButton()
                        UsageButton()
                        Spacer()
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(Palette.sidebar)
            .help(connectedHelp)
        } else {
            status
        }
    }

    /// Connected, with no update or setup to tell of.
    private var quiet: Bool {
        store.status == .connected && store.setup.note == nil && store.catchUp.note == nil
    }

    private var connectedHelp: String {
        if let version = store.daemonInfo?.version { return "Mac connected · am \(version)" }
        return "Mac connected"
    }

    private var status: some View {
        VStack(spacing: 0) {
            if !ProjectPrefs.shared.spaces.isEmpty {
                SpaceSwitcher(scrolls: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
            }
            statusLine
        }
        // Its own ground, so the list ends above it instead of running under.
        .background(Palette.sidebar)
        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
    }

    private var statusLine: some View {
        HStack(spacing: 7) {
            if store.setup.note == .updating {
                Loader(size: 8)
                    .frame(width: 8, height: 8)
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 7, height: 7)
            }
            Text(text)
                .font(TextStyle.caption)
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
            Spacer()
            UsageButton()
            SettingsButton()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        // A setup that didn't work is explained in Settings, with what to
        // do; an update to match am serve is Sparkle's to show.
        .onTapGesture {
            if case .failed = store.setup.note {
                store.showSettings(.general)
            } else if store.setup.note == nil, let note = store.catchUp.note {
                store.catchUp.act(on: note)
            }
        }
        .help(help)
    }

    private var help: String {
        if case .failed(let message) = store.setup.note { return message + " Click for Settings." }
        if store.setup.note == nil, let note = store.catchUp.note {
            switch note {
            case .waiting(let version):
                return "am serve was updated to \(version). Click to update Agentman to match."
            case .restart(let version):
                return "Agentman \(version) is downloaded and installs when you quit. Click to restart into it now."
            }
        }
        return store.socketPath
    }

    private var color: Color {
        switch store.setup.note {
        case .updated: return Palette.ok
        case .failed: return Palette.error
        default: break
        }
        if store.catchUp.note != nil { return Palette.working }
        switch store.status {
        case .connected: return Palette.ok
        case .connecting: return Palette.faint
        case .unavailable: return Palette.error
        }
    }

    private var text: String {
        switch store.setup.note {
        case .updating: return "Updating am serve…"
        case .updated(let version): return version.isEmpty ? "am serve updated" : "am serve updated to \(version)"
        case .failed: return "Couldn't update am serve"
        case nil: break
        }
        switch store.catchUp.note {
        case .waiting(let version): return "Update Agentman to \(version)"
        case .restart: return "Restart to update Agentman"
        case nil: break
        }
        switch store.status {
        case .connected:
            if let version = store.daemonInfo?.version { return "Mac connected · am \(version)" }
            return "Mac connected"
        case .connecting:
            return "Connecting…"
        case .unavailable:
            // The whole story, and the way back, is in the banner over the page.
            return "Not connected"
        }
    }
}

/// Opens the usage page, beside Settings.
private struct UsageButton: View {
    @Environment(AgentsStore.self) private var store

    var body: some View {
        let open = store.selection == .usage
        Button { store.selection = .usage } label: {
            VectorIcon(glyph: .barChart, size: 16, weight: open ? .duotone : .bold)
                .foregroundStyle(open ? (Look.site ? Palette.prompt : Palette.working) : Palette.textSecondary)
                .frame(width: 26, height: 24)
                .modifier(FooterHighlight(on: open))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Usage & limits")
        .accessibilityLabel("Usage")
    }
}

/// Opens Settings, as ⌘, does, at the page it was last on.
private struct SettingsButton: View {
    @Environment(AgentsStore.self) private var store

    var body: some View {
        Button { store.showSettings() } label: {
            let open = store.selection == .settings
            VectorIcon(glyph: .settings, size: 16, weight: open ? .duotone : .bold)
                .foregroundStyle(open ? (Look.site ? Palette.prompt : Palette.working) : Palette.textSecondary)
                .frame(width: 26, height: 24)
                .modifier(FooterHighlight(on: open))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Settings (⌘,)")
        .accessibilityLabel("Settings")
    }
}

/// A footer button whose page is open: drawn as the open task is.
struct FooterHighlight: ViewModifier {
    let on: Bool

    func body(content: Content) -> some View {
        content.background { if on { SidebarHighlight(selected: true, hovering: false, radius: 7) } }
    }
}

/// "now", "4m", "3h", "2d": how long ago, in the fewest characters.
enum Relative {
    static func short(_ date: Date, now: Date = .now) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        switch seconds {
        case ..<60: return "now"
        case ..<3600: return "\(seconds / 60)m"
        case ..<86_400: return "\(seconds / 3600)h"
        default: return "\(seconds / 86_400)d"
        }
    }
}

/// A session's name, being edited where it shows: Return keeps it, Escape
/// or clicking away leaves it as it was.
private struct RenameField: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $name)
            .textFieldStyle(.plain)
            .font(Fonts.sans(13.5))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.working.opacity(0.6)))
            .focused($focused)
            .onSubmit(save)
            .onExitCommand { store.renaming = nil }
            .onChange(of: focused) { _, now in
                if !now, store.renaming == session.id { store.renaming = nil }
            }
            .onAppear {
                name = session.name
                focused = true
            }
    }

    private func save() {
        let new = name.trimmingCharacters(in: .whitespacesAndNewlines)
        store.renaming = nil
        guard new != session.name else { return }
        Task { await store.rename(session.id, to: new) }
    }
}

/// The line between two panes: drag to resize the pane it belongs to,
/// double-click for its default width. The sidebar grows as its trailing
/// edge moves right; the right panel, as its leading edge moves left.
struct PaneResizeHandle: View {
    @Binding var width: Double
    /// 1 when dragging right widens the pane, -1 when it narrows it.
    var grows: CGFloat = 1
    /// Drawn as a line; or not, where a gap or an edge already parts the
    /// panes (the sidebar beside the raised page).
    var line = true
    let clamp: (Double) -> CGFloat
    let reset: Double
    @State private var start: Double?

    var body: some View {
        Rectangle()
            .fill(line ? Palette.edge : .clear)
            .frame(width: Palette.edgeWidth)
            .frame(maxHeight: .infinity)
            .overlay {
                Color.clear
                    .frame(width: 8)
                    .contentShape(Rectangle())
                    .onHover { inside in
                        if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let from = start ?? Double(clamp(width))
                                start = from
                                width = Double(clamp(from + Double(drag.translation.width * grows)))
                            }
                            .onEnded { _ in start = nil }
                    )
                    .onTapGesture(count: 2) { width = reset }
            }
            .accessibilityHidden(true)
    }
}

/// Which folder an agent works in: the folder's own logo when the daemon
/// found one, otherwise its first two letters on the brand wash.
struct FolderMark: View {
    let session: Session
    var size: CGFloat = 16

    var body: some View {
        if let image = FolderLogos.image(cwd: session.cwd, icon: session.folderIcon) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size / 4, style: .continuous))
                .accessibilityHidden(true)
        } else {
            Text(String((Worktrees.parts(of: session.cwd)?.repo ?? (session.cwd as NSString).lastPathComponent).prefix(2)).uppercased())
                .font(Fonts.sans(8, .bold))
                .foregroundStyle(Palette.workingText)
                .frame(width: size, height: size)
                .background(Palette.workingWash, in: RoundedRectangle(cornerRadius: size / 4))
        }
    }
}

/// Folder logos, read from disk once each: the daemon names the file, and
/// it is on this Mac. A file that cannot be read is remembered as none.
@MainActor
enum FolderLogos {
    private static var loaded: [String: NSImage?] = [:]

    static func image(cwd: String, icon: String?) -> NSImage? {
        guard let icon, !icon.isEmpty, !icon.contains("..") else { return nil }
        let path = (cwd as NSString).appendingPathComponent(icon)
        if let known = loaded[path] { return known }
        let image = NSImage(contentsOfFile: path)
        loaded[path] = image
        return image
    }
}

/// No agent has run on this Mac yet: the website's terminal sticker on its
/// dots, a Rubik title, the commands set as code so they never break across
/// lines, and the site's orange button.
private struct EmptySidebar: View {
    let newAgent: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(spacing: 8) {
            StickerOnDots(name: .terminal, size: 118)
            Text("No agents yet")
                .font(Fonts.heading(17))
                .foregroundStyle(Palette.text)
            (Text("Start one here, or with ") + Text("am claude").font(Fonts.mono(11.5, .medium))
                + Text(" or ") + Text("am codex").font(Fonts.mono(11.5, .medium)) + Text(" in a terminal."))
                .font(TextStyle.caption)
                .foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 22)
            Button(action: newAgent) {
                Label("New Task", systemImage: "plus")
                    .font(Fonts.sans(12.5, .semibold))
                    .foregroundStyle(Color(light: 0x160D08, dark: 0x160D08))
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .edged(9, fill: Palette.flood.opacity(hovering ? 0.9 : 1), depth: 2)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity)
    }
}
