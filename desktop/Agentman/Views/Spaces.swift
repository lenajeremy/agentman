import SwiftUI

/// The spaces along the foot of the sidebar, as a browser's: every space,
/// each of the user's, and a new one. A click goes into one, as ⌃0 and
/// ⌃1–⌃9 do. The space the user is in is the same on their phones.
struct SpaceSwitcher: View {
    /// On a line of its own, too narrow for every space: it scrolls, kept on
    /// the one the user is in.
    var scrolls = false
    @Environment(AgentsStore.self) private var store
    @State private var making = false
    @State private var editing: Space?
    @State private var removing: Space?

    var body: some View {
        let prefs = ProjectPrefs.shared
        if prefs.daemonKeeps {
            Group {
                if scrolls {
                    ScrollViewReader { proxy in
                        ScrollView(.horizontal, showsIndicators: false) { row(prefs) }
                            .fixedSize(horizontal: false, vertical: true)
                            .onAppear { proxy.scrollTo(prefs.currentSpace, anchor: .center) }
                            .onChange(of: prefs.currentSpace) { _, now in
                                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(now, anchor: .center) }
                            }
                    }
                } else {
                    row(prefs)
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
    }

    private func row(_ prefs: ProjectPrefs) -> some View {
        HStack(spacing: 2) {
            if !prefs.spaces.isEmpty {
                SpaceButton(help: "All spaces (⌃0)", selected: prefs.currentSpace.isEmpty) {
                    prefs.enter("")
                } label: { selected in
                    VectorIcon(glyph: .layoutGrid, size: 14, weight: selected ? .duotone : .bold)
                }
                .id("")
                ForEach(Array(prefs.spaces.enumerated()), id: \.element.id) { index, space in
                    SpaceButton(help: index < 9 ? "\(space.name) (⌃\(index + 1))" : space.name,
                                selected: prefs.currentSpace == space.id) {
                        prefs.enter(space.id)
                    } label: { selected in
                        SpaceMark(space: space, selected: selected, size: 14)
                    }
                    .popover(isPresented: Binding(get: { editing?.id == space.id }, set: { if !$0 { editing = nil } }),
                             arrowEdge: .top) {
                        SpaceEditor(title: "Edit Space", action: "Save", name: space.name, icon: space.icon ?? "") { name, icon in
                            prefs.editSpace(space.id, name: name, icon: icon)
                            editing = nil
                        } cancel: { editing = nil }
                    }
                    .agentContextMenu(width: SpaceMenu.width) {
                        menu(space, index, prefs).header
                    } content: {
                        menu(space, index, prefs).content
                    }
                    .id(space.id)
                }
            }
            if prefs.spaces.count < 9 {
                Group {
                    if prefs.spaces.isEmpty {
                        // None yet: said in words, so it isn't taken for a
                        // new task.
                        NewSpaceButton { making = true }
                    } else {
                        SpaceButton(help: "New space", selected: false) {
                            making = true
                        } label: { _ in
                            VectorIcon(glyph: .plus, size: 13, weight: .bold)
                        }
                    }
                }
                .popover(isPresented: $making, arrowEdge: .top) {
                    SpaceEditor(
                        title: "New Space", action: "Create", name: "", icon: "",
                        note: prefs.spaces.isEmpty
                            ? "All your projects go into it to start with. Make a second space, then move projects into it from each project's menu."
                            : "Move projects into it from each project's menu. New projects go into the space you're in."
                    ) { name, icon in
                        prefs.makeSpace(named: name, icon: icon, projects: Self.knownProjects(store))
                        making = false
                    } cancel: { making = false }
                }
            }
        }
    }

    private func menu(_ space: Space, _ index: Int, _ prefs: ProjectPrefs) -> SpaceMenu {
        SpaceMenu(space: space, index: index, count: prefs.spaces.count,
                  projects: prefs.spaceOf.values.filter { $0 == space.id }.count,
                  edit: { editing = space }, move: { prefs.moveSpace(space.id, by: $0) }, remove: { removing = space })
    }

    /// Every project the sidebar knows: those agents are in, and those kept.
    static func knownProjects(_ store: AgentsStore) -> [String] {
        var seen = Set<String>()
        let ids = store.sessions.map { ProjectGroups.project(of: $0.cwd).id } + (store.library?.projects.map(\.id) ?? [])
        return ids.filter { seen.insert($0).inserted }
    }
}

/// A space's right-click menu: change it, move it along, or remove it.
@MainActor
struct SpaceMenu {
    static let width: CGFloat = 248
    let space: Space
    let index: Int
    let count: Int
    let projects: Int
    let edit: () -> Void
    let move: (Int) -> Void
    let remove: () -> Void

    var header: some View {
        DropMenuHeader(eyebrow: "Space", title: space.name) {
            SpaceMark(space: space, size: 18)
                .foregroundStyle(Palette.textSecondary)
                .frame(width: 22, height: 22)
        } trailing: {
            MenuHeaderPill(text: projects == 1 ? "1 project" : "\(projects) projects")
        }
    }

    @ViewBuilder var content: some View {
        DropMenuRow("Rename or Change Icon…", glyph: .annotatePen) { edit() }
        if index > 0 {
            DropMenuRow("Move Left", symbol: "arrow.left") { move(-1) }
        }
        if index < count - 1 {
            DropMenuRow("Move Right", symbol: "arrow.right") { move(1) }
        }
        DropMenuDivider()
        DropMenuRow("Remove Space…", glyph: .trash, role: .destructive) { remove() }
    }
}

/// One button along the foot of the sidebar, drawn as the footer's others.
private struct SpaceButton<Label: View>: View {
    let help: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let label: (Bool) -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label(selected)
                .foregroundStyle(selected ? (Look.site ? Palette.prompt : Palette.working) : (hovering ? Palette.text : Palette.textSecondary))
                .frame(width: 28, height: 26)
                .modifier(FooterHighlight(on: selected))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering = $0 }
    }
}

/// A space's emoji, or its name's first letter in a small square.
struct SpaceMark: View {
    let space: Space
    var selected = false
    var size: CGFloat = 15

    var body: some View {
        if let icon = space.icon, !icon.isEmpty {
            Text(icon)
                .font(.system(size: size - 1))
                .opacity(selected ? 1 : 0.85)
        } else {
            Text(String(space.name.prefix(1)).uppercased())
                .font(Fonts.sans(size * 0.66, .semibold))
                .frame(width: size, height: size)
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(lineWidth: 1.3))
        }
    }
}

/// A space's name and emoji, being made or changed: the emoji picked from
/// a few, or the name's first letter.
struct SpaceEditor: View {
    let title: String
    let action: String
    @State var name: String
    @State var icon: String
    var note: String? = nil
    let done: (String, String) -> Void
    let cancel: () -> Void

    static let choices = ["💼", "🏠", "🎨", "📚", "🧪", "🚀", "🎮", "💰", "🏢",
                          "🎓", "❤️", "🌱", "✈️", "🎵", "🛠️", "🔒", "⭐️"]

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The choices, with the space's own emoji first when it is another
    /// (given on a phone, or from before).
    private var shown: [String] {
        icon.isEmpty || Self.choices.contains(icon) ? Self.choices : [icon] + Self.choices.dropLast()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(Fonts.sans(14, .semibold))
                .foregroundStyle(Palette.text)
            TextField("Name, such as Work", text: $name)
                .textFieldStyle(.roundedBorder)
                .font(Fonts.sans(13))
                .onSubmit { if !trimmed.isEmpty { done(trimmed, icon) } }
            VStack(alignment: .leading, spacing: 6) {
                Text("Icon")
                    .font(Fonts.sans(11.5, .medium))
                    .foregroundStyle(Palette.muted)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(28), spacing: 2), count: 9), alignment: .leading, spacing: 2) {
                    IconChoice(selected: icon.isEmpty, help: "The name's first letter") { icon = "" } label: {
                        SpaceMark(space: Space(id: "", name: trimmed.isEmpty ? "A" : trimmed), size: 15)
                            .foregroundStyle(Palette.textSecondary)
                    }
                    ForEach(shown, id: \.self) { choice in
                        IconChoice(selected: icon == choice, help: choice) { icon = choice } label: {
                            Text(choice).font(.system(size: 15))
                        }
                    }
                }
            }
            if let note {
                Text(note)
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: cancel)
                    .buttonStyle(.brandSecondary)
                    .keyboardShortcut(.cancelAction)
                Button(action) { done(trimmed, icon) }
                    .buttonStyle(.brand)
                    .keyboardShortcut(.defaultAction)
                    .disabled(trimmed.isEmpty)
            }
        }
        .padding(16)
        .frame(width: 300)
    }
}

/// One of the emoji a space can have, picked with a click.
private struct IconChoice<Label: View>: View {
    let selected: Bool
    let help: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .frame(width: 28, height: 28)
                .background {
                    if selected {
                        SidebarHighlight(selected: true, hovering: false, radius: 7)
                    } else if hovering {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.fill)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovering = $0 }
    }
}

/// The footer's way to make a first space, in words.
private struct NewSpaceButton: View {
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                VectorIcon(glyph: .plus, size: 11, weight: .bold)
                Text("New space")
                    .font(Fonts.sans(12, .medium))
            }
            .foregroundStyle(hovering ? Palette.text : Palette.muted)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background {
                if hovering { RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Palette.fill.opacity(0.7)) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Group projects into spaces, such as Work and Personal")
        .onHover { hovering = $0 }
    }
}

/// A space with no project in it yet: what puts one there.
struct EmptySpace: View {
    let space: Space

    var body: some View {
        VStack(spacing: 10) {
            SpaceMark(space: space, size: 26)
                .foregroundStyle(Palette.muted)
                .padding(.bottom, 2)
            VStack(spacing: 4) {
                Text("Nothing in \(space.name) yet")
                    .font(Fonts.sans(13.5, .semibold))
                    .foregroundStyle(Palette.text)
                Text("Start a task here, or move a project in from its menu in All.")
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.muted)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Show All") { ProjectPrefs.shared.enter("") }
                .buttonStyle(.brandSecondary)
                .padding(.top, 4)
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The Go menu's spaces: every space with ⌃0, each of the user's with
/// ⌃1–⌃9.
struct SpaceCommands: View {
    var body: some View {
        let prefs = ProjectPrefs.shared
        if !prefs.spaces.isEmpty {
            Divider()
            Button("All Spaces") { prefs.enter("") }
                .keyboardShortcut("0", modifiers: .control)
            ForEach(Array(prefs.spaces.prefix(9).enumerated()), id: \.element.id) { index, space in
                Button(space.name) { prefs.enter(space.id) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: .control)
            }
        }
    }
}

