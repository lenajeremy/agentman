import SwiftUI

/// The sidebar: New task and Today on top, then each project with the agents
/// working in it, one mark beside each for how it stands: an orange dot when
/// it needs you, the loader while it works, a tick when it finished
/// something you haven't looked at yet. Pinned agents come first in their
/// project, and the archived fold away at the foot under Earlier. Folded
/// (⌃⌘S), the sidebar is the rail (SidebarRail): the same things as tiles.
struct Sidebar: View {
    @Environment(\.windowHeaderLeading) private var headerLeading
    @Environment(AgentsStore.self) private var store
    @AppStorage(Sidebar.hiddenKey) private var hidden = false
    @AppStorage("sidebarArchivedOpen") private var earlierOpen = false
    /// The project whose name is being edited in place.
    @State private var renamingProject: String?
    /// Projects whose earlier sessions are shown.
    @State private var openEarlier: Set<String> = Sidebar.pictureEarlier

    /// For pictures: projects shown with their earlier sessions open.
    nonisolated(unsafe) static var pictureEarlier: Set<String> = []
    @AppStorage(Sidebar.closedKey) private var closedProjects = ""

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
        let sections = SidebarSections.make(store.sessions, choices: store.sidebarChoices)
        // Pinned agents first in their project; the hidden left out (under
        // Earlier). Names and pictures the user set show at once.
        let prefs = ProjectPrefs.shared
        let _ = prefs.revision
        let groups = ProjectGroups.make(sections.pinned + sections.needsYou + sections.working + sections.active)
            .filter { !prefs.hidden.contains($0.id) }
        let closed = closed
        List {
            if !groups.isEmpty {
                ProjectsHeading { startInAnotherProject() }
            }
            ForEach(groups) { group in
                ProjectHeader(group: group, open: !closed.contains(group.id), renaming: $renamingProject) { toggle(group.id) }
                    .contextMenu {
                        Button("New Task in \(group.name)") { store.newAgent(in: group.folder) }
                        Divider()
                        Button("Rename…") { renamingProject = group.id }
                        Button("Choose Picture…") { prefs.choosePicture(for: group.id) }
                        if prefs.icons[group.id] != nil {
                            Button("Remove Picture") { prefs.removePicture(of: group.id) }
                        }
                        Divider()
                        FolderMuteButton(folder: group.folder)
                        Button("Hide Project") { withAnimation(.easeOut(duration: 0.15)) { prefs.setHidden(group.id, true) } }
                    }
                if !closed.contains(group.id) {
                    ForEach(group.sessions) { row($0) }
                    // What ran here before: to read again, or resume.
                    let earlier = store.earlierByProject[group.id] ?? []
                    if !earlier.isEmpty {
                        EarlierToggle(count: earlier.count, open: openEarlier.contains(group.id)) { toggleEarlier(group.id) }
                        if openEarlier.contains(group.id) {
                            ForEach(earlier.prefix(40)) { row($0) }
                        }
                    }
                }
            }
            let past = store.pastProjects(besides: Set(groups.map(\.id)))
            if !sections.archived.isEmpty || !past.isEmpty {
                SectionHeading(title: "Earlier", count: sections.archived.count + past.count, open: $earlierOpen)
                if earlierOpen {
                    ForEach(sections.archived.filter { !prefs.hidden.contains(ProjectGroups.project(of: $0.cwd).id) }) { row($0, showProject: true) }
                    // Projects with no agent now, and the hidden, each with
                    // what ran there.
                    ForEach(past, id: \.id) { project in
                        PastProjectRow(id: project.id, name: project.name, agents: project.agents,
                                       open: openEarlier.contains(project.id), hidden: prefs.hidden.contains(project.id)) {
                            toggleEarlier(project.id)
                            if openEarlier.contains(project.id) {
                                Task { await store.loadEarlier(project: project.id, folders: project.folders) }
                            }
                        }
                        if openEarlier.contains(project.id) {
                            let earlier = store.earlierByProject[project.id] ?? []
                            ForEach(earlier.prefix(40)) { row($0) }
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 18)
        // Each project's earlier sessions, read again as its agents change;
        // and the folders agents have worked in, for the projects past.
        .task(id: groups.map { "\($0.id):\($0.sessions.count)" }.joined(separator: ",")) {
            await store.loadFolders()
            for group in groups {
                // Every folder it has worked in: its copies from before too.
                let known = store.folders.map(\.path).filter { ProjectGroups.project(of: $0).id == group.id }
                await store.loadEarlier(project: group.id, folders: [group.folder] + group.sessions.map(\.cwd) + known)
            }
        }
        .onMoveCommand { move($0, sections: sections, groups: groups, closed: closed) }
        .scrollContentBackground(.hidden)
        .background(Palette.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 8) {
                HStack(spacing: 2) {
                    Spacer(minLength: 0)
                    ChromeButton(symbol: "magnifyingglass", help: "Search agents and messages (⌘K)") { store.showPalette = true }
                    ChromeButton(symbol: "sidebar.left", help: "Fold the sidebar (⌃⌘S)") { hidden = true }
                }
                .padding(.leading, headerLeading)
                .padding(.trailing, 10)
                .frame(height: 32)
                NewTaskButton()
                    .padding(.horizontal, SidebarMetrics.margin)
                TodayRow()
                    .padding(.horizontal, SidebarMetrics.margin)
            }
            .padding(.bottom, 6)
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
            if store.sessions.isEmpty, store.status == .connected {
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

    private func toggleEarlier(_ project: String) {
        withAnimation(.easeOut(duration: 0.15)) {
            if openEarlier.contains(project) { openEarlier.remove(project) } else { openEarlier.insert(project) }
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
            .contextMenu {
                Button("Rename…") { store.renaming = session.id }
                if let own = session.originalName {
                    Button("Use the agent's own name, “\(own)”") {
                        Task { await store.rename(session.id, to: "") }
                    }
                }
                Divider()
                if store.isPinned(session.id) {
                    Button("Unpin") { store.unpin(session.id) }
                } else {
                    Button("Pin") { store.pin(session.id) }
                }
                if store.isArchived(session) {
                    Button("Unarchive") { store.unarchive(session.id) }
                } else {
                    Button("Archive") { store.archive(session.id) }
                }
                if AgentThreadView.endable(session) {
                    Button("End Session…") { store.confirmEnd = session.id }
                }
                Divider()
                // Agentman speaks for the agents while it is on;
                // this one can speak for itself as well.
                if store.manager.on {
                    Toggle("Notify Me About This Agent", isOn: Binding(
                        get: { session.alerts == true },
                        set: { on in Task { await store.setAlerts(session.id, on) } }
                    ))
                }
                FolderMuteButton(folder: session.cwd)
            }
    }

    /// Up and down step through the agents as listed; up from the first
    /// opens Today.
    private func move(_ direction: MoveCommandDirection, sections: SidebarSections, groups: [ProjectGroup], closed: Set<String>) {
        let ids = ProjectGroups.shown(groups: groups, closed: closed, earlier: earlierOpen ? sections.archived : nil).map(\.id)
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
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .semibold))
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
        .help("Today: what needs you (⌥⌘0)")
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

/// "Projects", and the + that starts a task in a folder not listed yet.
private struct ProjectsHeading: View {
    let add: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Text("Projects")
                .font(Fonts.sans(12.5, .medium))
                .foregroundStyle(Palette.muted)
            Spacer(minLength: 4)
            Button(action: add) {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Start a task in another project")
            .accessibilityLabel("Start a task in another project")
        }
        .padding(.horizontal, SidebarMetrics.inset)
        .padding(.top, 10)
        .padding(.bottom, 2)
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
    }
}

/// A project's name over its agents, with its tile. Clicking folds it; shut,
/// it says how many agents it holds and whether one needs you.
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
                Text(String(group.sessions.count))
                    .font(TextStyle.caption)
                    .monospacedDigit()
                    .foregroundStyle(Palette.faint)
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Palette.faint)
                .rotationEffect(.degrees(open ? 90 : 0))
                .opacity(hovering || !open ? 1 : 0)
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
        for session in group.sessions {
            if let image = FolderLogos.image(cwd: session.cwd, icon: session.folderIcon) { return image }
        }
        return nil
    }

}

/// Under a project's agents: its sessions from before, folded.
private struct EarlierToggle: View {
    let count: Int
    let open: Bool
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Text("Earlier").font(Fonts.sans(12.5))
                Text(String(count)).font(Fonts.sans(11.5)).foregroundStyle(Palette.faint)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(open ? 0 : -90))
                    .foregroundStyle(Palette.faint)
                Spacer(minLength: 0)
            }
            .foregroundStyle(hovering ? Palette.textSecondary : Palette.muted)
            .padding(.leading, TaskRow.indent + 18)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(open ? "Hide the sessions from before" : "Sessions from before, to read again or resume")
        .listRowInsets(EdgeInsets())
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

/// A project with no agent now, under Earlier: its tile, its name, how many
/// agents ran there; opened, what they did.
private struct PastProjectRow: View {
    let id: String
    let name: String
    let agents: Int
    let open: Bool
    var hidden = false
    let toggle: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 9) {
                ProjectTile(group: ProjectGroup(id: id, name: name, folder: "", sessions: [], colour: ProjectGroups.colourIndex(for: id)), size: 18)
                    .opacity(0.7)
                Text(name)
                    .font(Fonts.sans(13.5, .semibold))
                    .foregroundStyle(Palette.muted)
                    .lineLimit(1)
                if hidden {
                    Text("hidden").font(Fonts.sans(11)).foregroundStyle(Palette.faint)
                }
                Spacer(minLength: 4)
                Text(String(agents)).font(Fonts.sans(11.5)).foregroundStyle(Palette.faint)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(open ? 0 : -90))
                    .foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, SidebarMetrics.inset)
            .frame(height: 30)
            .background { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? Palette.text.opacity(0.04) : .clear) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            if hidden {
                Button("Show Project") { withAnimation(.easeOut(duration: 0.15)) { ProjectPrefs.shared.setHidden(id, false) } }
            }
            Button("Choose Picture…") { ProjectPrefs.shared.choosePicture(for: id) }
        }
        .listRowInsets(EdgeInsets(top: 0, leading: SidebarMetrics.margin, bottom: 0, trailing: SidebarMetrics.margin))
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
        let archived = store.isArchived(session)
        let tint = AgentColors.color(for: session, by: colorBy).map { archived ? Palette.faint : $0 }
        HStack(spacing: 8) {
            AgentMark(kind: session.kind, size: 13, muted: archived)
            if store.renaming == session.id {
                RenameField(session: session)
            } else {
                Text(session.name)
                    .font(Fonts.sans(13.5, selected ? .medium : .regular))
                    .foregroundStyle(session.state == .ended || archived ? Palette.muted : Palette.text)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if store.isPinned(session.id) {
                Image(systemName: "pin.fill")
                    .font(.system(size: 8.5))
                    .foregroundStyle(Palette.faint)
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
            } else if session.state == .busy {
                Loader(size: 10)
                    .accessibilityLabel("Working")
            } else if session.limit != nil {
                StateDot(state: .outOfUsage)
            } else if SeenAgents.shared.hasNews(session) {
                Image(systemName: "checkmark")
                    .font(.system(size: 9.5, weight: .bold))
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
            HStack(spacing: 6) {
                SettingsButton()
                UsageButton()
                Spacer()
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
        // Its own ground, so the list ends above it instead of running under.
        .background(Palette.sidebar)
        .overlay(alignment: .top) { Rectangle().fill(Palette.line).frame(height: 1) }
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
            Image(systemName: "chart.xyaxis.line")
                .font(.system(size: 13))
                .foregroundStyle(open ? Palette.text : Palette.muted)
                .frame(width: 26, height: 24)
                .modifier(FooterHighlight(on: open))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Usage: what the agents spent")
        .accessibilityLabel("Usage")
    }
}

/// Opens Settings, as ⌘, does, at the page it was last on.
private struct SettingsButton: View {
    @Environment(AgentsStore.self) private var store

    var body: some View {
        Button { store.showSettings() } label: {
            Image(systemName: "gearshape")
                .font(.system(size: 13))
                .foregroundStyle(store.selection == .settings ? Palette.text : Palette.muted)
                .frame(width: 26, height: 24)
                .modifier(FooterHighlight(on: store.selection == .settings))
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

/// A folder's name over its agents; its menu mutes the folder's
/// notifications.
/// Mutes or unmutes the notifications from an agent's folder, as read
/// when the menu opens.
private struct FolderMuteButton: View {
    let folder: String

    var body: some View {
        let muted = NotificationPolicy.isMuted(folder)
        Button(muted ? "Unmute Notifications From This Folder" : "Mute Notifications From This Folder") {
            NotificationPolicy.setMuted(folder, !muted)
        }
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

/// A heading in the list of agents: a section's name, and for one that
/// folds, how many are in it and a chevron that opens and closes it.
private struct SectionHeading: View {
    let title: String
    var count: Int? = nil
    var open: Binding<Bool>? = nil
    /// The title's colour, where the section calls for attention.
    var tint: Color? = nil
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(Look.site ? Fonts.eyebrow : Fonts.sans(12, .medium))
                .tracking(Look.site ? 1.2 : 0)
                .textCase(Look.site ? .uppercase : nil)
                .foregroundStyle(tint ?? (hovering && open != nil ? Palette.text : Palette.muted))
            Spacer(minLength: 4)
            if let count {
                Text(String(count))
                    .font(Look.site ? Fonts.mono(10, .medium) : TextStyle.label)
                    .monospacedDigit()
                    .foregroundStyle(Look.site ? (tint ?? Palette.edge) : Palette.faint)
                    .look {
                        $0.padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .overlay(Capsule().strokeBorder(tint ?? Palette.edge, lineWidth: 1.5))
                    } classic: { $0 }
            }
            if let open {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Palette.faint)
                    .rotationEffect(.degrees(open.wrappedValue ? 90 : 0))
            }
        }
        .padding(.horizontal, SidebarMetrics.inset)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .onTapGesture {
            guard let open else { return }
            withAnimation(.easeOut(duration: 0.15)) { open.wrappedValue.toggle() }
        }
        .onHover { hovering = $0 }
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(open == nil ? .isHeader : [.isHeader, .isButton])
        .accessibilityValue(open.map { $0.wrappedValue ? "Open" : "Closed" } ?? "")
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
