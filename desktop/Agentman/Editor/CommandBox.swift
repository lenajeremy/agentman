import AppKit
import SwiftUI

/// The colours of the box around the commands, a step off the title bar.
private enum CommandInk {
    static var box: Color { Look.site ? EditorInk.code : Color(light: 0xFFFFFF, dark: 0x181818) }
    static var edge: Color { Look.site ? EditorInk.edge : Color(light: 0xE0E0E0, dark: 0x282828) }
    static var hover: Color { Look.site ? EditorInk.row.opacity(0.7) : Color(light: 0xF1F1F1, dark: 0x232323) }
    static var open: Color { Look.site ? EditorInk.row : Color(light: 0xEBEBEB, dark: 0x2A2A2A) }
    /// Under a command that is running, which its button now stops.
    static let stop = Palette.error.opacity(0.13)
    static let stopHover = Palette.error.opacity(0.22)
    static var line: Color { Look.site ? EditorInk.edge : Color(light: 0xDDDDDD, dark: 0x303030) }
    static let icon = Color(light: 0x737373, dark: 0x8E8E8E)
    static let label = Color(light: 0x3C3C3C, dark: 0xCFCFCF)
}

/// How a command is doing, in the place of its icon: while it runs, a red
/// square on what stops it and a green dot elsewhere; a tick or a cross after.
struct CommandMark: View {
    let icon: CommandIcon?
    let run: CommandRun?
    var startingAgain = false
    /// On the button that stops it.
    var stops = false
    var size: CGFloat = 13

    var body: some View {
        // Its room is kept with nothing to show in it.
        ZStack {
            if run?.isRunning == true || startingAgain {
                if stops {
                    StopSquare(size: size - 4).opacity(leaving ? 0.45 : 1)
                } else {
                    Circle().fill(Palette.ok).frame(width: 7, height: 7).opacity(leaving ? 0.4 : 1)
                }
            } else if run?.result == .passed {
                VectorIcon(glyph: .check, size: size).foregroundStyle(Palette.ok)
            } else if run?.result != nil {
                VectorIcon(glyph: .close, size: size - 1).foregroundStyle(Palette.errorText)
            } else if let icon {
                VectorIcon(glyph: icon.glyph, size: size).foregroundStyle(CommandInk.icon)
            }
        }
        .frame(width: size, height: size)
    }

    private var leaving: Bool { run?.stopping == true || startingAgain }

    /// The same in words.
    static func words(_ run: CommandRun?) -> String? {
        guard let run else { return nil }
        if run.isRunning { return run.stopping ? "stopping" : "running" }
        switch run.result {
        case .passed: return "passed"
        case .failed(let code): return code < 0 ? "couldn't start" : "failed with code \(code)"
        default: return nil
        }
    }
}

/// Stop, as a player has it: a filled square, red.
struct StopSquare: View {
    var size: CGFloat = 9

    var body: some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Palette.error).frame(width: size, height: size)
    }
}

/// The project's commands in the editor's title bar: its buttons in one box,
/// and at its end the rest.
struct CommandBox: View {
    let store: EditorStore
    @State private var menu = false
    @State private var form: ProjectCommands.Draft?

    var body: some View {
        let commands = store.commands
        HStack(spacing: 0) {
            if commands.loaded {
                let buttons = commands.buttons
                HStack(spacing: 0) {
                    if !buttons.isEmpty {
                        // With little room the icons do without their names.
                        ViewThatFits(in: .horizontal) {
                            row(buttons, names: true)
                            row(buttons, names: false)
                            row(Array(buttons.prefix(2)), names: false)
                        }
                        Rectangle().fill(CommandInk.line).frame(width: 1, height: 12).padding(.horizontal, 2)
                    }
                    DropMenu(open: $menu, edge: .trailing, width: CommandList.width, shift: 3) {
                        MenuArrow(title: buttons.isEmpty ? "Commands" : nil, open: menu)
                    } content: {
                        CommandList(store: store, add: { form = $0 }, edit: { form = commands.draft(of: $0) })
                    }
                    .help("All commands")
                    .accessibilityLabel("All commands")
                }
                .padding(.horizontal, 2)
                .frame(height: 26)
                .background(CommandInk.box, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(CommandInk.edge) }
                .popover(isPresented: Binding(get: { form != nil }, set: { if !$0 { form = nil } }), arrowEdge: .bottom) {
                    if let form { CommandForm(commands: commands, draft: form) { self.form = nil } }
                }
            }
        }
        .task { await commands.refresh() }
        .onChange(of: menu) { _, open in if open { Task { await commands.refresh() } } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            guard let window = note.object as? NSWindow, window === store.window else { return }
            Task { await commands.refresh() }
        }
        #if DEBUG
        .onAppear {
            // For pictures: the form as it opens.
            if let picture = Self.pictureForm { form = picture }
        }
        #endif
    }

    #if DEBUG
    nonisolated(unsafe) static var pictureForm: ProjectCommands.Draft?
    #endif

    private func row(_ buttons: [ProjectCommand], names: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(buttons) { command in
                CommandButton(store: store, command: command, named: names) { form = store.commands.draft(of: command) }
            }
        }
        .fixedSize()
    }

    /// Opens the rest: the arrow at the box's end, or all there is of the box
    /// while no command is a button.
    private struct MenuArrow: View {
        let title: String?
        let open: Bool
        @State private var hovering = false

        var body: some View {
            HStack(spacing: 5) {
                if let title {
                    Text(title).font(Fonts.sans(12, .medium)).foregroundStyle(open || hovering ? Palette.text : CommandInk.label)
                }
                VectorIcon(glyph: .chevronDown, size: 10)
                    .foregroundStyle(open || hovering ? Palette.text : CommandInk.icon)
            }
            .padding(.leading, title == nil ? 0 : 8)
            .padding(.trailing, title == nil ? 0 : 6)
            .frame(minWidth: 20)
            .frame(height: 20)
            .background(open ? CommandInk.open : hovering ? CommandInk.hover : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
        }
    }
}

/// One of the box's commands. A click runs it. While it runs the button is
/// red, and a click stops it.
private struct CommandButton: View {
    let store: EditorStore
    let command: ProjectCommand
    let named: Bool
    let edit: () -> Void
    @State private var hovering = false
    /// Running for long enough to say so: what is over in a blink goes to its
    /// tick without a flash of red.
    @State private var red = false

    var body: some View {
        let run = store.tab(of: command.id)?.run
        let again = store.startingAgain.contains(command.id)
        let running = run?.isRunning == true || again
        let red = running && red
        Button {
            if running { store.stop(command) } else { store.run(command) }
        } label: {
            HStack(spacing: 6) {
                CommandMark(icon: command.icon, run: running && !red ? nil : run, startingAgain: again && red, stops: true)
                if named {
                    Text(command.title)
                        .font(Fonts.sans(12, .medium))
                        .foregroundStyle(red ? Palette.errorText : hovering ? Palette.text : CommandInk.label)
                        .lineLimit(1)
                        .frame(maxWidth: 120)
                        .fixedSize()
                }
            }
            .padding(.leading, named ? 8 : 6)
            .padding(.trailing, named ? 9 : 6)
            .frame(height: 20)
            .background(red ? (hovering ? CommandInk.stopHover : CommandInk.stop) : hovering ? CommandInk.hover : .clear,
                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(CommandPressStyle())
        .task(id: running) {
            if running { try? await Task.sleep(for: .milliseconds(300)) }
            if !Task.isCancelled { self.red = running }
        }
        .onHover { hovering = $0 }
        .help(help(run, running: running))
        .accessibilityLabel([command.title, CommandMark.words(run)].compactMap { $0 }.joined(separator: ", "))
        .accessibilityHint(running ? "Stops it" : "Runs \(command.command)")
        .agentContextMenu(width: 240) {
            if running {
                DropMenuRow("Stop", glyph: .stop) { store.stop(command) }
            }
            DropMenuRow(run == nil ? "Run" : "Run Again", glyph: run == nil ? .play : .reload) { store.run(command) }
            if let session = store.tab(of: command.id) {
                DropMenuRow("Show Its Terminal", glyph: .terminal) { store.showTab(of: session) }
            }
            DropMenuDivider()
            DropMenuRow("Edit…", glyph: .annotatePen, action: edit)
            DropMenuRow("Remove from Bar", glyph: .close) { store.commands.setButton(command.id, false) }
        }
    }

    private func help(_ run: CommandRun?, running: Bool) -> String {
        let keys = store.commands.shortcut(for: command.id).map { " (\($0.label))" } ?? ""
        if running { return "Stop \(command.title)" }
        let words = CommandMark.words(run).map { $0.prefix(1).uppercased() + $0.dropFirst() + ". " } ?? ""
        return words + command.command + (command.folder.isEmpty ? "" : " in \(command.folder)") + keys
    }
}

private struct CommandPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.opacity(configuration.isPressed ? 0.7 : 1) }
}

// MARK: - The menu

/// Every command the project has: the buttons, then each file's and folder's
/// own, and a way to add one. A long list is found through by typing.
struct CommandList: View {
    let store: EditorStore
    let add: (ProjectCommands.Draft) -> Void
    let edit: (ProjectCommand) -> Void
    @Environment(\.menuNav) private var nav
    @Environment(\.closeDropMenu) private var close
    @State private var opened: Set<String> = []
    /// There is more of the list below what shows.
    @State private var more = false

    static let width: CGFloat = 380
    private static let tallest: CGFloat = 430
    /// A list longer than this shows its first few, and the rest when asked.
    private static let long = 7
    private static let few = 5

    private enum Line: Identifiable {
        case file(EditorDocument)
        case tests(EditorDocument)
        case rule(String)
        case heading(String)
        case command(ProjectCommand, button: Bool)
        case more(String, Int)

        var id: String {
            switch self {
            case .file: "file"
            case .tests: "tests"
            case .rule(let of): "rule " + of
            case .heading(let title): "heading " + title
            case .command(let command, _): command.id
            case .more(let title, _): "more " + title
            }
        }

        var height: CGFloat {
            switch self {
            case .rule: 11
            case .heading: 26
            case .file, .tests, .command, .more: 28
            }
        }
    }

    private var query: String { nav?.typed?.trimmingCharacters(in: .whitespaces) ?? "" }

    private func lines(_ commands: ProjectCommands) -> [Line] {
        let buttons = commands.buttons
        let ids = Set(buttons.map(\.id))
        var lists: [(title: String, commands: [ProjectCommand], buttons: Bool)] = [("Buttons", buttons, true)]
        lists += commands.sources.map { source in (source.title, source.commands.filter { !ids.contains($0.id) }, false) }
        var lines: [Line] = []
        // The file in front, first.
        if let file = store.runnableFile {
            func matches(_ title: String) -> Bool { query.isEmpty || "\(title) \(file.name)".localizedCaseInsensitiveContains(query) }
            var own: [Line] = []
            if file.runnable != nil, matches("run this file") { own.append(.file(file)) }
            if !file.tests.found.isEmpty, matches("run its tests") { own.append(.tests(file)) }
            if !own.isEmpty { lines += [.heading(file.name)] + own }
        }
        for var list in lists {
            if !query.isEmpty { list.commands = list.commands.filter { Self.matches($0, in: list.title, query) } }
            guard !list.commands.isEmpty else { continue }
            if !lines.isEmpty { lines.append(.rule(list.title)) }
            lines.append(.heading(list.title))
            let whole = list.buttons || !query.isEmpty || opened.contains(list.title) || list.commands.count <= Self.long
            lines += list.commands.prefix(whole ? .max : Self.few).map { .command($0, button: list.buttons) }
            if !whole { lines.append(.more(list.title, list.commands.count - Self.few)) }
        }
        return lines
    }

    /// Whether a command has every word typed, in its name, what it runs, or
    /// the folder it is listed under.
    static func matches(_ command: ProjectCommand, in list: String, _ query: String) -> Bool {
        let text = [command.title, command.name, command.command, command.detail ?? "", command.folder, list].joined(separator: " ")
        return query.split(separator: " ").allSatisfy { text.localizedCaseInsensitiveContains($0) }
    }

    var body: some View {
        let commands = store.commands
        let lines = lines(commands)
        let height = lines.reduce(0) { $0 + $1.height }
        let long = commands.all.count > 10
        VStack(alignment: .leading, spacing: 0) {
            if long {
                field.padding(.bottom, 4)
            }
            if lines.isEmpty {
                if commands.loaded, query.isEmpty {
                    Text("No commands were found in this project’s files.")
                        .font(Fonts.sans(12))
                        .foregroundStyle(Palette.muted)
                        .padding(.horizontal, 9)
                        .frame(height: 36)
                }
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(lines) { line in view(line).frame(height: line.height) }
                        }
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    .frame(height: min(height, Self.tallest))
                    .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.containerSize.height < $0.contentSize.height - 4 } action: { more = $1 }
                    // Fading out where there is more below.
                    .mask {
                        VStack(spacing: 0) {
                            Rectangle()
                            LinearGradient(colors: [.black, .black.opacity(more ? 0 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 28)
                        }
                    }
                    .onChange(of: nav?.keyMoves) {
                        if let id = nav?.activeID { proxy.scrollTo(id) }
                    }
                }
            }
            if !lines.isEmpty { rule }
            CommandListRow(mark: .icon(.plus), title: query.isEmpty ? "Add a Command…" : "Add “\(query)”…") {
                add(ProjectCommands.Draft(command: query))
            }
        }
        .onAppear { if long { nav?.typed = "" } }
        .onChange(of: nav?.typed) { _, typed in
            // After the rows that are left have taken their places.
            DispatchQueue.main.async { if typed?.isEmpty == false { nav?.selectFirst() } else { nav?.activeID = nil } }
        }
    }

    private var rule: some View {
        Rectangle().fill(Look.site ? Palette.edge.opacity(0.14) : Palette.line).frame(height: 1).padding(.horizontal, 9).padding(.vertical, 5)
    }

    /// What is being typed. The window keeps the keyboard, so this shows it
    /// rather than takes it.
    private var field: some View {
        HStack(spacing: 7) {
            VectorIcon(glyph: .search, size: 12.5).foregroundStyle(Palette.faint)
            if let typed = nav?.typed, !typed.isEmpty {
                HStack(spacing: 1) {
                    Text(typed).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.head)
                    Rectangle().fill(EditorInk.accent).frame(width: 1.5, height: 14)
                }
            } else {
                Text("Find a command, or type a new one").foregroundStyle(Palette.faint)
            }
            Spacer(minLength: 0)
        }
        .font(Fonts.sans(13))
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(EditorInk.side, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(EditorInk.edge) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Find a command")
        .accessibilityValue(nav?.typed ?? "")
    }

    @ViewBuilder private func view(_ line: Line) -> some View {
        switch line {
        case .rule:
            rule
        case .file(let document):
            let run = store.run(of: document)
            let running = run?.isRunning == true
            CommandListRow(mark: .command(.run, run), title: "Run This File", detail: document.runnable?.command.command,
                           trailing: running ? "Stop" : nil, keys: "⌘R") {
                if running { store.stopFile(document) } else { Task { await store.runFile(document) } }
            }
        case .tests(let document):
            let running = document.tests.isRunning
            CommandListRow(mark: .command(.test, document.tests.run), title: "Run Its Tests",
                           detail: document.tests.found.count == 1 ? "1 test" : "\(document.tests.found.count) tests",
                           trailing: running ? "Stop" : nil, keys: "⌘U") {
                if running { store.stopTests(document) } else { store.runTests(document) }
            }
        case .heading(let title):
            Text(title)
                .font(Fonts.sans(11.5, .medium))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
                .padding(.horizontal, 9)
        case .command(let command, let button):
            let run = store.tab(of: command.id)?.run
            let running = run?.isRunning == true
            CommandListRow(
                mark: .command(button ? command.icon : nil, run),
                // One of a file's goes by the name the file gives it.
                title: button || command.given != nil ? command.title : command.name,
                detail: button ? command.command : command.detail ?? command.command,
                trailing: running ? "Stop" : nil,
                keys: store.commands.shortcut(for: command.id)?.label,
                pinned: button,
                pin: { store.commands.setButton(command.id, !button) },
                edit: { close(); edit(command) }
            ) {
                if running { store.stop(command) } else { store.run(command) }
            }
        case .more(let title, let count):
            CommandListRow(mark: .none, title: "Show \(count) more", quiet: true, stays: true) { opened.insert(title) }
        }
    }
}

/// A row of the menu, 28 points tall as the editor's are.
private struct CommandListRow: View {
    enum Mark {
        case none
        case icon(VectorGlyph)
        case command(CommandIcon?, CommandRun?)
    }

    let mark: Mark
    let title: String
    var detail: String?
    var trailing: String?
    var keys: String?
    var quiet = false
    /// The menu stays open after it.
    var stays = false
    var pinned = false
    var pin: (() -> Void)?
    var edit: (() -> Void)?
    let action: () -> Void

    @Environment(\.menuNav) private var nav
    @Environment(\.closeDropMenu) private var close
    @State private var id = UUID()

    private var active: Bool { nav?.activeID == id }

    var body: some View {
        Button(action: fire) {
            HStack(spacing: 0) {
                ZStack {
                    switch mark {
                    case .none: EmptyView()
                    case .icon(let glyph): VectorIcon(glyph: glyph, size: 13).foregroundStyle(CommandInk.icon)
                    case .command(let icon, let run): CommandMark(icon: icon, run: run, stops: true)
                    }
                }
                .frame(width: 14, height: 14)
                .padding(.trailing, 9)
                Text(title)
                    .font(Fonts.sans(13))
                    .foregroundStyle(quiet && !active ? Palette.muted : Palette.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let detail {
                    Text(detail)
                        .font(Fonts.mono(11.5))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                        .padding(.leading, 10)
                }
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing).font(Fonts.sans(12, .medium)).foregroundStyle(Palette.errorText).padding(.trailing, pin == nil ? 0 : 6)
                } else if let keys, !(active && pin != nil) {
                    Text(keys).font(Fonts.sans(12)).foregroundStyle(Palette.faint)
                }
                // Room for the row's own two buttons, drawn over it.
                if active, pin != nil { Color.clear.frame(width: 46, height: 1) }
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(active ? EditorInk.row : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(AsDrawnButtonStyle())
        .overlay(alignment: .trailing) {
            if active, let pin, let edit {
                HStack(spacing: 2) {
                    RowButton(glyph: .annotatePen, help: "Edit", action: edit)
                    RowButton(glyph: .pin, help: pinned ? "Remove from bar" : "Make it a button", on: pinned, action: pin)
                }
                .padding(.trailing, 5)
            }
        }
        .onHover { inside in
            if inside { nav?.activeID = id } else if active { nav?.activeID = nil }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("menu-card")).minY } action: { register($0) }
        .onAppear { register(0) }
        .onDisappear { nav?.unregister(id) }
        .id(id)
    }

    private func register(_ y: CGFloat) {
        nav?.register(MenuRegisteredItem(id: id, minY: y, enabled: true, isSubmenu: false, trigger: fire, openSubmenu: nil))
    }

    private func fire() {
        if !stays { close() }
        action()
    }

    private struct RowButton: View {
        let glyph: VectorGlyph
        let help: String
        var on = false
        let action: () -> Void
        @State private var hovering = false

        var body: some View {
            Button(action: action) {
                VectorIcon(glyph: glyph, size: 13)
                    .foregroundStyle(on ? EditorInk.accent : hovering ? Palette.text : Palette.muted)
                    .frame(width: 22, height: 22)
                    .background(hovering ? Palette.text.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(help)
            .accessibilityLabel(help)
        }
    }
}
