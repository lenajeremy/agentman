import SwiftUI

/// The sidebar folded (⌃⌘S): room for the window's buttons, New task,
/// Today with what waits on you, search, then a tile for each project with
/// how its agents stand; Settings and the button that opens the sidebar
/// again at the foot. A project's tile lists its agents when clicked.
struct SidebarRail: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openSettings) private var openSettings
    @AppStorage(Sidebar.hiddenKey) private var hidden = false

    /// Wide enough for the window's three buttons above it.
    static let width: CGFloat = 78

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
                    .frame(width: 40, height: 40)
                    .background(SidebarInk.fill, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            RailTile(help: "Today: what needs you", selected: store.selection == .manager || store.selection == nil) {
                store.selection = .manager
            } label: {
                AgentmanBadge(size: 30)
                    .frame(width: 40, height: 40)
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
                                .offset(x: 6, y: -6)
                        }
                    }
            }
            RailTile(help: "Search agents and messages (⌘K)") { store.showPalette = true } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 40, height: 34)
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
            RailTile(help: "Open the sidebar (⌃⌘S)") { hidden = false } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 40, height: 30)
            }
            RailTile(help: "Settings (⌘,)") { openSettings() } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 14))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 40, height: 30)
            }
            .padding(.bottom, 10)
        }
        .frame(width: Self.width)
        .frame(maxHeight: .infinity)
        .background(Palette.sidebar)
    }

    private var waiting: Int { store.needsYou.count + store.manager.openCards.count }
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
/// (the most pressing of them), and its agents in a popover when clicked.
private struct ProjectRailTile: View {
    @Environment(AgentsStore.self) private var store
    let group: ProjectGroup
    @State private var open = false
    @State private var hovering = false

    var body: some View {
        Button { open.toggle() } label: {
            ProjectTile(group: group, size: 38)
                .overlay(alignment: .topTrailing) { badge.offset(x: 5, y: -5) }
                .padding(3)
                .background { SidebarHighlight(selected: holdsSelection, hovering: hovering || open, radius: 13) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(group.name)
        .accessibilityLabel("\(group.name), \(group.sessions.count) agents")
        .popover(isPresented: $open, arrowEdge: .trailing) {
            ProjectPopover(group: group) { open = false }
                .environment(store)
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

/// A project's agents, from its tile in the rail: each opens with a click,
/// and a new task starts there.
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
                .background(Color.primary.opacity(hovering ? 0.06 : 0), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
