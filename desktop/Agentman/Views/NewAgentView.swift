import AppKit
import SwiftUI

/// Starting an agent: what it should work on, in one box, with the
/// project, the agent, and whether it works on a copy as chips under the
/// words, the way Codex and Cursor start a task. Return starts it. On a
/// copy, it gets a worktree of its own named from the task, so several
/// agents can work on one repository at once and your files don't change
/// until you commit; a copy made before can be picked from the project.
struct NewAgentView: View {
    @Environment(AgentsStore.self) private var store
    @AppStorage("newAgentKind") private var kind = "claude"
    @AppStorage("newAgentFolder") private var folder = ""
    /// Whether a new task works on a copy, as the last one did.
    @AppStorage("newTaskOnACopy") private var onACopy = false
    @State private var message = ""
    @State private var attachments: [Attachment] = []
    @State private var showStashPicker = false
    @State private var statusBanner: String?
    /// The project's files, for `@` in the box.
    @State private var mentions: FileMentions?
    @State private var focused = true
    @State private var starting = false
    @State private var problem: String?
    @State private var agentMenuOpen = false
    @State private var whereMenuOpen = false
    /// Where in the folder it works.
    @State private var place: Place = .folder
    /// The folder's worktrees, its own first; none when it isn't in a repository.
    @State private var worktrees: [Worktree] = []
    /// Where it starts out, for screenshots of each choice.
    var startingPlace: Place?

    enum Place: Equatable {
        case folder
        case worktree(Worktree)
        /// Made, with this name, when the agent starts.
        case newWorktree(String)
    }

    static let kinds = ["claude", "codex", "cursor-cli", "opencode", "kiro", "antigravity", "muse"]

    var body: some View {
        VStack(spacing: 22) {
            Spacer(minLength: 40)
            Text("What should an agent work on?")
                .font(Look.site ? Fonts.display(30) : Fonts.sans(26, .semibold))
                .tracking(Look.site ? -0.4 : -0.5)
                .foregroundStyle(Palette.text)
                .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 10) {
                if !attachments.isEmpty {
                    AttachmentStrip(attachments: $attachments)
                        .padding(.horizontal, 6)
                }
                MessageField(
                    text: $message,
                    placeholder: "Describe the task, or leave blank to start an empty session…",
                    fontSize: 15,
                    enabled: !starting,
                    focused: $focused,
                    onSubmit: start,
                    mentions: mentions,
                    onStash: { handleStashShortcut() },
                    allowCmdSStash: true,
                    onLargePaste: { handleLargePaste($0) }
                )
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .frame(minHeight: 46, alignment: .topLeading)
                HStack(spacing: 6) {
                    whereMenu
                    agentMenu
                    if !worktrees.isEmpty, !onAWorktree {
                        CopyChip(on: $onACopy, repo: repo)
                    }
                    if !PromptStash.shared.entries.isEmpty {
                        Button {
                            showStashPicker.toggle()
                        } label: {
                            HStack(spacing: 4) {
                                VectorIcon(glyph: .stash, size: 12.5)
                                Text("\(PromptStash.shared.entries.count)")
                                    .font(Fonts.mono(10.5))
                            }
                            .foregroundStyle(showStashPicker ? Palette.text : Palette.muted)
                            .padding(.horizontal, 7)
                            .frame(height: 28)
                            .background(showStashPicker ? Palette.fill : .clear, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Stashed prompts (⌘S)")
                    }
                    if let statusBanner {
                        Text(statusBanner)
                            .font(Fonts.sans(11))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    startButton
                }
            }
            .padding(10)
            .background {
                RoundedRectangle(cornerRadius: 20, style: .continuous).hardShadowFill(Palette.surface, shadow: Palette.edge, depth: 3)
                    .onTapGesture { focused = true }
            }
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.edge, lineWidth: Palette.edgeWidth))
            .classicShadow(color: .black.opacity(0.06), radius: 18, y: 6)
            // The project's files for `@`/`#`, and stashed prompts, hung under the box.
            .overlay(alignment: .bottom) {
                if let mentions, mentions.isShown {
                    MentionList(mentions: mentions)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                        .frame(height: 0, alignment: .top)
                } else if showStashPicker {
                    PromptStashPopover(
                        stash: PromptStash.shared,
                        restore: { entry in restoreStash(entry.id) },
                        dismiss: { showStashPicker = false }
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .frame(height: 0, alignment: .top)
                }
            }
            .onChange(of: message) { _, _ in
                if showStashPicker { showStashPicker = false }
            }
            .zIndex(1)
            .frame(maxWidth: 640)

            // Only what needs saying: a problem, or where it's starting.
            Group {
                if let problem {
                    Text(problem)
                        .foregroundStyle(Palette.errorText)
                } else if starting {
                    Text("Starting \(AgentName.of(kind)) \(whereItStarts)…")
                        .foregroundStyle(Palette.muted)
                } else {
                    Text(" ")
                }
            }
            .font(TextStyle.caption)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 640)
            Spacer(minLength: 80)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Room for the window's top edge, as every page has.
        .safeAreaInset(edge: .top, spacing: 0) {
            Color.clear.frame(height: 32).windowTopBar()
        }
        .background(Palette.paper)
        .navigationTitle("New task")
        .task {
            applyPreset()
            await store.loadFolders()
            if folder.isEmpty || !FileManager.default.fileExists(atPath: folder) {
                folder = store.folders.first?.path ?? ""
            }
        }
        .task(id: folder) {
            if folder.isEmpty || !FileManager.default.fileExists(atPath: folder) {
                mentions = nil
            } else {
                let m = FileMentions.folder(folder)
                let targetFolder = folder
                m.threadsProvider = { [store] in
                    (store.sidebarSessions + store.resting.closed).filter { !$0.isHiddenFromLists }.map {
                        MentionThread(id: $0.id, name: $0.name, kind: $0.kind, cwd: $0.cwd,
                                      project: ProjectGroups.project(of: $0.cwd).name)
                    }
                }
                m.projectsProvider = { [store] in
                    var seen: Set<String> = []
                    var list: [MentionProject] = []
                    for group in ProjectGroups.make(store.sidebarSessions.filter { !$0.isHiddenFromLists }, saved: store.library?.projects ?? []) {
                        if seen.insert(group.folder).inserted {
                            list.append(MentionProject(id: group.id, name: group.name, folder: group.folder))
                        }
                    }
                    for f in store.folders {
                        let proj = ProjectGroups.project(of: f.path)
                        if seen.insert(f.path).inserted {
                            list.append(MentionProject(id: proj.id, name: proj.name, folder: f.path))
                        }
                    }
                    return list
                }
                m.prsProvider = { [store] query in
                    await store.listPRs(sessionId: nil, folder: targetFolder, query: query)
                }
                m.prepare()
                mentions = m
            }
            await loadWorktrees()
            if let startingPlace {
                place = startingPlace
                if case .newWorktree = startingPlace { onACopy = true; place = .folder }
            }
        }
        .onChange(of: store.newAgentPreset) { _, _ in applyPreset() }
        .onChange(of: store.newTaskWords) { _, _ in applyPreset() }
    }

    private var canStart: Bool { !starting && !folder.isEmpty }

    /// An existing worktree is chosen: it is the copy.
    private var onAWorktree: Bool {
        if case .worktree = place { return true }
        return false
    }

    private var startButton: some View {
        Button(action: start) {
            HStack(spacing: 7) {
                if starting {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Start")
                    Image(systemName: "return").font(.system(size: 10, weight: .semibold)).opacity(0.65)
                }
            }
        }
        .buttonStyle(.brand)
        .controlSize(.large)
        .disabled(!canStart)
        .help(folder.isEmpty ? "Choose a project first" : "Start \(AgentName.of(kind)) \(whereItStarts)")
    }

    /// The repository's name, as its worktrees know it.
    private var repo: String { worktrees.first?.repo ?? (folder as NSString).lastPathComponent }

    /// Where the agent will start, in words.
    private var whereItStarts: String {
        switch place {
        case .folder:
            return onACopy && !worktrees.isEmpty ? "in a new worktree of \(repo)" : "in \(shortened(folder))"
        case .worktree(let worktree):
            return "in worktree \(worktree.name) (\(worktree.branch ?? "detached HEAD"))"
        case .newWorktree(let name):
            return "in new worktree \(name) of \(repo)"
        }
    }

    /// A worktree's name as its branch, as the daemon makes it.
    static func branchName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "\\s+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-/"))
    }

    /// The copy's name: the task's first words, or the time when there are
    /// none, kept clear of the copies already there.
    static func copyName(for task: String, taken: Set<String>, now: Date = .now) -> String {
        var base = suggestedName(task)
        if base.isEmpty {
            let time = DateFormatter()
            time.dateFormat = "MMdd-HHmm"
            base = "task-" + time.string(from: now)
        }
        var name = base
        var next = 2
        while taken.contains(name) {
            name = "\(base)-\(next)"
            next += 1
        }
        return name
    }

    private func applyPreset() {
        if let words = store.newTaskWords {
            store.newTaskWords = nil
            message = words
            focused = true
        }
        guard let preset = store.newAgentPreset else { return }
        store.newAgentPreset = nil
        folder = preset.folder
        place = .folder
        if preset.newWorktree { onACopy = true }
    }

    private func loadWorktrees() async {
        guard !folder.isEmpty, let list = try? await store.listWorktrees(in: folder) else {
            worktrees = []
            if place != .folder { place = .folder }
            return
        }
        worktrees = list
        if case .worktree(let chosen) = place, !list.contains(where: { $0.path == chosen.path }) { place = .folder }
    }

    private var agentMenu: some View {
        DropMenu(open: $agentMenuOpen, edge: .leading, width: 236) {
            Pill {
                AgentMark(kind: kind, size: 14)
                Text(AgentName.of(kind))
            }
        } header: {
            DropMenuHeader(eyebrow: "Agent", title: AgentName.of(kind)) {
                AgentMark(kind: kind, size: 16)
            }
        } content: {
            ForEach(Self.kinds, id: \.self) { option in
                DropMenuRow(
                    title: AgentName.of(option),
                    checked: option == kind,
                    icon: { AgentMark(kind: option, size: 14) }
                ) {
                    kind = option
                }
            }
        }
        .fixedSize()
        .help("Which agent to start")
    }

    /// Where it works: a recent project, and in a repository, a copy of it
    /// made before.
    private var whereMenu: some View {
        DropMenu(open: $whereMenuOpen, edge: .leading, width: 296) {
            Pill {
                switch place {
                case .folder:
                    VectorIcon(glyph: .folder, size: 12.5)
                    Text(folder.isEmpty ? "Choose a project" : (folder as NSString).lastPathComponent)
                case .worktree(let worktree):
                    VectorIcon(glyph: .layers, size: 12.5)
                    Text("\(worktree.repo) · \(worktree.name)")
                case .newWorktree(let name):
                    VectorIcon(glyph: .layers, size: 12.5)
                    Text("\(repo) · \(name)")
                }
            }
        } header: {
            DropMenuHeader(
                eyebrow: "Workspace",
                title: folder.isEmpty ? "Choose a project" : (folder as NSString).abbreviatingWithTildeInPath,
                mono: !folder.isEmpty
            )
        } content: {
            let recents = Array(store.folders.prefix(10))
            if !recents.isEmpty {
                DropMenuSection("Recent")
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(recents) { recent in
                            DropMenuRow(
                                shortened(recent.path),
                                glyph: .folder,
                                checked: recent.path == folder && place == .folder
                            ) {
                                folder = recent.path
                                place = .folder
                            }
                        }
                    }
                }
                .scrollIndicators(.automatic)
                .frame(maxHeight: 240)
            }
            let copies = worktrees.filter { $0.path != folder && $0.main != true }
            if !copies.isEmpty {
                DropMenuSection("Worktrees of \(repo)")
                ForEach(copies) { worktree in
                    DropMenuRow(worktree.name, glyph: .layers, checked: place == .worktree(worktree)) {
                        place = .worktree(worktree)
                    }
                }
            }
            DropMenuDivider()
            DropMenuRow("Choose a Folder…", glyph: .folderPlus, action: choose)
        }
        .fixedSize()
        .help(folder.isEmpty ? "Project folder" : folder)
    }

    /// A worktree's name from the task: its first few words.
    static func suggestedName(_ task: String) -> String {
        let words = task.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(4)
        return words.joined(separator: "-")
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: folder.isEmpty ? NSHomeDirectory() : folder)
        panel.message = "Choose where the agent works"
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            folder = url.path
            place = .folder
        }
    }

    private func start() {
        guard canStart else { return }
        starting = true
        problem = nil
        // On a copy: a new one, named from the task, unless one was chosen.
        if place == .folder, onACopy, !worktrees.isEmpty {
            place = .newWorktree(Self.copyName(for: message, taken: Set(worktrees.map(\.name))))
        }
        Task {
            var target = folder
            var madeCopy = false
            switch place {
            case .folder:
                break
            case .worktree(let worktree):
                target = worktree.path
            case .newWorktree(let name):
                do {
                    let made = try await store.createWorktree(in: folder, name: name)
                    target = made.path
                    madeCopy = true
                    await loadWorktrees()
                    // Kept chosen: a retry after a failed start uses this
                    // copy rather than making another.
                    if let listed = worktrees.first(where: { $0.path == made.path }) { place = .worktree(listed) }
                } catch {
                    problem = error.localizedDescription
                    place = .folder
                    starting = false
                    return
                }
            }
            // Files named with @ by their path in the project, which a copy
            // of it has too.
            let files = attachments.compactMap(\.file)
            var fileRefs: [String] = []
            for file in files {
                if !file.path.contains(where: \.isWhitespace) {
                    fileRefs.append("@" + file.path)
                } else {
                    switch await store.keepDraftFile(file, for: nil, folder: target) {
                    case .success(let kept): fileRefs.append("@" + kept)
                    case .failure(let err):
                        problem = err.message
                        starting = false
                        return
                    }
                }
            }
            let resolvedResult = mentions?.resolveWithReferences(message, folder: folder)
            let resolved = resolvedResult?.text ?? message
            let mentionRefs = resolvedResult?.references ?? []
            let words = fileRefs.isEmpty ? resolved
                : fileRefs.joined(separator: " ") + (resolved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : "\n\n" + resolved)
            problem = await store.startAgent(kind: kind, folder: target, message: words, references: mentionRefs)
            starting = false
            // Started: the next task starts as this one was set up, on a
            // fresh copy.
            if problem == nil {
                message = ""
                attachments = []
                if madeCopy { place = .folder }
            }
        }
    }

    private func handleStashShortcut() -> Bool {
        let hasContent = !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
        if hasContent {
            if PromptStash.shared.stash(text: message, attachments: attachments, quotes: [], sessionId: nil) != nil {
                message = ""
                attachments = []
                showStashPicker = false
                flashStatus("Prompt stashed · ⌘S to restore")
                return true
            }
            return false
        }
        let count = PromptStash.shared.entries.count
        if count == 1 {
            restoreStash(nil)
            return true
        } else if count > 1 {
            showStashPicker.toggle()
            return true
        }
        return false
    }

    private func restoreStash(_ id: UUID?) {
        let hasExisting = !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty
        guard let restored = PromptStash.shared.pop(id) else { return }
        if hasExisting {
            PromptStash.shared.stash(text: message, attachments: attachments, quotes: [], sessionId: nil)
        }
        message = restored.text
        attachments = restored.attachments
        focused = true
        flashStatus(hasExisting ? "Swapped with stashed prompt" : "Restored stashed prompt")
    }

    private func handleLargePaste(_ pasted: String) -> Bool {
        guard attachments.count < Attachments.maxCount,
              let file = Attachments.make(pastedText: pasted) else { return false }
        attachments.append(file)
        let kb = max(1, (pasted.utf8.count + 512) / 1024)
        flashStatus("Attached \(kb) KB paste as file (⇧⌘V pastes inline)")
        return true
    }

    private func flashStatus(_ text: String) {
        statusBanner = text
        Task {
            try? await Task.sleep(for: .seconds(2.4))
            if statusBanner == text { statusBanner = nil }
        }
    }

    private func shortened(_ path: String) -> String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

/// "On a copy": a switch in the box's row. On, the agent gets its own copy
/// of the repository, and your files don't change until you commit its work.
private struct CopyChip: View {
    @Binding var on: Bool
    let repo: String
    @State private var hovering = false

    var body: some View {
        Button { on.toggle() } label: {
            HStack(spacing: 6) {
                VectorIcon(glyph: on ? .check : .layers, size: 12)
                Text("Use worktree")
            }
            .font(TextStyle.caption)
            .foregroundStyle(on ? Palette.text : Palette.textSecondary)
            .padding(.horizontal, 10)
            .frame(height: 30)
            .background {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(on ? Palette.needsYouWash : (hovering ? Palette.fillStrong : Palette.fill))
                    .overlay {
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(on ? Palette.needsYou.opacity(0.5) : .clear)
                    }
            }
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(on ? "Isolates the agent in a separate worktree of \(repo) so your working tree stays clean."
                 : "Works directly in \(repo). Turn on to isolate changes in a new worktree.")
        .accessibilityLabel("Use worktree")
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A rounded choice in a message box's bottom row.
struct Pill<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 6) {
            content
            VectorIcon(glyph: .chevronDown, size: 10, lineWidth: 1.5)
                .foregroundStyle(Palette.faint)
        }
        .font(TextStyle.caption)
        .foregroundStyle(Palette.textSecondary)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Palette.fill, in: Capsule())
    }
}

/// Naming a new worktree: one field, the name it gets for its folder and
/// its branch, suggested from the task.
struct WorktreeNamer: View {
    let repo: String
    /// The branch it starts from.
    let from: String?
    let suggestion: String
    let done: (String?) -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("New worktree of \(repo)")
                .font(TextStyle.bodyMedium)
                .foregroundStyle(Palette.text)
            TextField("Name, such as rate-limits", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(use)
            Text("Creates a separate folder and branch\(from.map { " from \($0)" } ?? "") so this agent can work in parallel without conflicts.")
                .font(TextStyle.caption)
                .foregroundStyle(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }
                    .buttonStyle(.brandSecondary)
                    .keyboardShortcut(.cancelAction)
                Button("Use", action: use)
                    .buttonStyle(.brand)
                    .keyboardShortcut(.defaultAction)
                    .disabled(NewAgentView.branchName(name).isEmpty)
            }
        }
        .padding(14)
        .frame(width: 300)
        .onAppear {
            name = suggestion
            focused = true
        }
    }

    private func use() {
        let branch = NewAgentView.branchName(name)
        guard !branch.isEmpty else { return }
        done(branch)
    }
}
