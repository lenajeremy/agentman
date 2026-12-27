import SwiftUI

/// What changed in the folder since the last commit: the message and the
/// commit, who changed how many files, then the files, folder by folder,
/// each with its lines added and taken out and a box to tick once looked at.
struct EditorChangedFiles: View {
    let store: EditorStore
    @AppStorage(EditorChangedFiles.flatKey) private var flat = false
    @State private var counts: [String: FileLineCounts] = [:]

    /// One list rather than a group for each folder.
    static let flatKey = "editorChangesFlat"

    var body: some View {
        let paths = store.changedPaths
        VStack(spacing: 0) {
            CommitBox(store: store)
            if paths.isEmpty {
                Text(store.isRepository ? "Nothing has changed since the last commit." : "This folder isn’t in a Git repository.")
                    .font(Fonts.sans(12.5))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                let _ = store.changeRevision
                let looked = Set(paths.filter { store.isLookedCached($0) })
                ChangedFilesHeading(firstPath: paths[0], rootPath: store.root.path, count: paths.count, looked: looked.count)
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(paths.enumerated()), id: \.element) { index, path in
                                let folder = (path as NSString).deletingLastPathComponent
                                if !flat, index == 0 || (paths[index - 1] as NSString).deletingLastPathComponent != folder {
                                    FolderHeading(name: folder.isEmpty ? store.name : folder)
                                        .padding(.top, index == 0 ? 0 : 4)
                                }
                                // The tick worked out here from background-refreshed
                                // stamps, avoiding per-row stat() calls on the main thread.
                                ChangedFileRow(store: store, path: path, mark: store.marks[path], counts: counts[path],
                                               looked: looked.contains(path), selected: store.reviewPath == path,
                                               folder: flat ? folder : "")
                                    .equatable()
                            }
                        }
                        .padding(.top, 2)
                        .padding(.bottom, 10)
                    }
                    .scrollIndicators(.automatic)
                    .onChange(of: store.reviewPath, initial: true) { _, path in if let path { proxy.scrollTo(path) } }
                }
                .onAppear { store.loadLooked() }
                .task(id: "\(store.changeRevision)·\(paths.count)·\(paths.hashValue)") {
                    counts = await Self.counts(in: store, paths: paths)
                }
            }
        }
    }

    nonisolated private static let maxUntrackedBytes = 4 * 1024 * 1024

    /// Lines added and taken out of each file since the last commit; a new
    /// file's lines, all added. Read off the main thread with a size/binary cap.
    static func counts(in store: EditorStore, paths: [String]) async -> [String: FileLineCounts] {
        let root = store.root
        let marks = store.marks
        // Named from this folder, as the marks are, not from the repository's
        // top, and whole, as they are written.
        let numstat = await Git.run(["diff", "--numstat", "--relative", "--no-renames", "-z", "HEAD"], in: root) ?? ""
        return await Task.detached(priority: .utility) {
            var counts = FileLineCounts.parse(numstat)
            for path in paths where counts[path] == nil && (marks[path] == .untracked || marks[path] == .added) {
                let url = root.appendingPathComponent(path)
                guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue,
                      size <= maxUntrackedBytes,
                      let data = try? Data(contentsOf: url, options: .mappedIfSafe),
                      !data.prefix(8192).contains(0) else { continue }
                var newlines = 0
                for byte in data where byte == 0x0A { newlines += 1 }
                counts[path] = FileLineCounts(added: newlines, removed: 0)
            }
            return counts
        }.value
    }
}

struct FileLineCounts: Equatable, Sendable {
    let added: Int
    let removed: Int

    /// `git diff --numstat -z`, read; a binary file, which has no lines to
    /// count, is left out.
    nonisolated static func parse(_ numstat: String) -> [String: FileLineCounts] {
        var counts: [String: FileLineCounts] = [:]
        for record in numstat.split(separator: "\0") {
            let parts = record.split(separator: "\t", maxSplits: 2)
            guard parts.count == 3, let added = Int(parts[0]), let removed = Int(parts[1]) else { continue }
            counts[String(parts[2])] = FileLineCounts(added: added, removed: removed)
        }
        return counts
    }
}

/// Isolated so `agents.sessions` / `briefs` ticks only update the 1-line
/// heading instead of re-evaluating every file row below it.
private struct ChangedFilesHeading: View {
    @Environment(AgentsStore.self) private var agents
    let firstPath: String
    let rootPath: String
    let count: Int
    let looked: Int

    var body: some View {
        let files = count == 1 ? "1 file" : "\(count) files"
        let who = EditorChanger.find(path: firstPath, root: rootPath, sessions: agents.sessions,
                                     briefs: agents.manager.briefs, now: Date())?.session
        HStack(spacing: 6) {
            if let who {
                AgentMark(kind: who.kind, size: 12)
                // The mark says who in a narrow column.
                ViewThatFits(in: .horizontal) {
                    Text("\(AgentName.of(who.kind)), \(files)")
                    Text(files)
                }
                .lineLimit(1)
                .help("Changed by \(AgentName.of(who.kind))")
            } else {
                Text("\(files) changed")
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            Text("\(looked) of \(count) reviewed")
                .font(Fonts.sans(12))
                .foregroundStyle(Palette.faint)
                .lineLimit(1)
                .layoutPriority(1)
        }
        .font(Fonts.sans(12.5, .medium))
        .foregroundStyle(Palette.text)
        .padding(.horizontal, 12)
        .frame(height: 32)
        .overlay(alignment: .top) { Rectangle().fill(EditorInk.line).frame(height: 1) }
    }
}

private struct FolderHeading: View {
    let name: String

    var body: some View {
        Text(name)
            .font(Fonts.sans(12))
            .foregroundStyle(Palette.muted)
            .lineLimit(1)
            .truncationMode(.head)
            .padding(.horizontal, 12)
            .frame(height: SideRow.height)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(name)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct ChangedFileRow: View, Equatable {
    let store: EditorStore
    let path: String
    let mark: GitMark?
    var counts: FileLineCounts?
    let looked: Bool
    let selected: Bool
    let folder: String
    @State private var hovering = false

    nonisolated static func == (lhs: ChangedFileRow, rhs: ChangedFileRow) -> Bool {
        lhs.path == rhs.path && lhs.mark == rhs.mark && lhs.counts == rhs.counts &&
            lhs.looked == rhs.looked && lhs.selected == rhs.selected && lhs.folder == rhs.folder
    }

    var body: some View {
        let name = (path as NSString).lastPathComponent
        Button { store.review(path) } label: { face(name) }
            .buttonStyle(AsDrawnButtonStyle())
            .focusable(false)
            .help("\(path), \(mark?.word.lowercased() ?? "changed")")
            .accessibilityLabel("\(path), \(mark?.word.lowercased() ?? "changed")")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .overlay(alignment: .trailing) {
                Button { store.setLooked(path, !looked) } label: {
                    LookedBox(on: looked)
                        .frame(width: 26, height: SideRow.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .padding(.trailing, 6)
                .help(looked ? "Mark as not reviewed" : "Mark as reviewed")
                .accessibilityLabel("\(name) reviewed")
                .accessibilityAddTraits(looked ? .isSelected : [])
            }
            .onHover { hovering = $0 }
            .contextMenu {
                Button("See Changes") { store.review(path) }
                if mark != .deleted {
                    Button("Open File") { store.open(path) }
                }
                Button("Ask an Agent About This") { store.askAgent(about: path) }
                Button(looked ? "Mark as Not Reviewed" : "Mark as Reviewed") { store.setLooked(path, !looked) }
                Divider()
                PathButtons(store: store, path: path)
            }
    }

    private func face(_ name: String) -> some View {
        HStack(spacing: 6) {
            FileTypeIcon(name: name, size: 16)
            FileNameText(name: name)
                .font(Fonts.sans(13))
                .foregroundStyle(looked ? Palette.muted : mark?.tint ?? Palette.text)
                .strikethrough(mark == .deleted)
                .layoutPriority(1)
            if !folder.isEmpty {
                Text(folder).font(Fonts.sans(11.5)).foregroundStyle(Palette.faint).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 4)
            Group {
                if let counts {
                    if counts.added > 0 || counts.removed == 0 { Text("+\(counts.added)").foregroundStyle(Palette.ok) }
                    if counts.removed > 0 { Text("−\(counts.removed)").foregroundStyle(Palette.errorText) }
                } else if let mark {
                    Text(mark.letter).foregroundStyle(mark.tint)
                }
            }
            .font(Fonts.mono(11))
            .fixedSize()
            .layoutPriority(2)
        }
        .padding(.leading, 12)
        // Room for the box.
        .padding(.trailing, 35)
        .frame(height: SideRow.height)
        .background {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(selected ? EditorInk.row : hovering ? EditorInk.hover : .clear)
                .padding(.horizontal, 6)
                .padding(.vertical, SideRow.gap)
        }
    }
}

// MARK: - Committing

/// The message, and the button for what comes next: committing while files
/// are changed, then pushing, then a pull request. The daemon does it in
/// the editor's folder, whether or not an agent works there.
private struct CommitBox: View {
    @Environment(AgentsStore.self) private var agents
    @Bindable var store: EditorStore
    @State private var state: GitState?
    @State private var running: String?
    @State private var outcome: GitOutcome?
    @State private var reread = 0
    @State private var confirming: GitAction?
    /// Files with edits not saved, asked about before they're committed.
    @State private var unsaved: Unsaved?
    @FocusState private var writing: Bool

    private struct Unsaved {
        let names: [String]
        let push: Bool
    }

    var body: some View {
        let files = store.commitFiles
        let next = GitAction.next(committing: files.paths.count, state)
        VStack(alignment: .leading, spacing: 8) {
            if !files.paths.isEmpty {
                message
            }
            if !files.paths.isEmpty || !next.isIdle || running != nil {
                HStack(spacing: 1) {
                    Button { start(next) } label: {
                        Text(running ?? title(next))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .buttonStyle(CommitButtonStyle(edge: .leading))
                    .disabled(running != nil || (!files.paths.isEmpty && branch == nil))
                    .help(branch == nil ? "Check out a branch to commit" : files.paths.isEmpty ? title(next) : "\(title(next)) (⌘↩)")
                    Menu {
                        Button("Commit") { start(.commit(push: false)) }.disabled(files.paths.isEmpty || branch == nil)
                        Button("Commit and Push") { start(.commit(push: true)) }
                            .disabled(files.paths.isEmpty || branch == nil || (state?.remote ?? state?.upstream) == nil)
                        Divider()
                        Button("Push…") { start(.push) }.disabled(!GitAction.canPush(state))
                        Button("Create Pull Request…") { start(.createPR) }.disabled(!GitAction.canCreatePR(state))
                    } label: {
                        Image(systemName: "chevron.down").font(.system(size: 9.5, weight: .semibold))
                            .accessibilityLabel("More ways to commit")
                    }
                    .menuStyle(.button)
                    .buttonStyle(CommitButtonStyle(edge: .trailing))
                    .menuIndicator(.hidden)
                    .frame(width: 28)
                    .disabled(running != nil)
                    .help("Commit, push or open a pull request")
                }
            }
            if !files.paths.isEmpty, branch == nil, store.isRepository {
                note("You’re on a single commit, not a branch. Check out a branch to commit.")
            }
            if let leftOut = store.leftOut {
                note(leftOut)
                    .help(store.changedPaths.filter(PrivatePaths.isPrivate).joined(separator: "\n"))
            }
            if let outcome { said(outcome) }
        }
        .padding(store.changedPaths.isEmpty && next.isIdle && running == nil && outcome == nil ? 0 : 10)
        .task(id: "\(store.branch ?? "")·\(store.changedPaths.isEmpty)·\(reread)·\(agents.status == .connected)") {
            state = try? await agents.git(.gitStatus, folder: store.root.path)
        }
        .alert(confirming?.question(state) ?? "", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } })) {
            Button(confirming == .createPR ? "Create Pull Request" : confirming == .push ? "Push" : "Commit and Push") {
                let action = confirming
                confirming = nil
                switch action {
                case .commit: checkUnsaved(push: true)
                case .push: run([.push])
                case .createPR: run([.createPR])
                case .idle, nil: break
                }
            }
            Button("Cancel", role: .cancel) { confirming = nil }
        } message: {
            Text(confirming?.explanation(state) ?? "")
        }
        .confirmationDialog(unsavedTitle, isPresented: Binding(get: { unsaved != nil }, set: { if !$0 { unsaved = nil } })) {
            Button("Save and Commit") {
                let push = unsaved?.push ?? false
                store.saveAll()
                // One that couldn't be saved says why; nothing is committed.
                if store.documents.contains(where: { $0.isDirty && !$0.readOnly }) { unsaved = nil } else { commit(push: push) }
            }
            Button("Commit Without Them") { commit(push: unsaved?.push ?? false) }
            Button("Cancel", role: .cancel) { unsaved = nil }
        } message: {
            Text("A commit takes files as they are saved on disk.")
        }
    }

    private var branch: String? { store.branch == "HEAD" ? nil : store.branch }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Fonts.sans(11.5))
            .foregroundStyle(Palette.muted)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var message: some View {
        TextField("", text: $store.commitMessage,
                  prompt: Text("Commit message. Leave it empty and Agentman writes one.").foregroundStyle(Palette.faint), axis: .vertical)
            .textFieldStyle(.plain)
            .font(Fonts.sans(13))
            .lineLimit(2...8)
            .focused($writing)
            .disabled(running != nil)
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(EditorInk.code, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(writing ? EditorInk.accent : EditorInk.edge))
            .contentShape(Rectangle())
            .onTapGesture { writing = true }
            // ⌘Return commits, as in VS Code.
            .onKeyPress(keys: [.return], phases: .down) { press in
                guard press.modifiers.contains(.command) else { return .ignored }
                start(.commit(push: false))
                return .handled
            }
            .accessibilityLabel("Commit message")
    }

    private func said(_ outcome: GitOutcome) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(outcome.text)
                .foregroundStyle(outcome.failed ? Palette.errorText : Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            if let url = outcome.url, let link = URL(string: url) {
                Button("View") { NSWorkspace.shared.open(link) }
                    .buttonStyle(EditorButtonStyle())
                    .help(url)
            }
            CrossButton(help: "Dismiss") { self.outcome = nil }
        }
        .font(Fonts.sans(12))
        .task(id: outcome) {
            guard !outcome.failed, outcome.url == nil else { return }
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled, self.outcome == outcome { self.outcome = nil }
        }
    }

    private func title(_ action: GitAction) -> String {
        switch action {
        case .commit: branch.map { "Commit to \($0)" } ?? "Commit"
        case .push: (state?.ahead ?? 0) == 1 ? "Push 1 commit" : "Push \(state?.ahead ?? 0) commits"
        case .createPR: "Create pull request"
        case .idle(let label, _): label
        }
    }

    private var unsavedTitle: String {
        guard let unsaved else { return "" }
        return unsaved.names.count == 1 ? "\(unsaved.names[0]) has edits you haven’t saved." : "\(unsaved.names.count) files have edits you haven’t saved."
    }

    private func start(_ action: GitAction) {
        guard running == nil else { return }
        switch action {
        case .commit(let push):
            guard !store.commitFiles.paths.isEmpty, branch != nil else { return }
            // Straight to everyone's branch: asked first, as a push is.
            if push, state?.onDefaultBranch == true { confirming = action } else { checkUnsaved(push: push) }
        case .push, .createPR: confirming = action
        case .idle: break
        }
    }

    private func checkUnsaved(push: Bool) {
        store.saveThemselves()
        let dirty = store.documents.filter { $0.isDirty && !$0.readOnly }.map(\.name)
        if dirty.isEmpty { commit(push: push) } else { unsaved = Unsaved(names: dirty, push: push) }
    }

    private func commit(push: Bool) {
        unsaved = nil
        Task {
            // As the folder is now, edits just saved included.
            await store.refresh()
            let paths = store.commitFiles.paths
            guard !paths.isEmpty else { return }
            run([.commit(paths: paths, message: store.commitMessage)] + (push ? [.push] : []))
        }
    }

    private func run(_ steps: [GitStep]) {
        outcome = nil
        Task {
            let said = await agents.run(steps, folder: store.root.path) { running = $0 }
            running = nil
            outcome = said
            await store.refresh()
            // Committed, even when the push after it failed: the message was
            // that commit's.
            if said.committed { store.commitMessage = "" }
            if let path = store.reviewPath, store.marks[path] == nil { store.endReview() }
            reread += 1
        }
    }
}

/// The commit button in two halves: what it does, and the menu of the rest.
private struct CommitButtonStyle: ButtonStyle {
    let edge: HorizontalEdge

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, edge: edge) }

    private struct Face: View {
        let configuration: Configuration
        let edge: HorizontalEdge
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let outer: CGFloat = 7
            configuration.label
                .font(Fonts.sans(13, .medium))
                .foregroundStyle(Palette.onInverse)
                .padding(.horizontal, edge == .leading ? 10 : 0)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background(
                    Palette.inverse.opacity(configuration.isPressed ? 0.78 : hovering && enabled ? 0.9 : 1),
                    in: UnevenRoundedRectangle(
                        topLeadingRadius: edge == .leading ? outer : 0, bottomLeadingRadius: edge == .leading ? outer : 0,
                        bottomTrailingRadius: edge == .trailing ? outer : 0, topTrailingRadius: edge == .trailing ? outer : 0,
                        style: .continuous)
                )
                .opacity(enabled ? 1 : 0.5)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}
