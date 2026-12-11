import AppKit
import SwiftUI

extension EnvironmentValues {
    /// The editor's files, for `@` in a message box, where there is an
    /// editor around it (its agent panel); nil elsewhere.
    @Entry var fileMentions: FileMentions?
}

/// A thread offered for `@` mentions in the composer.
struct MentionThread: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var kind: String
    var cwd: String
    var project: String
}

/// A project folder offered for `@` mentions in the composer.
struct MentionProject: Identifiable, Hashable, Sendable {
    var id: String
    var name: String
    var folder: String
}

/// One candidate shown in `MentionList` (`@` files/threads/projects or `#` PRs).
enum MentionItem: Identifiable, Hashable {
    case file(String)
    case thread(MentionThread)
    case project(MentionProject)
    case pr(PullRequest)

    var id: String {
        switch self {
        case .file(let path): "file:\(path)"
        case .thread(let t): "thread:\(t.id)"
        case .project(let p): "project:\(p.id)"
        case .pr(let pr): "pr:\(pr.number)"
        }
    }

    var token: String {
        switch self {
        case .file(let path): "@\(path)"
        case .thread(let t): "@thread:\(t.id)"
        case .project(let p): "@project:\(FileMentions.slug(p.name))"
        case .pr(let pr): "#\(pr.number)"
        }
    }
}

/// `@` and `#` mentions in a message box: files, threads, projects (`@`) and
/// pull requests (`#`), picked with arrow keys, Return/Tab, or pointer.
@MainActor @Observable
final class FileMentions {
    enum Trigger: Character {
        case at = "@"
        case hash = "#"
    }

    let root: URL
    /// Every file in the folder, as paths inside it.
    @ObservationIgnored private let files: () -> [String]
    /// What to offer before anything is typed: the file in front first.
    @ObservationIgnored private let suggested: () -> [String]
    /// Then the files changed lately, before the folder's own.
    @ObservationIgnored private let recent: () -> [String]
    /// Lists the folder's files, when they haven't been yet.
    @ObservationIgnored private let load: () async -> Void
    /// Optional context providers for `@thread`, `@project`, and `#PR` mentions.
    @ObservationIgnored var threadsProvider: (() -> [MentionThread])?
    @ObservationIgnored var projectsProvider: (() -> [MentionProject])?
    @ObservationIgnored var prsProvider: ((String) async -> [PullRequest])?
    /// What opened the list (`@` or `#`).
    private(set) var trigger: Trigger = .at
    /// What is typed after the trigger, while the list is open.
    private(set) var query: String?
    /// File paths matching `@` (kept for existing callers and tests).
    private(set) var results: [String] = []
    /// Full typed candidates for `MentionList` (files, threads, projects, or PRs).
    private(set) var items: [MentionItem] = []
    /// The folder's files or PRs are still being fetched.
    private(set) var loading = false
    var selected = 0
    /// Where the trigger and query are in the box, for the pick to replace.
    @ObservationIgnored private var range = NSRange(location: NSNotFound, length: 0)
    @ObservationIgnored weak var textView: NSTextView?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var prTask: Task<Void, Never>?
    /// Remembered metadata for picked/seen `@thread`, `@project`, and explicitly picked `#PR` chips.
    @ObservationIgnored private var knownThreads: [String: MentionThread] = [:]
    @ObservationIgnored private var knownProjects: [String: MentionProject] = [:]
    @ObservationIgnored private var pickedPRs: [Int: PullRequest] = [:]

    static let shown = 8

    init(root: URL, files: @escaping () -> [String], suggested: @escaping () -> [String],
         recent: @escaping () -> [String] = { [] }, load: @escaping () async -> Void) {
        self.root = root
        self.files = files
        self.suggested = suggested
        self.recent = recent
        self.load = load
    }

    nonisolated static func slug(_ name: String) -> String {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: "-", options: .regularExpression)
            .filter { !$0.isWhitespace && $0 != "@" && $0 != "#" }
        return cleaned.isEmpty ? "project" : cleaned
    }

    /// There are candidates to pick: arrows, Return and Tab belong to the list.
    var isOpen: Bool { query != nil && !items.isEmpty }

    /// The list is over the box: candidates, loading state, or empty match note.
    var isShown: Bool { query != nil && (!items.isEmpty || loading || query?.isEmpty == false) }

    /// Lists the folder's files ahead of the first `@`, so they're ready.
    func prepare() {
        guard !loaded else { return }
        loaded = true
        loading = true
        Task { [weak self] in
            await self?.load()
            self?.loading = false
            self?.refresh()
        }
    }

    // MARK: - Typing

    /// Follows the box: open while the caret ends a word starting with `@` or `#`.
    func update(text: String, caret: Int) {
        let ns = text as NSString
        guard caret <= ns.length, caret == ns.length || Self.isSpace(ns.character(at: caret)) else { return dismiss() }
        var start = caret
        while start > 0, !Self.isSpace(ns.character(at: start - 1)) { start -= 1 }
        let word = ns.substring(with: NSRange(location: start, length: caret - start))

        if word.hasPrefix("#"), prsProvider != nil, !word.dropFirst().contains("#") {
            let typed = String(word.dropFirst())
            trigger = .hash
            range = NSRange(location: start, length: caret - start)
            if query != typed { selected = 0 }
            query = typed
            fetchPRs(typed)
            return
        }

        guard word.hasPrefix("@"), !word.dropFirst().contains("@") else { return dismiss() }
        let typed = String(word.dropFirst())
        // A chip already made isn't asked about again.
        if !typed.isEmpty, isFile(typed) || knownReference(for: "@" + typed) != nil { return dismiss() }
        trigger = .at
        prTask?.cancel()
        prepare()
        range = NSRange(location: start, length: caret - start)
        if query != typed { selected = 0 }
        query = typed
        refresh()
    }

    private func fetchPRs(_ typed: String) {
        prTask?.cancel()
        guard let prsProvider else { return }
        loading = true
        prTask = Task { [weak self] in
            let prs = await prsProvider(typed)
            guard !Task.isCancelled, let self, self.trigger == .hash, self.query == typed else { return }
            self.loading = false
            self.results = []
            self.items = prs.prefix(Self.shown).map { .pr($0) }
            self.selected = min(self.selected, max(self.items.count - 1, 0))
        }
    }

    private func refresh() {
        guard let query, trigger == .at else { return }
        let fileMatches: [String]
        if query.isEmpty {
            var seen = Set<String>()
            var offered: [String] = []
            for path in suggested() + recent() where offered.count < Self.shown {
                if seen.insert(path).inserted, isFile(path) { offered.append(path) }
            }
            if offered.count < Self.shown {
                let all = files()
                let top = all.filter { !$0.contains("/") }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
                for path in top + all where offered.count < Self.shown {
                    if seen.insert(path).inserted { offered.append(path) }
                }
            }
            fileMatches = offered
        } else {
            fileMatches = files()
                .compactMap { path in Fuzzy.score(query, path).map { (path, $0) } }
                .sorted { $0.1 > $1.1 }
                .prefix(Self.shown)
                .map(\.0)
        }
        results = fileMatches

        var combined: [MentionItem] = []
        let threadList = threadsProvider?() ?? []
        let projectList = projectsProvider?() ?? []
        for t in threadList { knownThreads[t.id] = t }
        for p in projectList { knownProjects[Self.slug(p.name)] = p }

        if query.isEmpty {
            combined.append(contentsOf: fileMatches.prefix(5).map { .file($0) })
            combined.append(contentsOf: threadList.prefix(2).map { .thread($0) })
            combined.append(contentsOf: projectList.prefix(2).map { .project($0) })
        } else {
            let lower = query.lowercased()
            let wantsThread = lower.hasPrefix("thread:") || lower == "thread"
            let wantsProject = lower.hasPrefix("project:") || lower == "project"
            let threadQuery = lower.hasPrefix("thread:") ? String(query.dropFirst("thread:".count)) : query
            let projectQuery = lower.hasPrefix("project:") ? String(query.dropFirst("project:".count)) : query

            let matchedThreads: [MentionThread] = threadList.compactMap { t in
                if wantsThread, threadQuery.isEmpty { return (t, 100) }
                let score = Fuzzy.score(threadQuery, t.name + " " + t.project)
                return score.map { (t, $0) }
            }.sorted { $0.1 > $1.1 }.prefix(wantsThread ? 6 : 3).map(\.0)

            let matchedProjects: [MentionProject] = projectList.compactMap { p in
                if wantsProject, projectQuery.isEmpty { return (p, 100) }
                let score = Fuzzy.score(projectQuery, p.name + " " + p.folder)
                return score.map { (p, $0) }
            }.sorted { $0.1 > $1.1 }.prefix(wantsProject ? 6 : 2).map(\.0)

            if wantsThread {
                combined.append(contentsOf: matchedThreads.map { .thread($0) })
            } else if wantsProject {
                combined.append(contentsOf: matchedProjects.map { .project($0) })
            } else {
                combined.append(contentsOf: fileMatches.prefix(5).map { .file($0) })
                combined.append(contentsOf: matchedThreads.map { .thread($0) })
                combined.append(contentsOf: matchedProjects.map { .project($0) })
            }
        }
        items = Array(combined.prefix(Self.shown + 2))
        selected = min(selected, max(items.count - 1, 0))
    }

    func move(_ step: Int) {
        guard !items.isEmpty else { return }
        selected = (selected + step + items.count) % items.count
    }

    /// Puts the picked candidate, or the highlighted one, in place of the trigger word.
    func choose(_ index: Int? = nil) {
        let index = index ?? selected
        guard let textView, items.indices.contains(index), range.location != NSNotFound,
              NSMaxRange(range) <= (textView.string as NSString).length else { return dismiss() }
        let replace = range
        let picked = items[index]
        switch picked {
        case .thread(let t): knownThreads[t.id] = t
        case .project(let p): knownProjects[Self.slug(p.name)] = p
        case .pr(let pr): pickedPRs[pr.number] = pr
        case .file: break
        }
        let token = picked.token
        dismiss()
        textView.insertText("\(token) ", replacementRange: replace)
    }

    func dismiss() {
        prTask?.cancel()
        guard query != nil || !results.isEmpty || !items.isEmpty else { return }
        query = nil
        results = []
        items = []
        loading = false
        selected = 0
        range = NSRange(location: NSNotFound, length: 0)
    }

    // MARK: - Chips

    /// Whether a path names something in the folder.
    func isFile(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path)
    }

    /// The `@path` words of a text that name files in the folder.
    func chips(in text: String) -> [(range: NSRange, path: String)] {
        let ns = text as NSString
        var found: [(NSRange, String)] = []
        for match in Self.word.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var range = match.range
            var path = ns.substring(with: match.range(at: 1))
            while !path.isEmpty, !isFile(path), let last = path.last, ".,;:!?)]}'\"".contains(last) {
                path.removeLast()
                range.length -= 1
            }
            if !path.isEmpty, isFile(path) { found.append((range, path)) }
        }
        return found
    }

    /// The `@thread:...`, `@project:...`, and known `#123` tokens in `text`.
    func referenceChips(in text: String) -> [(range: NSRange, kind: ReferenceChip.Kind, token: String, title: String)] {
        let ns = text as NSString
        var found: [(NSRange, ReferenceChip.Kind, String, String)] = []
        if text.contains("@") {
            for match in Self.word.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                var range = match.range
                var raw = ns.substring(with: range)
                while raw.count > 1, knownReference(for: raw) == nil, let last = raw.last, ".,;:!?)]}'\"".contains(last) {
                    raw.removeLast()
                    range.length -= 1
                }
                if let info = knownReference(for: raw) {
                    found.append((range, info.kind, raw, info.title))
                }
            }
        }
        if text.contains("#"), !pickedPRs.isEmpty {
            for match in Self.prWord.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                let raw = ns.substring(with: match.range)
                if let num = Int(ns.substring(with: match.range(at: 1))), let pr = pickedPRs[num] {
                    let short = pr.title.count > 28 ? String(pr.title.prefix(27)) + "…" : pr.title
                    found.append((match.range, .pr, raw, "#\(pr.number) \(short)"))
                }
            }
        }
        return found
    }

    private func knownReference(for token: String) -> (kind: ReferenceChip.Kind, title: String)? {
        if token.hasPrefix("@thread:") {
            let id = String(token.dropFirst("@thread:".count))
            if let t = knownThreads[id] ?? threadsProvider?().first(where: { $0.id == id }) {
                knownThreads[id] = t
                return (.thread, t.name)
            }
        } else if token.hasPrefix("@project:") {
            let key = String(token.dropFirst("@project:".count))
            if let p = knownProjects[key] ?? projectsProvider?().first(where: { Self.slug($0.name) == key }) {
                knownProjects[key] = p
                return (.project, p.name)
            }
        }
        return nil
    }

    private static let word = try! NSRegularExpression(pattern: #"(?<![^\s])@([^\s@]+)"#)
    private static let prWord = try! NSRegularExpression(pattern: #"(?<![^\s])#(\d+)\b"#)

    private static func isSpace(_ unit: unichar) -> Bool {
        guard let scalar = UnicodeScalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    // MARK: - Sending

    /// Expands `@file`, `@thread:...`, `@project:...`, and picked `#PR` tokens
    /// into readable inline text plus structured `MentionRef`s for daemon-side
    /// context expansion (thread transcript, project git/tree, PR details).
    func resolveWithReferences(_ text: String, folder: String?) -> (text: String, references: [MentionRef]) {
        let base = folder.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        var replacements: [(range: NSRange, value: String)] = []
        var references: [MentionRef] = []
        var seenKeys: Set<String> = []

        for chip in chips(in: text) {
            let absolute = root.appendingPathComponent(chip.path).standardizedFileURL.path
            var path = absolute
            if let base, absolute.hasPrefix(base + "/") { path = String(absolute.dropFirst(base.count + 1)) }
            replacements.append((chip.range, "@" + path))
        }
        for ref in referenceChips(in: text).sorted(by: { $0.range.location < $1.range.location }) {
            switch ref.kind {
            case .thread:
                let id = String(ref.token.dropFirst("@thread:".count))
                if let t = knownThreads[id] {
                    replacements.append((ref.range, "Thread \"\(t.name)\""))
                    if seenKeys.insert("thread:\(t.id)").inserted {
                        references.append(MentionRef(kind: "thread", id: t.id, name: t.name, path: t.cwd))
                    }
                }
            case .project:
                let key = String(ref.token.dropFirst("@project:".count))
                if let p = knownProjects[key] {
                    replacements.append((ref.range, "Project \"\(p.name)\""))
                    if seenKeys.insert("project:\(p.folder)").inserted {
                        references.append(MentionRef(kind: "project", name: p.name, path: p.folder))
                    }
                }
            case .pr:
                if let num = Int(ref.token.dropFirst()), let pr = pickedPRs[num] {
                    let summary = pr.title.isEmpty ? "PR #\(pr.number)" : "PR #\(pr.number) (\"\(pr.title)\")"
                    replacements.append((ref.range, summary))
                    if seenKeys.insert("pr:\(pr.number)").inserted {
                        references.append(MentionRef(
                            kind: "pr",
                            name: pr.title.isEmpty ? nil : pr.title,
                            number: pr.number,
                            branch: pr.branch,
                            url: pr.url
                        ))
                    }
                }
            }
        }
        var result = text as NSString
        for item in replacements.sorted(by: { $0.range.location > $1.range.location }) {
            result = result.replacingCharacters(in: item.range, with: item.value) as NSString
        }
        return (result as String, references)
    }

    /// Expands `@file`, `@thread:...`, `@project:...`, and picked `#PR` tokens
    /// into agent-readable text on send.
    func resolve(_ text: String, folder: String?) -> String {
        resolveWithReferences(text, folder: folder).text
    }
}

/// The candidates that match what follows `@` or `#`, over the message box.
struct MentionList: View {
    let mentions: FileMentions

    private var heading: String {
        if mentions.trigger == .hash { return "Pull requests" }
        return mentions.query?.isEmpty == false ? "Matches" : "Suggested"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(heading)
                .eyebrow(Palette.faint, classic: TextStyle.label)
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 3)
            ForEach(Array(mentions.items.enumerated()), id: \.element.id) { index, item in
                MentionItemRow(item: item, selected: index == mentions.selected)
                    .contentShape(Rectangle())
                    .onTapGesture { mentions.choose(index) }
                    .onHover { if $0 { mentions.selected = index } }
            }
            if mentions.items.isEmpty {
                HStack(spacing: 8) {
                    if mentions.loading {
                        ProgressView().controlSize(.mini)
                    }
                    Text(emptyMessage)
                        .font(Fonts.sans(13))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(height: 28)
            }
        }
        .padding(5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .edged(12, fill: Palette.surface, depth: 3)
        .classicShadow(color: .black.opacity(0.12), radius: 14, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(mentions.trigger == .hash ? "Pull requests to mention" : "Items to mention")
    }

    private var emptyMessage: String {
        if mentions.trigger == .hash {
            if mentions.loading { return "Loading pull requests…" }
            let q = mentions.query ?? ""
            return q.isEmpty ? "No pull requests found in this repository" : "No pull requests match “#\(q)”"
        }
        return mentions.loading ? "Loading files…" : "No matches for “\(mentions.query ?? "")”"
    }
}

private struct MentionItemRow: View {
    let item: MentionItem
    let selected: Bool

    var body: some View {
        HStack(spacing: 8) {
            switch item {
            case .file(let path):
                let folder = (path as NSString).deletingLastPathComponent
                FileTypeIcon(name: (path as NSString).lastPathComponent, size: 14)
                    .frame(width: 16)
                Text((path as NSString).lastPathComponent)
                    .font(Fonts.sans(13, selected ? .medium : .regular))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                if !folder.isEmpty {
                    Text(folder)
                        .font(Fonts.sans(11.5))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            case .thread(let thread):
                AgentMark(kind: thread.kind, size: 13)
                    .frame(width: 16)
                Text(thread.name)
                    .font(Fonts.sans(13, selected ? .medium : .regular))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text("Thread · \(thread.project)")
                    .font(Fonts.sans(11.5))
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
            case .project(let project):
                VectorIcon(glyph: .folder, size: 13)
                    .foregroundStyle(Palette.mention)
                    .frame(width: 16)
                Text(project.name)
                    .font(Fonts.sans(13, selected ? .medium : .regular))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                Text("Project")
                    .font(Fonts.sans(11.5))
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
            case .pr(let pr):
                let glyph: VectorGlyph = pr.state == "MERGED" ? .gitMerge : pr.state == "CLOSED" ? .gitPullRequestClosed : .gitPullRequest
                VectorIcon(glyph: glyph, size: 13.5)
                    .foregroundStyle(pr.state == "OPEN" ? Palette.ok : pr.state == "MERGED" ? Palette.skillTag : Palette.muted)
                    .frame(width: 16)
                Text("#\(pr.number)")
                    .font(Fonts.mono(12, .medium))
                    .foregroundStyle(Palette.muted)
                Text(pr.title)
                    .font(Fonts.sans(13, selected ? .medium : .regular))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let branch = pr.branch, !branch.isEmpty {
                    Text(branch)
                        .font(Fonts.mono(10.5))
                        .foregroundStyle(Palette.faint)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            Spacer(minLength: 0)
            if selected {
                VectorIcon(glyph: .returnKey, size: 11)
                    .foregroundStyle(Palette.faint)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
        .background(selected ? AskInk.chip : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

extension FileMentions {
    /// For an agent's thread where no editor is open around it: the files of
    /// its folder, listed as the editor lists them, and before anything is
    /// typed, the files changed since the last commit.
    static func folder(_ path: String) -> FileMentions {
        let root = URL(fileURLWithPath: path)
        let index = FolderIndex(root: root)
        return FileMentions(root: root, files: { index.files }, suggested: { index.changed }, recent: { index.recent },
                            load: { await index.load() })
    }
}

/// A folder's files, for `@` in a thread outside an editor.
@MainActor
final class FolderIndex {
    let root: URL
    private(set) var files: [String] = []
    private(set) var changed: [String] = []
    /// The files the last commits changed, newest first.
    private(set) var recent: [String] = []

    init(root: URL) {
        self.root = root
    }

    func load() async {
        let root = self.root
        if let listed = await Git.run(["ls-files", "-co", "--exclude-standard", "-z"], in: root) {
            let changedRaw = await Git.run(["ls-files", "-mo", "--exclude-standard", "-z"], in: root)
            let recentRaw = await Git.run(["log", "-n", "20", "--no-merges", "--name-only", "--format=", "--relative"], in: root)
            let parsed = await Task.detached(priority: .utility) { () -> ([String], [String], [String]) in
                let files = listed.split(separator: "\0").map(String.init)
                let changed = changedRaw?.split(separator: "\0").map(String.init) ?? []
                var seen = Set<String>()
                let recent = (recentRaw ?? "").split(separator: "\n").map(String.init).filter { seen.insert($0).inserted }
                return (files, changed, recent)
            }.value
            guard !Task.isCancelled else { return }
            files = parsed.0
            changed = parsed.1
            recent = parsed.2
        } else {
            let walked = await Task.detached(priority: .utility) { EditorStore.walk(root) }.value
            guard !Task.isCancelled else { return }
            files = walked
        }
    }
}
