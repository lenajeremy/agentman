import Foundation
import Observation

/// A review comment queued on a specific file and line range to batch-send to
/// the agent ("Add to review") instead of interrupting immediately.
struct QueuedReviewNote: Identifiable, Hashable, Sendable {
    var id = UUID().uuidString
    var path: String
    var startLine: Int
    var endLine: Int
    var snippet: String?
    var text: String

    var shortFile: String { (path as NSString).lastPathComponent }

    var lineLabel: String {
        if startLine <= 0 { return shortFile }
        if endLine > startLine { return "\(shortFile):\(startLine)–\(endLine)" }
        return "\(shortFile):\(startLine)"
    }

    /// Formats a list of queued notes into a clear, actionable prompt for the agent.
    static func composePrompt(_ notes: [QueuedReviewNote]) -> String {
        guard !notes.isEmpty else { return "" }
        if notes.count == 1, let note = notes.first {
            let loc = note.startLine > 0
                ? (note.endLine > note.startLine ? "\(note.path):\(note.startLine)-\(note.endLine)" : "\(note.path):\(note.startLine)")
                : note.path
            return "Regarding `\(loc)`:\n\(note.text)"
        }
        var lines = ["Please address these review notes:"]
        for (i, note) in notes.enumerated() {
            let loc = note.startLine > 0
                ? (note.endLine > note.startLine ? "\(note.path):\(note.startLine)-\(note.endLine)" : "\(note.path):\(note.startLine)")
                : note.path
            lines.append("\(i + 1). `\(loc)`: \(note.text)")
        }
        return lines.joined(separator: "\n")
    }
}

/// The currently spotlighted link jump target inside Guided Review.
struct ActiveReviewLink: Equatable, Hashable, Sendable {
    var chapterID: String
    var link: ReviewLink
}

/// What a task has done to its folder, as git sees it: the branch, the
/// files changed (and how many lines), the Guided Review walkthrough,
/// reviewed-file tracking, queued review notes, and git runs.
@MainActor @Observable
final class TaskWork {
    private(set) var git: GitState?
    private(set) var changes: [WorkspaceChange] = []
    /// Files left out of the list because they hold secrets.
    private(set) var hidden = 0
    /// All changes on the current branch vs its base branch (committed + uncommitted).
    private(set) var branchChanges: [WorkspaceChange] = []
    private(set) var branchHidden = 0
    private(set) var branchBase: String?
    private(set) var branchLoaded = false
    private(set) var loaded = false
    /// The working directory the current snapshot was read from.
    private(set) var cwd: String?
    /// What git is doing, while a run of steps goes.
    private(set) var running: String?
    /// What the last run came to.
    var outcome: GitOutcome?
    /// Goes up to read again, after git did something.
    private(set) var reread = 0

    // MARK: - Guided Review state (shared across Expanded and Docked panels)

    private(set) var guide: ReviewGuide?
    private(set) var guideScope: DiffScope = .uncommitted
    private(set) var guideLoading = false
    private(set) var guideError: String?
    private(set) var guideSignature = ""
    /// Paths the reviewer has checked off as reviewed (folded to 1-line strips).
    var reviewedFiles: Set<String> = []
    /// Queued inline review notes waiting to be batch-sent to the agent.
    var reviewNotes: [QueuedReviewNote] = []
    /// Whether secondary groups are shown in Guide view (off by default, toggled from count popover).
    var showTests = false
    var showGenerated = false
    /// When true, whitespace and blank-line formatting churn is stripped from diffs.
    var hideFormatting = true
    /// Toggles the task-bar badge between code-only (≈) and total counts.
    var showTotalCounts = false
    /// When true in Diff view, narrows files and hunks to only those with review notes or watch-outs.
    var diffCommentsOnly = false
    /// Active spotlighted link jump target.
    var activeLink: ActiveReviewLink?

    var added: Int { changes.reduce(0) { $0 + ($1.added ?? 0) } }
    var removed: Int { changes.reduce(0) { $0 + ($1.removed ?? 0) } }

    func implementationCounts(for scope: DiffScope = .uncommitted) -> (files: Int, added: Int, removed: Int) {
        let impl = changes(for: scope).filter { $0.resolvedCategory == .code }
        return (
            impl.count,
            impl.reduce(0) { $0 + ($1.added ?? 0) },
            impl.reduce(0) { $0 + ($1.removed ?? 0) }
        )
    }

    func hasNonImplementation(for scope: DiffScope = .uncommitted) -> Bool {
        changes(for: scope).contains { $0.resolvedCategory != .code }
    }

    /// Returns the meaningful (code-only, `approximate: true`) counts by default
    /// when tests or generated files are present, or total counts when toggled.
    func headerDisplayCounts(for scope: DiffScope = .uncommitted) -> (added: Int, removed: Int, approximate: Bool) {
        let list = changes(for: scope)
        let impl = implementationCounts(for: scope)
        if !showTotalCounts && impl.files > 0 && impl.files < list.count {
            return (impl.added, impl.removed, true)
        }
        return (
            list.reduce(0) { $0 + ($1.added ?? 0) },
            list.reduce(0) { $0 + ($1.removed ?? 0) },
            false
        )
    }

    func isChapterReviewed(_ chapter: ReviewChapter) -> Bool {
        !chapter.files.isEmpty && chapter.files.allSatisfy { reviewedFiles.contains($0) }
    }

    func toggleChapterReviewed(_ chapter: ReviewChapter) {
        if isChapterReviewed(chapter) {
            for path in chapter.files { reviewedFiles.remove(path) }
        } else {
            for path in chapter.files { reviewedFiles.insert(path) }
        }
    }

    /// The git state with the changes as last listed, which are read more
    /// often than the branch.
    var state: GitState? {
        guard var git else { return nil }
        git.changes = changes.count + hidden
        return git
    }

    /// Whether the session is on a branch that has a base branch to diff against.
    var canShowBranch: Bool {
        guard let state = git, let branch = state.branch else { return false }
        if let base = state.defaultBranch, !base.isEmpty {
            return branch != base || state.ahead > 0
        }
        return state.ahead > 0
    }

    func changes(for scope: DiffScope) -> [WorkspaceChange] {
        scope == .branch ? branchChanges : changes
    }

    func hiddenCount(for scope: DiffScope) -> Int {
        scope == .branch ? branchHidden : hidden
    }

    func toggleReviewed(_ path: String) {
        if reviewedFiles.contains(path) {
            reviewedFiles.remove(path)
        } else {
            reviewedFiles.insert(path)
        }
    }

    func addNote(path: String, startLine: Int, endLine: Int, snippet: String? = nil, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        reviewNotes.append(QueuedReviewNote(path: path, startLine: startLine, endLine: endLine, snippet: snippet, text: trimmed))
    }

    func clearNotes() {
        reviewNotes.removeAll()
    }

    func notes(for path: String) -> [QueuedReviewNote] {
        reviewNotes.filter { $0.path == path }
    }

    /// Lightweight fingerprint of the current change list for a scope so the
    /// guide only reloads when the underlying changes actually shift.
    func changeSignature(for scope: DiffScope) -> String {
        let list = changes(for: scope)
        let parts = list.map { "\($0.path)|\($0.status)|\($0.added ?? 0)|\($0.removed ?? 0)" }
        return "\(cwd ?? "")#\(scope.rawValue)#" + parts.joined(separator: ";")
    }

    func read(_ store: AgentsStore, session: String, cwd: String? = nil, includeBranch: Bool = false) async {
        if let cwd, self.cwd != nil, self.cwd != cwd {
            // The agent moved to a different working directory (e.g. a worktree):
            // drop stale state immediately so old diffs never flash for the new folder.
            git = nil
            changes = []
            hidden = 0
            branchChanges = []
            branchHidden = 0
            branchBase = nil
            branchLoaded = false
            loaded = false
            outcome = nil
            guide = nil
            guideSignature = ""
            guideError = nil
            reviewedFiles = []
            reviewNotes = []
            activeLink = nil
        }
        if let cwd, self.cwd != cwd { self.cwd = cwd }
        let state = try? await store.git(.gitStatus, session: session)
        if state != git { git = state }
        let listed = try? await store.workspace(.listChanges, session: session)
        let nextChanges = listed?.changes ?? []
        if nextChanges != changes { changes = nextChanges }
        let nextHidden = listed?.hidden ?? 0
        if nextHidden != hidden { hidden = nextHidden }
        if !loaded { loaded = true }
        if includeBranch {
            await readBranch(store, session: session)
        }
    }

    func readBranch(_ store: AgentsStore, session: String) async {
        let listed = try? await store.workspace(.listChanges, session: session, scope: .branch)
        let nextChanges = listed?.changes ?? []
        if nextChanges != branchChanges { branchChanges = nextChanges }
        let nextHidden = listed?.hidden ?? 0
        if nextHidden != branchHidden { branchHidden = nextHidden }
        let nextBase = listed?.baseBranch ?? git?.defaultBranch
        if nextBase != branchBase { branchBase = nextBase }
        if !branchLoaded { branchLoaded = true }
    }

    /// Clears any in-flight loading indicator when the agent resumes working
    /// or switches away from the Review tab.
    func cancelGuideLoading() {
        if guideLoading { guideLoading = false }
    }

    /// Fetches or refreshes the Guided Review walkthrough for `scope` when
    /// changes have shifted (or when `force` is true).
    func readGuide(_ store: AgentsStore, session: String, scope: DiffScope, force: Bool = false) async {
        let sig = changeSignature(for: scope)
        let list = changes(for: scope)
        if list.isEmpty {
            guide = nil
            guideSignature = sig
            guideError = nil
            guideLoading = false
            return
        }
        if !force, guide != nil, guideScope == scope, guideSignature == sig {
            return
        }
        guideLoading = true
        guideError = nil
        guideScope = scope
        defer { guideLoading = false }
        do {
            let result = try await store.reviewGuide(session: session, scope: scope, force: force)
            guard !Task.isCancelled else { return }
            guide = result
            guideSignature = sig
            // Keep reviewed files restricted to files still in the change list.
            let validPaths = Set(list.map(\.path))
            reviewedFiles = reviewedFiles.intersection(validPaths)
        } catch {
            guard !Task.isCancelled else { return }
            // Fall back to a local deterministic grouping so the panel stays usable
            // even against an older daemon.
            guide = Self.localFallbackGuide(changes: list, scope: scope, baseBranch: branchBase, note: error.localizedDescription)
            guideSignature = sig
            guideError = error.localizedDescription
        }
    }

    /// Triggers an immediate re-read of changes + git status (e.g. after undo hunk/file).
    func bumpReread() {
        reread += 1
        guideSignature = ""
    }

    /// Takes the steps in order, saying which it is on, then reads again.
    func run(_ steps: [GitStep], store: AgentsStore, session: String) {
        guard running == nil else { return }
        outcome = nil
        Task {
            outcome = await store.run(steps, session: session) { running = $0 }
            running = nil
            reread += 1
            guideSignature = ""
        }
    }

    /// Builds a clean deterministic guide locally when the daemon cannot supply one.
    static func localFallbackGuide(changes: [WorkspaceChange], scope: DiffScope, baseBranch: String?, note: String? = nil) -> ReviewGuide {
        var code: [WorkspaceChange] = []
        var tests: [WorkspaceChange] = []
        var gen: [WorkspaceChange] = []
        for ch in changes {
            switch ch.resolvedCategory {
            case .code: code.append(ch)
            case .tests: tests.append(ch)
            case .generated: gen.append(ch)
            }
        }
        let primary = !code.isEmpty ? code : changes
        var grouped: [String: [WorkspaceChange]] = [:]
        var order: [String] = []
        for ch in primary {
            let dir = (ch.path as NSString).deletingLastPathComponent
            let key = dir.isEmpty ? "Root files" : dir
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(ch)
        }
        order.sort()
        let chapters: [ReviewChapter] = order.enumerated().map { idx, dir in
            let items = grouped[dir] ?? []
            let names = items.map { ($0.path as NSString).lastPathComponent }
            let summary: String
            switch names.count {
            case 1: summary = "Updates \(names[0]) (+\(items[0].added ?? 0) −\(items[0].removed ?? 0))."
            case 2: summary = "Updates \(names[0]) and \(names[1])."
            default: summary = "Updates \(names[0]), \(names[1]), and \(names.count - 2) more files."
            }
            let links = items.prefix(2).map { item in
                ReviewLink(text: (item.path as NSString).lastPathComponent, path: item.path, startLine: 1, endLine: nil, highlight: nil)
            }
            return ReviewChapter(
                id: "ch-\(idx + 1)",
                index: idx + 1,
                role: idx == 0 ? "core" : "consequence",
                title: dir == "Root files" ? "Root files" : "Changes in \(dir)",
                summary: summary,
                links: links,
                files: items.map(\.path)
            )
        }
        let headline: String = if code.count == 1, let first = code.first {
            "Changes to \((first.path as NSString).lastPathComponent)"
        } else if code.count > 1 {
            "Changes across \(code.count) code files"
        } else {
            "Changes across \(changes.count) files"
        }
        return ReviewGuide(
            headline: headline,
            intent: nil,
            summary: nil,
            chapters: chapters,
            scope: scope.rawValue,
            baseBranch: baseBranch,
            diffHash: "local",
            generatedAt: Int64(Date().timeIntervalSince1970 * 1000),
            source: "fallback",
            note: note,
            codeFiles: code.count,
            testFiles: tests.count,
            generatedFiles: gen.count,
            codeAdded: code.reduce(0) { $0 + ($1.added ?? 0) },
            codeRemoved: code.reduce(0) { $0 + ($1.removed ?? 0) },
            testAdded: tests.reduce(0) { $0 + ($1.added ?? 0) },
            testRemoved: tests.reduce(0) { $0 + ($1.removed ?? 0) },
            genAdded: gen.reduce(0) { $0 + ($1.added ?? 0) },
            genRemoved: gen.reduce(0) { $0 + ($1.removed ?? 0) }
        )
    }

    /// For pictures and tests: what a read would have found.
    func show(git: GitState?, changes: [WorkspaceChange], guide: ReviewGuide? = nil, notes: [QueuedReviewNote] = [], reviewed: Set<String> = []) {
        self.git = git
        self.changes = changes
        self.guide = guide
        self.guideSignature = changeSignature(for: .uncommitted)
        self.reviewNotes = notes
        self.reviewedFiles = reviewed
        loaded = true
    }
}
