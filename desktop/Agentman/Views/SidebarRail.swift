import SwiftUI

/// The sidebar folded (⌃⌘S, or dragged narrow): room for the window's
/// buttons, then a column of tiles all one size: New task, Today with what
/// waits on you, search; a tile for each project with how its agents
/// stand; the space the user is in, Usage and Settings at the foot.
/// Resting the pointer on a project lists its agents beside it, drawn in
/// the window (a popover's own window took the pointer from the tile, and
/// it flickered shut and open again). A right-click on a project or on one
/// of its agents gives the sidebar's own menu for it, and names are typed
/// in the list. Dragging the rail's edge out opens the sidebar again.
struct SidebarRail: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @State private var hover = RailHover()
    /// The project about to be taken off, with paused sessions in it.
    @State private var removing: ProjectGroup?

    /// Wide enough for the window's three buttons above it.
    static let width: CGFloat = 78
    /// Every tile's side.
    static let tile: CGFloat = 40

    var body: some View {
        let sections = SidebarSections.make(store.sidebarSessions, choices: store.sidebarChoices)
        let prefs = ProjectPrefs.shared
        let _ = prefs.revision
        let groups = ProjectGroups.make(sections.pinned + sections.needsYou + sections.working + sections.active,
                                        saved: store.library?.projects ?? [], closed: store.resting.listedClosed)
            .filter { !prefs.hidden.contains($0.id) && prefs.inSpace($0.id) }
        VStack(spacing: 10) {
            // Under the window's buttons.
            Color.clear.frame(height: 30)
            RailTile(help: "New task (⌘N)") { store.newAgent(in: nil) } label: {
                VectorIcon(glyph: .plus, size: 18, weight: .bold)
                    .foregroundStyle(SidebarInk.text)
                    .frame(width: Self.tile, height: Self.tile)
                    .background(SidebarInk.fill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            RailTile(help: "Today", selected: store.selection == .manager || store.selection == nil) {
                store.selection = .manager
            } label: {
                // The app's icon has room around its square, as every Mac
                // icon does: drawn larger, its square is a tile's size.
                AgentmanBadge(size: Self.tile * 1.24)
                    .frame(width: Self.tile, height: Self.tile)
                    .overlay(alignment: .topTrailing) {
                        if waiting > 0 {
                            Text(String(waiting))
                                .font(Fonts.sans(10, .bold))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 17, minHeight: 17)
                                .background(Palette.needsYou, in: Capsule())
                                .overlay(Capsule().strokeBorder(Palette.sidebar, lineWidth: 2))
                                // Over the icon's own orange dot, which
                                // becomes the count.
                                .offset(x: 1.5, y: -1.5)
                        }
                    }
            }
            RailTile(help: "Search agents and messages (⌘K)") { store.showPalette = true } label: {
                RailSymbol(name: "magnifyingglass")
            }
            Rectangle()
                .fill(Palette.edge.opacity(Look.site ? 0.2 : 1))
                .frame(width: 28, height: 1)
            ScrollView {
                VStack(spacing: 10) {
                    ForEach(groups) { group in
                        ProjectRailTile(group: group, hover: hover) { removing = $0 }
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
            // What the sidebar's foot would tell: am serve updated, or
            // Agentman's update waiting.
            let note = FooterNote(store: store)
            if note.news {
                RailTile(help: note.help == store.socketPath ? note.text : "\(note.text). \(note.help)") { note.act() } label: {
                    RailNote(note: note)
                }
            }
            if prefs.daemonKeeps, !prefs.spaces.isEmpty {
                RailSpaces()
            }
            RailTile(help: "Usage & limits", selected: store.selection == .usage) {
                store.selection = .usage
            } label: {
                RailSymbol(name: "chart.xyaxis.line", active: store.selection == .usage)
            }
            RailTile(help: "Settings (⌘,)", selected: store.selection == .settings) { store.showSettings() } label: {
                RailSymbol(name: "gearshape", active: store.selection == .settings)
            }
            .padding(.bottom, 10)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(Palette.sidebar)
        .coordinateSpace(.named(RailHover.space))
        .overlay(alignment: .topLeading) {
            GeometryReader { rail in
                if let id = hover.shown, let group = groups.first(where: { $0.id == id }), let tile = hover.frames[id] {
                    ProjectPopover(group: group, hover: hover, remove: { removing = $0 }) { hover.close() }
                        .background {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Palette.surface)
                                .shadow(color: .black.opacity(0.14), radius: 14, y: 8)
                        }
                        .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AskInk.wellEdge) }
                        .fixedSize()
                        .background { GeometryReader { card in Color.clear
                            .onAppear { hover.cardHeight = card.size.height }
                            .onChange(of: card.size.height) { _, height in hover.cardHeight = height } } }
                        .onHover { hover.overCard($0) }
                        // Level with its tile, kept inside the window.
                        .offset(x: Self.width + 6,
                                y: max(8, min(tile.minY - 10, rail.size.height - hover.cardHeight - 8)))
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: hover.shown == nil)
        }
        .onChange(of: store.selection) { _, _ in hover.close() }
        // A rename asked for elsewhere (⌘K) is typed in the project's list,
        // as the open sidebar types it in the agent's row.
        .onChange(of: store.renaming) { _, id in
            guard let id, let group = groups.first(where: { $0.sessions.contains { $0.id == id } }) else { return }
            store.renaming = nil
            hover.rename(.agent(id), in: group.id)
        }
        .removeProjectDialog($removing, store: store)
        .onAppear {
            #if DEBUG
            if let id = Self.pictureProject {
                if let renaming = Self.pictureRenaming { hover.rename(renaming, in: id) } else { hover.show(id) }
            }
            #endif
        }
    }

    #if DEBUG
    /// For pictures: a project's agents showing beside the rail.
    nonisolated(unsafe) static var pictureProject: String?
    /// For pictures: a name being typed in that list.
    nonisolated(unsafe) static var pictureRenaming: RailHover.Renaming?
    /// For pictures: the spaces' menu open.
    nonisolated(unsafe) static var pictureSpacesMenu = false
    #endif

    /// The agents asking, as Today lists them.
    private var waiting: Int { store.today.needsYou.count }
}

/// A tile with a symbol on it, the same size and shape as the others: the
/// page's white, edged, as the site's buttons are; the Mac's grey in Classic.
private struct RailSymbol: View {
    let name: String
    var active = false

    var body: some View {
        AppIcon(symbol: name, size: 18.5, weight: active ? .duotone : .bold)
            .foregroundStyle(active ? (Look.site ? Palette.prompt : Palette.working) : Palette.text)
            .frame(width: SidebarRail.tile, height: SidebarRail.tile)
            .look {
                $0.edged(11, fill: Palette.surface)
            } classic: {
                $0.background(Palette.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Palette.line))
            }
    }
}

/// News at the foot of the rail, as the sidebar's foot says it: a loader
/// while am serve is updated, a mark in the note's colour otherwise.
private struct RailNote: View {
    let note: FooterNote

    var body: some View {
        Group {
            if note.updating {
                Loader(size: 14)
            } else {
                VectorIcon(glyph: note.glyph, size: 17, weight: .bold)
                    .foregroundStyle(note.color)
            }
        }
        .frame(width: SidebarRail.tile, height: SidebarRail.tile)
        .look {
            $0.edged(11, fill: Palette.surface)
        } classic: {
            $0.background(Palette.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Palette.line))
        }
    }
}

/// A button in the rail: its label, and the open item's card behind it.
private struct RailTile<Label: View>: View {
    let help: String
    var selected = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .padding(3)
                .background { SidebarHighlight(selected: selected, hovering: hovering, radius: 13) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Which project's agents show beside the rail. The list opens a moment
/// after the pointer rests on a tile, so passing over the rail opens
/// nothing; going down the rail with it open moves it from project to
/// project at once; it closes a moment after the pointer leaves both the
/// tiles and the list, so crossing the gap to it keeps it. A menu open
/// from it, or a name being typed in it, keeps it where it is.
@MainActor @Observable
final class RailHover {
    static let space = "rail"
    private(set) var shown: ProjectGroup.ID?
    /// Each tile's place in the rail.
    var frames: [ProjectGroup.ID: CGRect] = [:]
    var cardHeight: CGFloat = 0
    /// The name being typed in the list: the project's, or an agent's.
    private(set) var renaming: Renaming?
    @ObservationIgnored private var overTile: ProjectGroup.ID?
    @ObservationIgnored private var onCard = false
    /// The menus open, by what they are of: one opening over another is open
    /// before the first says it has closed.
    @ObservationIgnored private var menus: Set<String> = []
    @ObservationIgnored private var change: Task<Void, Never>?

    enum Renaming: Equatable {
        case project(ProjectGroup.ID)
        case agent(String)
    }

    /// Something in the list has the user's attention.
    private var held: Bool { !menus.isEmpty || renaming != nil }

    func overTile(_ id: ProjectGroup.ID, _ inside: Bool) {
        if inside {
            overTile = id
            guard !held else { return }
            change?.cancel()
            if shown != nil {
                shown = id
            } else {
                later(.milliseconds(140)) { [weak self] in if self?.overTile == id { self?.shown = id } }
            }
        } else if overTile == id {
            overTile = nil
            closeLater()
        }
    }

    func overCard(_ inside: Bool) {
        onCard = inside
        if inside { change?.cancel() } else { closeLater() }
    }

    /// At once: a click on the tile.
    func show(_ id: ProjectGroup.ID) {
        change?.cancel()
        shown = id
    }

    /// A menu from the list, or from a tile, opened or closed.
    func menu(_ of: String, open: Bool) {
        if open {
            menus.insert(of)
        } else if menus.remove(of) != nil {
            closeLater()
        }
    }

    /// A name to type in the list, with the project it is in showing.
    func rename(_ what: Renaming, in project: ProjectGroup.ID) {
        change?.cancel()
        shown = project
        renaming = what
    }

    func doneRenaming() {
        guard renaming != nil else { return }
        renaming = nil
        closeLater()
    }

    func close() {
        change?.cancel()
        shown = nil
        onCard = false
        menus = []
        renaming = nil
    }

    private func closeLater() {
        later(.milliseconds(260)) { [weak self] in
            guard let self, self.overTile == nil, !self.onCard, !self.held else { return }
            self.shown = nil
        }
    }

    private func later(_ wait: Duration, _ then: @escaping @MainActor () -> Void) {
        change?.cancel()
        change = Task { @MainActor in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            then()
        }
    }
}

/// A project in the rail: its tile, with how its agents stand in a corner
/// (the most pressing of them). Resting the pointer on it lists its agents
/// beside it.
struct ProjectRailTile: View {
    @Environment(AgentsStore.self) private var store
    let group: ProjectGroup
    let hover: RailHover
    /// Taking it off with paused sessions in it: asked first.
    let remove: (ProjectGroup) -> Void
    @State private var overTile = false

    var body: some View {
        let menu = ProjectMenu(group: group, store: store,
                               rename: { hover.rename(.project(group.id), in: group.id) },
                               confirmRemove: remove)
        Button { click() } label: {
            ProjectTile(group: group, size: SidebarRail.tile)
                .overlay(alignment: .topTrailing) { badge.offset(x: 5, y: -5) }
                .padding(3)
                .background { SidebarHighlight(selected: holdsSelection, hovering: overTile || hover.shown == group.id, radius: 13) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            overTile = inside
            hover.overTile(group.id, inside)
        }
        // Its menu at the pointer, in place of its agents' list, which it
        // would cover.
        .agentContextMenu(width: ProjectMenu.width, onOpen: {
            hover.close()
            hover.menu("tile " + group.id, open: true)
        }, onClose: { hover.menu("tile " + group.id, open: false) }) {
            menu.header
        } content: {
            menu.content
        }
        .background { GeometryReader { proxy in Color.clear
            .onAppear { hover.frames[group.id] = proxy.frame(in: .named(RailHover.space)) }
            .onChange(of: proxy.frame(in: .named(RailHover.space))) { _, frame in hover.frames[group.id] = frame } } }
        .accessibilityLabel("\(group.name), \(group.sessions.count) agents")
    }

    /// A project with one task opens it; with more, the list shows.
    private func click() {
        if let only = Self.onlyTask(group) {
            hover.close()
            store.selection = .agent(only)
        } else {
            hover.show(group.id)
        }
    }

    nonisolated static func onlyTask(_ group: ProjectGroup) -> String? {
        group.sessions.count == 1 ? group.sessions.first?.id : nil
    }

    /// The project holds the agent that is open.
    private var holdsSelection: Bool {
        guard case .agent(let id) = store.selection else { return false }
        return (group.sessions + group.closed).contains { $0.id == id }
    }

    /// The most pressing mark among its agents: one needs you, one works,
    /// one finished something you haven't seen.
    @ViewBuilder private var badge: some View {
        if group.sessions.contains(where: { AgentsStore.filterState($0) == .waitingInput }) {
            Circle().fill(Palette.needsYou)
                .frame(width: 12, height: 12)
                .overlay(Circle().strokeBorder(Palette.sidebar, lineWidth: 2.5))
        } else if group.sessions.contains(where: { $0.state == .busy }) {
            Loader(size: 9)
                .frame(width: 15, height: 15)
                .background(Palette.surface, in: Circle())
                .overlay(Circle().strokeBorder(Palette.sidebar, lineWidth: 2))
        } else if group.sessions.contains(where: { SeenAgents.shared.hasNews($0) }) {
            VectorIcon(glyph: .check, size: 9, lineWidth: 1.7)
                .foregroundStyle(Palette.ok)
                .frame(width: 15, height: 15)
                .background(Palette.surface, in: Circle())
                .overlay(Circle().strokeBorder(Palette.sidebar, lineWidth: 2))
        }
    }
}

/// A project's agents, beside its tile in the rail: each opens with a
/// click, and a new task starts there. The project's menu is on its name
/// and on the button beside it; each agent's, on its row, as in the
/// sidebar. Renamed, the name is typed where it shows.
private struct ProjectPopover: View {
    @Environment(AgentsStore.self) private var store
    let group: ProjectGroup
    let hover: RailHover
    let remove: (ProjectGroup) -> Void
    let close: () -> Void
    @State private var menuOpen = false

    var body: some View {
        let menu = ProjectMenu(group: group, store: store,
                               rename: { hover.rename(.project(group.id), in: group.id) },
                               confirmRemove: remove)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if hover.renaming == .project(group.id) {
                    // Empty gives back the folder's name.
                    RailNameField(name: group.name, font: Fonts.sans(14, .semibold)) { name in
                        ProjectPrefs.shared.rename(group.id, to: name)
                    } done: { hover.doneRenaming() }
                } else {
                    Text(group.name)
                        .font(Fonts.sans(14, .semibold))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Spacer(minLength: 12)
                    Text(ProjectMenu.tasks(group))
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.faint)
                        .fixedSize()
                }
                DropMenu(open: $menuOpen, edge: .trailing, width: ProjectMenu.width) {
                    CardMenuButton(open: menuOpen)
                } header: {
                    menu.header
                } content: {
                    menu.content
                }
                .help("\(group.name) options")
                .accessibilityLabel("\(group.name) options")
            }
            .padding(.leading, 8)
            .padding(.bottom, 6)
            .contentShape(Rectangle())
            .agentContextMenu(width: ProjectMenu.width, onOpen: { hover.menu("name", open: true) },
                              onClose: { hover.menu("name", open: false) }) {
                menu.header
            } content: {
                menu.content
            }
            ForEach(group.sessions) { session in
                row(session)
            }
            Divider().padding(.vertical, 4)
            PopoverRow { store.newAgent(in: group.folder); close() } label: {
                HStack(spacing: 9) {
                    VectorIcon(glyph: .plus, size: 12.5)
                    Text("New task in \(group.name)").font(Fonts.sans(13))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Palette.muted)
            }
        }
        .padding(10)
        .frame(width: 270)
        .onChange(of: menuOpen) { _, open in hover.menu("options", open: open) }
    }

    @ViewBuilder private func row(_ session: Session) -> some View {
        if hover.renaming == .agent(session.id) {
            HStack(spacing: 9) {
                AgentMark(kind: session.kind, size: 13)
                RailNameField(name: session.name) { name in
                    Task { await store.rename(session.id, to: name) }
                } done: { hover.doneRenaming() }
            }
            .padding(.horizontal, 8)
            .frame(height: 32)
        } else {
            let menu = AgentMenu(session: session, store: store,
                                 rename: { hover.rename(.agent(session.id), in: group.id) })
            PopoverRow { store.selection = .agent(session.id); close() } label: {
                HStack(spacing: 9) {
                    AgentMark(kind: session.kind, size: 13)
                    Text(session.name)
                        .font(Fonts.sans(13.5))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                    Spacer(minLength: 10)
                    if store.isPinned(session.id) {
                        VectorIcon(glyph: .pin, size: 11.5, weight: .duotone)
                            .foregroundStyle(Palette.gitModified)
                            .rotationEffect(.degrees(45))
                            .accessibilityLabel("Pinned")
                    }
                    TaskMark(session: session)
                }
            }
            .agentContextMenu(width: AgentMenu.width, onOpen: { hover.menu(session.id, open: true) },
                              onClose: { hover.menu(session.id, open: false) }) {
                menu.header
            } content: {
                menu.content
            }
        }
    }
}

/// The button for a project's menu, at the end of its name in the rail's
/// list.
private struct CardMenuButton: View {
    let open: Bool
    @State private var hovering = false

    var body: some View {
        VectorIcon(glyph: .moreHorizontal, size: 14, weight: .bold)
            .foregroundStyle(open || hovering ? Palette.text : Palette.muted)
            .frame(width: 26, height: 24)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(open ? 0.08 : hovering ? 0.06 : 0))
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}

/// A name typed in place in the rail's list: Return keeps it; Escape, or
/// clicking away, leaves it as it was.
private struct RailNameField: View {
    let name: String
    var font: Font = Fonts.sans(13.5)
    let save: (String) -> Void
    let done: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Name", text: $text)
            .textFieldStyle(.plain)
            .font(font)
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.working.opacity(0.6)))
            .focused($focused)
            .onSubmit {
                let new = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if new != name { save(new) }
                done()
            }
            .onExitCommand(perform: done)
            .onChange(of: focused) { _, now in if !now { done() } }
            .onAppear {
                text = name
                DispatchQueue.main.async { focused = true }
            }
    }
}

/// The space the user is in, at the foot of the rail, as the sidebar's
/// foot lists them: a click lists every space to go into (⌃0–⌃9 do the
/// same), and makes or changes one; a right-click on it changes the one
/// the user is in. With no space made yet it isn't there: the first is
/// made at the foot of the sidebar.
private struct RailSpaces: View {
    @Environment(AgentsStore.self) private var store
    @State private var open = false
    @State private var making = false
    @State private var editing = false
    @State private var removing: Space?
    @State private var hovering = false

    var body: some View {
        let prefs = ProjectPrefs.shared
        let current = prefs.spaces.first { $0.id == prefs.currentSpace }
        let index = prefs.spaces.firstIndex { $0.id == prefs.currentSpace } ?? 0
        DropMenu(open: $open, preferredVerticalEdge: .top, width: 240) {
            mark(current)
                .padding(3)
                .background { SidebarHighlight(selected: false, hovering: hovering || open, radius: 13) }
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        } header: {
            DropMenuHeader(eyebrow: "Space", title: current?.name ?? "All spaces") {
                Group {
                    if let current {
                        SpaceMark(space: current, size: 18)
                    } else {
                        VectorIcon(glyph: .layoutGrid, size: 16, weight: .bold)
                    }
                }
                .foregroundStyle(Palette.textSecondary)
                .frame(width: 22, height: 22)
            }
        } content: {
            DropMenuRow(title: "All Spaces", shortcut: "⌃0", checked: current == nil, icon: {
                VectorIcon(glyph: .layoutGrid, size: 13, weight: .bold)
            }) { prefs.enter("") }
            ForEach(Array(prefs.spaces.enumerated()), id: \.element.id) { index, space in
                DropMenuRow(title: space.name, shortcut: index < 9 ? "⌃\(index + 1)" : nil,
                            checked: prefs.currentSpace == space.id, icon: {
                    SpaceMark(space: space, size: 13)
                }) { prefs.enter(space.id) }
            }
            DropMenuDivider()
            if let current {
                DropMenuRow("Edit \(current.name)…", glyph: .annotatePen) { editing = true }
            }
            if prefs.spaces.count < 9 {
                DropMenuRow("New Space…", glyph: .plus) { making = true }
            }
        }
        .help(current.map { "Space: \($0.name). Click to switch." } ?? "All spaces. Click to switch.")
        .onAppear {
            #if DEBUG
            if SidebarRail.pictureSpacesMenu { open = true }
            #endif
        }
        .accessibilityLabel(current.map { "Space: \($0.name)" } ?? "All spaces")
        .popover(isPresented: $making, arrowEdge: .trailing) {
            SpaceEditor(title: "New Space", action: "Create", name: "", icon: "",
                        note: "Move projects into it from each project's menu. New projects go into the space you're in.") { name, icon in
                prefs.makeSpace(named: name, icon: icon, projects: SpaceSwitcher.knownProjects(store))
                making = false
            } cancel: { making = false }
        }
        .popover(isPresented: $editing, arrowEdge: .trailing) {
            if let current {
                SpaceEditor(title: "Edit Space", action: "Save", name: current.name, icon: current.icon ?? "") { name, icon in
                    prefs.editSpace(current.id, name: name, icon: icon)
                    editing = false
                } cancel: { editing = false }
            }
        }
        .agentContextMenu(width: SpaceMenu.width) {
            if let current {
                spaceMenu(current, index, prefs).header
            } else {
                DropMenuHeader(eyebrow: "Space", title: "All spaces") {
                    VectorIcon(glyph: .layoutGrid, size: 16, weight: .bold)
                        .foregroundStyle(Palette.textSecondary)
                        .frame(width: 22, height: 22)
                }
            }
        } content: {
            if let current {
                spaceMenu(current, index, prefs).content
            } else if prefs.spaces.count < 9 {
                DropMenuRow("New Space…", glyph: .plus) { making = true }
            }
        }
        .confirmationDialog(
            removing.map { "Remove the space \($0.name)?" } ?? "",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
        ) {
            Button("Remove Space", role: .destructive) {
                if let id = removing?.id { prefs.removeSpace(id) }
                removing = nil
            }
            Button("Cancel", role: .cancel) { removing = nil }
        } message: {
            Text("Its projects and agents stay. They show in All until you put them in another space.")
        }
    }

    /// The space's emoji or letter on a tile, the grid in All.
    private func mark(_ current: Space?) -> some View {
        Group {
            if let current {
                SpaceMark(space: current, size: 19)
            } else {
                VectorIcon(glyph: .layoutGrid, size: 17, weight: .bold)
            }
        }
        .foregroundStyle(Palette.text)
        .frame(width: SidebarRail.tile, height: SidebarRail.tile)
        .look {
            $0.edged(11, fill: Palette.surface)
        } classic: {
            $0.background(Palette.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).strokeBorder(Palette.line))
        }
    }

    private func spaceMenu(_ space: Space, _ index: Int, _ prefs: ProjectPrefs) -> SpaceMenu {
        SpaceMenu(space: space, index: index, count: prefs.spaces.count,
                  projects: prefs.spaceOf.values.filter { $0 == space.id }.count,
                  edit: { editing = true }, move: { prefs.moveSpace(space.id, by: $0) }, remove: { removing = space })
    }
}

/// A row in a popover, lit under the pointer.
private struct PopoverRow<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .padding(.horizontal, 8)
                .frame(height: 32)
                .background { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(hovering ? 0.06 : 0)) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// The edge between the sidebar (or the rail) and the page, to drag:
/// wider or narrower, and past the narrowest the sidebar folds into the
/// rail; dragged back out of the rail, it opens again. A double click puts
/// the sidebar back to its usual width.
struct SidebarEdge: View {
    @Binding var width: Double
    @Binding var folded: Bool
    let clamp: (Double) -> CGFloat
    @State private var start: Double?
    @State private var cursor = false

    /// Narrower than half way from the rail to the narrowest sidebar, it
    /// folds; wider, it opens.
    static var foldBelow: Double { (Double(SidebarRail.width) + Sidebar.minWidth) / 2 }

    /// Where a drag to `wanted` points leaves the sidebar: folded, or open
    /// at a width it can be.
    static func dragged(to wanted: Double, clamp: (Double) -> CGFloat) -> (folded: Bool, width: Double?) {
        wanted < foldBelow ? (true, nil) : (false, Double(clamp(wanted)))
    }

    var body: some View {
        Color.clear
            .frame(width: 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { inside in
                guard inside != cursor else { return }
                cursor = inside
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .onDisappear {
                if cursor { NSCursor.pop() }
                cursor = false
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { drag in
                        let from = start ?? (folded ? Double(SidebarRail.width) : Double(clamp(width)))
                        start = from
                        let (fold, now) = Self.dragged(to: from + Double(drag.translation.width), clamp: clamp)
                        if folded != fold { folded = fold }
                        if let now { width = now }
                    }
                    .onEnded { _ in start = nil }
            )
            .onTapGesture(count: 2) {
                folded = false
                width = Sidebar.defaultWidth
            }
            .help(folded ? "Drag to expand sidebar" : "Drag to resize or collapse sidebar")
            .accessibilityHidden(true)
    }
}
