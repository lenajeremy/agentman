import SwiftUI

/// The sidebar folded (⌃⌘S, or dragged narrow): room for the window's
/// buttons, then a column of tiles all one size: New task, Today with what
/// waits on you, search; a tile for each project with how its agents
/// stand; Settings at the foot. Resting the pointer on a project lists its
/// agents. Dragging the rail's edge out opens the sidebar again.
struct SidebarRail: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openSettings) private var openSettings

    /// Wide enough for the window's three buttons above it.
    static let width: CGFloat = 78
    /// Every tile's side.
    static let tile: CGFloat = 40

    var body: some View {
        let sections = SidebarSections.make(store.sessions, choices: store.sidebarChoices)
        let groups = ProjectGroups.make(sections.pinned + sections.needsYou + sections.working + sections.active)
        VStack(spacing: 10) {
            // Under the window's buttons.
            Color.clear.frame(height: 30)
            RailTile(help: "New task (⌘N)") { store.newAgent(in: nil) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(SidebarInk.text)
                    .frame(width: Self.tile, height: Self.tile)
                    .background(SidebarInk.fill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            RailTile(help: "Today: what needs you", selected: store.selection == .manager || store.selection == nil) {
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
                        ProjectRailTile(group: group)
                    }
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.never)
            RailTile(help: "Settings (⌘,)") { openSettings() } label: {
                RailSymbol(name: "gearshape")
            }
            .padding(.bottom, 10)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(Palette.sidebar)
    }

    /// The agents asking, as Today lists them.
    private var waiting: Int { store.today.needsYou.count }
}

/// A tile with a symbol on it, the same size and shape as the others: the
/// page's white, edged, as the site's buttons are; the Mac's grey in Classic.
private struct RailSymbol: View {
    let name: String

    var body: some View {
        Image(systemName: name)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Palette.text)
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

/// A project in the rail: its tile, with how its agents stand in a corner
/// (the most pressing of them). Resting the pointer on it lists its agents
/// beside it, and the list stays while the pointer goes across to it.
private struct ProjectRailTile: View {
    @Environment(AgentsStore.self) private var store
    let group: ProjectGroup
    @State private var open = false
    @State private var overTile = false
    @State private var overList = false
    @State private var change: Task<Void, Never>?

    var body: some View {
        Button { open = true } label: {
            ProjectTile(group: group, size: SidebarRail.tile)
                .overlay(alignment: .topTrailing) { badge.offset(x: 5, y: -5) }
                .padding(3)
                .background { SidebarHighlight(selected: holdsSelection, hovering: overTile || open, radius: 13) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { overTile = $0; hoverChanged() }
        .accessibilityLabel("\(group.name), \(group.sessions.count) agents")
        .popover(isPresented: $open, arrowEdge: .trailing) {
            ProjectPopover(group: group) { open = false }
                .environment(store)
                .onHover { overList = $0; hoverChanged() }
        }
        .onDisappear { change?.cancel() }
    }

    /// Opens a moment after the pointer arrives, so passing over the rail
    /// opens nothing; closes a moment after it leaves both the tile and the
    /// list, so crossing the gap between them keeps it.
    private func hoverChanged() {
        change?.cancel()
        let wanted = overTile || overList
        guard wanted != open else { return }
        change = Task {
            try? await Task.sleep(for: .milliseconds(wanted ? 140 : 260))
            guard !Task.isCancelled, (overTile || overList) == wanted else { return }
            open = wanted
        }
    }

    /// The project holds the agent that is open.
    private var holdsSelection: Bool {
        guard case .agent(let id) = store.selection else { return false }
        return group.sessions.contains { $0.id == id }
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
            Image(systemName: "checkmark")
                .font(.system(size: 7.5, weight: .heavy))
                .foregroundStyle(Palette.ok)
                .frame(width: 15, height: 15)
                .background(Palette.surface, in: Circle())
                .overlay(Circle().strokeBorder(Palette.sidebar, lineWidth: 2))
        }
    }
}

/// A project's agents, beside its tile in the rail: each opens with a
/// click, and a new task starts there.
private struct ProjectPopover: View {
    @Environment(AgentsStore.self) private var store
    let group: ProjectGroup
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(group.name)
                    .font(Fonts.sans(14, .semibold))
                    .foregroundStyle(Palette.text)
                Spacer(minLength: 12)
                Text(group.sessions.count == 1 ? "1 task" : "\(group.sessions.count) tasks")
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.faint)
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 6)
            ForEach(group.sessions) { session in
                PopoverRow { store.selection = .agent(session.id); close() } label: {
                    HStack(spacing: 9) {
                        AgentMark(kind: session.kind, size: 13)
                        Text(session.name)
                            .font(Fonts.sans(13.5))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Spacer(minLength: 10)
                        TaskMark(session: session)
                    }
                }
            }
            Divider().padding(.vertical, 4)
            PopoverRow { store.newAgent(in: group.folder); close() } label: {
                HStack(spacing: 9) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                    Text("New task in \(group.name)").font(Fonts.sans(13))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Palette.muted)
            }
        }
        .padding(10)
        .frame(width: 270)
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
            .help(folded ? "Drag to open the sidebar" : "Drag to resize; narrower folds it")
            .accessibilityHidden(true)
    }
}
