import AppKit
import SwiftUI

/// Adding a command, or changing one: what it runs, its name and icon, where
/// it runs, its keys, and who has it.
struct CommandForm: View {
    let commands: ProjectCommands
    @State var draft: ProjectCommands.Draft
    let done: () -> Void

    @State private var pickedIcon = false
    @State private var allIcons = false
    @State private var problem: String?
    @FocusState private var focus: Field?

    private enum Field { case command, name }

    private var editing: Bool { draft.id != nil }
    private var kind: ProjectCommands.Kind { draft.id.map(commands.kind) ?? .own }
    private var line: String { draft.command.trimmingCharacters(in: .whitespacesAndNewlines) }

    init(commands: ProjectCommands, draft: ProjectCommands.Draft, done: @escaping () -> Void) {
        self.commands = commands
        self.done = done
        var draft = draft
        if draft.id == nil, !draft.command.isEmpty { draft.icon = .guess(name: "", command: draft.command) }
        _draft = State(initialValue: draft)
        _pickedIcon = State(initialValue: draft.id != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(editing ? "Edit command" : "Add a command")
                .font(Fonts.sans(15, .semibold))
                .foregroundStyle(Palette.text)
                .padding(.bottom, 16)

            label("Command")
            FormField(focused: focus == .command) {
                TextField("", text: $draft.command, prompt: Text("npm run dev").foregroundStyle(Palette.faint))
                    .font(Fonts.mono(12.5))
                    .focused($focus, equals: .command)
                    .accessibilityLabel("Command")
            }
            .padding(.bottom, 14)

            label("Name and icon")
            HStack(spacing: 6) {
                FormField(focused: focus == .name) {
                    TextField("", text: $draft.name, prompt: Text(Self.name(for: line) ?? "Dev").foregroundStyle(Palette.faint))
                        .font(Fonts.sans(13))
                        .focused($focus, equals: .name)
                        .accessibilityLabel("Name")
                }
                ForEach(shortIcons, id: \.self) { icon in
                    IconTile(glyph: icon.glyph, help: icon.word, selected: draft.icon == icon) { pick(icon) }
                }
                IconTile(glyph: .moreHorizontal, help: allIcons ? "Fewer icons" : "More icons", selected: false, open: allIcons) { allIcons.toggle() }
            }
            if allIcons {
                HStack(spacing: 6) {
                    ForEach(CommandIcon.allCases, id: \.self) { icon in
                        IconTile(glyph: icon.glyph, help: icon.word, selected: draft.icon == icon) { pick(icon) }
                    }
                }
                .padding(.top, 6)
            }

            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    label("Runs in")
                    folders
                }
                VStack(alignment: .leading, spacing: 0) {
                    label("Shortcut")
                    ShortcutField(shortcut: $draft.shortcut)
                }
            }
            .padding(.top, 14)
            if let taken {
                Text(taken)
                    .font(Fonts.sans(11.5))
                    .foregroundStyle(Palette.gitModified)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }

            Rectangle().fill(EditorInk.edge).frame(height: 1).padding(.vertical, 14)

            VStack(alignment: .leading, spacing: 13) {
                toggle("Show as a button", on: $draft.button)
                toggle("Open its page in the browser when it’s ready", on: $draft.opensPage)
                if kind == .project {
                    Text("This changes it for you only. The project’s own file stays as it is.")
                        .font(Fonts.sans(11.5))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    toggle("Share it with the project", detail: "Saved in agentman.json, so everyone who opens this project gets it.", on: $draft.shared)
                }
            }

            if let problem {
                Text(problem)
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.errorText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 14)
            }

            HStack(spacing: 8) {
                if let id = draft.id, kind != .project || commands.isChanged(id) {
                    Button(kind == .project ? "Reset" : "Delete") {
                        problem = commands.remove(id)
                        if problem == nil { done() }
                    }
                    .buttonStyle(FormButtonStyle(kind: kind == .project ? .plain : .destructive))
                    .help(kind == .project ? "Back to what the project’s file says" : "Delete this command")
                }
                Spacer()
                Button("Cancel", action: done)
                    .buttonStyle(FormButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(editing ? "Save" : "Add", action: save)
                    .buttonStyle(FormButtonStyle(kind: .main))
                    .keyboardShortcut(.defaultAction)
                    .disabled(line.isEmpty)
            }
            .padding(.top, 18)
        }
        .padding(19)
        .frame(width: 420)
        .onAppear { focus = draft.command.isEmpty || editing ? .command : .name }
        .onChange(of: draft.command) {
            if !pickedIcon { draft.icon = .guess(name: draft.name, command: draft.command) }
        }
        .onChange(of: draft.name) {
            if !pickedIcon { draft.icon = .guess(name: draft.name, command: draft.command) }
        }
    }

    private func save() {
        var saved = draft
        if saved.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { saved.name = Self.name(for: line) ?? line }
        problem = commands.save(saved)
        if problem == nil { done() }
    }

    private func pick(_ icon: CommandIcon) {
        draft.icon = icon
        pickedIcon = true
    }

    /// Three to choose from beside the name, the chosen one among them.
    private var shortIcons: [CommandIcon] {
        let usual: [CommandIcon] = [.run, .test, .database]
        return usual.contains(draft.icon) || allIcons ? usual : [.run, .test, draft.icon]
    }

    /// What a command is called when nobody says: "Deploy" for
    /// "./scripts/deploy.sh prod", "Dev" for "npm run dev".
    static func name(for line: String) -> String? {
        let passed: Set<String> = ["npm", "pnpm", "yarn", "bun", "npx", "bunx", "run", "exec", "make", "just", "sudo", "env", "sh", "bash", "zsh",
                                   "node", "python", "python3", "uv", "go", "cargo", "swift", "docker", "compose"]
        let words = line.split(separator: " ").map(String.init)
        let word = words.first { !passed.contains($0) && !$0.hasPrefix("-") && !$0.contains("=") && $0 != "." } ?? words.last
        guard let word else { return nil }
        let file = (word as NSString).lastPathComponent
        let name = ProjectCommand.title(((file as NSString).deletingPathExtension).isEmpty ? file : (file as NSString).deletingPathExtension)
        return name.isEmpty ? nil : name
    }

    private var taken: String? {
        guard let keys = draft.shortcut else { return nil }
        if let other = commands.command(for: keys), other.id != draft.id { return "\(keys.label) runs \(other.title) now. It will run this command instead." }
        if let does = keys.taken() { return "\(keys.label) is used for \(does). In the editor it will run this command instead." }
        return nil
    }

    /// The folders a command may run in: the project's, those with commands
    /// of their own, then the rest at the top.
    private var folders: some View {
        let known = commands.found.flatMap(\.commands).map(\.folder).filter { !$0.isEmpty }
        let all = CommandFinder.folders(in: commands.root)
        let first = all.filter { known.contains($0) || $0 == draft.folder }
        let rest = all.filter { !$0.contains("/") && !first.contains($0) }
        return Menu {
            Button(commands.root.lastPathComponent) { draft.folder = "" }
            if !first.isEmpty { Divider() }
            ForEach(first, id: \.self) { folder in Button(folder) { draft.folder = folder } }
            if !rest.isEmpty { Divider() }
            ForEach(rest, id: \.self) { folder in Button(folder) { draft.folder = folder } }
        } label: {
            FormField(focused: false) {
                HStack(spacing: 6) {
                    Text(draft.folder.isEmpty ? commands.root.lastPathComponent : draft.folder)
                        .font(Fonts.sans(13))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .truncationMode(.head)
                    Spacer(minLength: 0)
                    VectorIcon(glyph: .chevronDown, size: 11).foregroundStyle(Palette.muted)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Runs in")
    }

    private func label(_ text: String) -> some View {
        Text(text).font(Fonts.sans(12)).foregroundStyle(Palette.muted).padding(.bottom, 6)
    }

    private func toggle(_ title: String, detail: String? = nil, on: Binding<Bool>) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Fonts.sans(13)).foregroundStyle(Palette.text)
                if let detail {
                    Text(detail).font(Fonts.sans(11.5)).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Toggle("", isOn: on).labelsHidden().toggleStyle(.appSwitch).controlSize(.small).accessibilityLabel(title)
        }
    }
}

/// The box around what is typed or picked in the form.
private struct FormField<Content: View>: View {
    let focused: Bool
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        content()
            .textFieldStyle(.plain)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 32, maxHeight: 32, alignment: .leading)
            .background(EditorInk.code, in: shape)
            .overlay { shape.strokeBorder(focused ? EditorInk.accent : EditorInk.edge, lineWidth: focused ? 1.5 : 1) }
            .contentShape(Rectangle())
    }
}

private struct IconTile: View {
    let glyph: VectorGlyph
    let help: String
    let selected: Bool
    var open = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
        Button(action: action) {
            VectorIcon(glyph: glyph, size: 14)
                .foregroundStyle(selected || hovering ? Palette.text : Palette.muted)
                .frame(width: 32, height: 32)
                .background(selected || open ? EditorInk.row : hovering ? EditorInk.hover : EditorInk.code, in: shape)
                .overlay { shape.strokeBorder(selected ? EditorInk.accent : EditorInk.edge, lineWidth: selected ? 1.5 : 1) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Takes the keys pressed while it is waiting for them.
private struct ShortcutField: View {
    @Binding var shortcut: CommandShortcut?
    @State private var waiting = false
    @State private var monitor: Any?

    var body: some View {
        Button { waiting ? stop() : listen() } label: {
            FormField(focused: waiting) {
                Text(waiting ? "Press the keys" : shortcut?.label ?? "None")
                    .font(Fonts.sans(13))
                    .foregroundStyle(shortcut == nil || waiting ? Palette.faint : Palette.text)
            }
        }
        .buttonStyle(.plain)
        .overlay(alignment: .trailing) {
            if shortcut != nil, !waiting { CrossButton(help: "Clear the shortcut", size: 20) { shortcut = nil }.padding(.trailing, 6) }
        }
        .help("Click, then press the keys: ⌘ or ⌃ with another")
        .accessibilityLabel("Shortcut")
        .accessibilityValue(shortcut?.label ?? "None")
        .onDisappear(perform: stop)
    }

    private func listen() {
        waiting = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { event in
            // A click anywhere is a change of mind; it goes where it was meant.
            if event.type == .leftMouseDown {
                DispatchQueue.main.async(execute: stop)
                return event
            }
            let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            if plain, event.keyCode == 53 {
                stop()
            } else if plain, event.keyCode == 51 {
                shortcut = nil
                stop()
            } else if let keys = CommandShortcut(event) {
                shortcut = keys
                stop()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        waiting = false
    }
}

/// The form's buttons, taller than the editor's bars have them.
private struct FormButtonStyle: ButtonStyle {
    var kind = EditorButtonStyle.Kind.plain

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, kind: kind) }

    private struct Face: View {
        let configuration: Configuration
        let kind: EditorButtonStyle.Kind
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 7, style: .continuous)
            let over = hovering && enabled
            configuration.label
                .font(Fonts.sans(13, .medium))
                .foregroundStyle(kind == .main ? Palette.onInverse : kind == .destructive ? Palette.errorText : Palette.text)
                .padding(.horizontal, 13)
                .frame(height: 28)
                .background(kind == .main ? Palette.inverse.opacity(over ? 0.9 : 1) : over ? EditorInk.row : .clear, in: shape)
                .overlay { if kind != .main { shape.strokeBorder(EditorInk.edge) } }
                .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
