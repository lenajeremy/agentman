import AppKit
import Observation
import SwiftUI

/// Which Review tab surface is active: Guided walkthrough or raw grouped Diff.
enum ReviewTabMode: String, CaseIterable, Hashable, Sendable {
    case guide
    case diff
}

// MARK: - Language Color Dot (matching Glassine 6×6 / 7×7 rounded-2 indicators)

enum ReviewFileDot {
    static func color(for path: String) -> Color {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "go": return Color(light: 0x00ADD8, dark: 0x2AC5EB)
        case "swift": return Color(light: 0xF05138, dark: 0xFF6B52)
        case "ts", "tsx": return Color(light: 0x3178C6, dark: 0x5B9CE6)
        case "js", "jsx", "mjs", "cjs": return Color(light: 0xD9A71C, dark: 0xF0C240)
        case "py": return Color(light: 0x3572A5, dark: 0x5E9ED4)
        case "rs": return Color(light: 0xDEA584, dark: 0xEAB99C)
        case "rb": return Color(light: 0xCC342D, dark: 0xE85852)
        case "kt", "kts": return Color(light: 0x7F52FF, dark: 0xA07DFF)
        case "css", "scss": return Color(light: 0x563D7C, dark: 0x8F72BA)
        case "html": return Color(light: 0xE34C26, dark: 0xF5704E)
        case "md": return Color(light: 0x5C85B8, dark: 0x80A8DB)
        default: return Color(light: 0x96908A, dark: 0x78716A)
        }
    }

    static func dot(_ path: String, size: CGFloat = 7, dimmed: Bool = false) -> some View {
        RoundedRectangle(cornerRadius: 2, style: .continuous)
            .fill(color(for: path).opacity(dimmed ? 0.58 : 1.0))
            .frame(width: size, height: size)
    }
}

/// Exact palette tokens matching the finalized Glassine Review screens in Light
/// and tuned dark counterparts for Dark mode.
enum GuideInk {
    static let canvas = Color(light: 0xFFFFFF, dark: 0x0D0D0D)
    static let strip = Color(light: 0xFAF9F7, dark: 0x141311)
    static let foldBg = Color(light: 0xFCFBFA, dark: 0x100F0E)
    static let hairline = Color(light: 0xEFECE8, dark: 0x242220)
    static let foldLine = Color(light: 0xF2EFEA, dark: 0x1E1C1A)
    static let cardEdge = Color(light: 0xE6E1DB, dark: 0x2B2825)
    static let buttonEdge = Color(light: 0xDCD6CE, dark: 0x3A3632)
    static let activePill = Color(light: 0xF5F2EE, dark: 0x1E1C19)
    static let chipBg = Color(light: 0xF2EFEA, dark: 0x1C1A18)
    static let segmentTrack = Color(light: 0xEFECE8, dark: 0x201E1C)
    static let checkboxEdge = Color(light: 0xC8C1B8, dark: 0x524D47)
    static let ink = Color(light: 0x141210, dark: 0xF2F0ED)
    static let body = Color(light: 0x524E4A, dark: 0xC4BFB9)
    static let secondary = Color(light: 0x3C3835, dark: 0xD8D4CE)
    static let muted = Color(light: 0x78716A, dark: 0x9A938C)
    static let faint = Color(light: 0x96908A, dark: 0x75706A)
    static let lineNum = Color(light: 0xC4BDB4, dark: 0x5A5550)
    static let lineNumAdd = Color(light: 0x72B890, dark: 0x4E946C)
    static let lineNumRem = Color(light: 0xD89898, dark: 0xA86062)
    static let green = Color(light: 0x12A66A, dark: 0x2BC784)
    static let greenText = Color(light: 0x0E8A57, dark: 0x33D18E)
    static let greenMuted = Color(light: 0x82BE9D, dark: 0x4E8E6A)
    static let red = Color(light: 0xD64545, dark: 0xF06666)
    static let redMuted = Color(light: 0xDC9C9C, dark: 0x9E5A5C)
    static let orange = Color(light: 0xFF5F1F, dark: 0xFF753B)
    static let orangeText = Color(light: 0xC2451A, dark: 0xFF9868)
    static let orangePillBg = Color(light: 0xFFF2EB, dark: 0x2F1B12)
    static let orangePillEdge = Color(light: 0xFFD4BA, dark: 0x5C321C)
    static let spotlightBg = Color(light: 0xFFF9F2, dark: 0x1F1610)
    static let spotlightLine = Color(light: 0xF4E2D0, dark: 0x3E291C)
    static let askLineBg = Color(light: 0xFFF4E8, dark: 0x2A1C12)
    static let queuedFooterBg = Color(light: 0xFFF9F3, dark: 0x1F1610)
    static let queuedCardBg = Color(light: 0xFFFBF7, dark: 0x1C1510)
    static let queuedCardEdge = Color(light: 0xF0D9C5, dark: 0x4A301F)
    static let diffAddBg = Color(light: 0xECF9F1, dark: 0x12261B)
    static let diffAddSpotlightBg = Color(light: 0xEAF7EE, dark: 0x142A1E)
    static let diffRemoveBg = Color(light: 0xFEF0F0, dark: 0x2A1416)
    static let diffAddWordBg = Color(light: 0xC2ECD2, dark: 0x1F5134)
    static let diffAddWordInk = Color(light: 0x0F4A2D, dark: 0xB8F0CE)
    static let diffRemoveWordBg = Color(light: 0xF8C9CB, dark: 0x5C2427)
    static let diffRemoveWordInk = Color(light: 0x5E2424, dark: 0xFFC8CA)
    static let tokenHighlightBg = Color(light: 0xFFE1C6, dark: 0x5A2E14)
    static let tokenHighlightInk = Color(light: 0x9E380B, dark: 0xFFB085)
    static let frameEdge = Color(light: 0x3A332E, dark: 0x524A44)
    static let linkUnderlineWarm = Color(light: 0xD99B72, dark: 0xC97D52)
    static let linkUnderlineNeutral = Color(light: 0xD2CAC0, dark: 0x6A645E)
    static let activeLinkWash = Color(light: 0xFFF1E3, dark: 0x351F14)
}

// MARK: - Shared Non-Observable Diff Cache for Guided Review
// Plain reference cache (NOT @Observable) so loading or expanding one file
// never invalidates or redraws unrelated diff cards on screen.

@MainActor
final class GuidedDiffCache {
    struct LoadedDiff: Sendable {
        var raw: String
        var items: [DiffLayout.Item]
        var split: [DiffLayout.SplitItem]
        var hunks: [DiffHunk]
        var digits: Int
        var truncated: Bool
        var styled: [String: AttributedString]
    }

    enum LoadOutcome: Sendable {
        case loaded(LoadedDiff)
        case failed(String)
    }

    private(set) var diffs: [String: LoadedDiff] = [:]
    private(set) var errors: [String: String] = [:]
    var splitFiles: Set<String> = []
    private var inFlight: [String: Task<LoadOutcome, Never>] = [:]
    private var expandedFolds: [String: Set<Int>] = [:]
    private var fullFiles: [String: [String]] = [:]
    private var cacheTag = ""
    private var isSeeded = false

    func resetIfNeeded(tag: String) {
        guard !isSeeded, cacheTag != tag else { return }
        cacheTag = tag
        for task in inFlight.values { task.cancel() }
        inFlight = [:]
        diffs = [:]
        errors = [:]
        expandedFolds = [:]
        fullFiles = [:]
    }

    func invalidate(_ path: String) {
        inFlight[path]?.cancel()
        inFlight.removeValue(forKey: path)
        diffs.removeValue(forKey: path)
        errors.removeValue(forKey: path)
        expandedFolds.removeValue(forKey: path)
        fullFiles.removeValue(forKey: path)
    }

    @discardableResult
    func load(path: String, store: AgentsStore, session: String, scope: DiffScope) async -> LoadOutcome {
        if let existing = diffs[path] {
            return .loaded(existing)
        }
        if let existingTask = inFlight[path] {
            return await existingTask.value
        }
        let tag = cacheTag
        let task = Task<LoadOutcome, Never> { @MainActor in
            do {
                let result = try await store.workspace(.fileDiff, session: session, path: path, scope: scope)
                guard self.cacheTag == tag, !Task.isCancelled else {
                    return .failed("Cancelled")
                }
                let raw = result.diff ?? ""
                let built = await Self.build(path: path, raw: raw, truncated: result.truncated == true, expanded: [], fileLines: nil)
                guard self.cacheTag == tag, !Task.isCancelled else {
                    return .failed("Cancelled")
                }
                self.diffs[path] = built
                self.errors.removeValue(forKey: path)
                return .loaded(built)
            } catch {
                if self.cacheTag == tag, !Task.isCancelled {
                    self.errors[path] = error.localizedDescription
                }
                return .failed(error.localizedDescription)
            }
        }
        inFlight[path] = task
        let outcome = await task.value
        if inFlight[path] == task {
            inFlight.removeValue(forKey: path)
        }
        return outcome
    }

    @discardableResult
    func expandFold(_ fold: DiffLayout.Fold, in path: String, store: AgentsStore, session: String) async -> LoadedDiff? {
        if fullFiles[path] == nil {
            guard let read = try? await store.workspace(.readFile, session: session, path: path),
                  let text = read.text else { return nil }
            fullFiles[path] = text.components(separatedBy: "\n")
        }
        expandedFolds[path, default: []].insert(fold.id)
        if let existing = diffs[path] {
            let built = await Self.build(
                path: path,
                raw: existing.raw,
                truncated: existing.truncated,
                expanded: expandedFolds[path] ?? [],
                fileLines: fullFiles[path]
            )
            diffs[path] = built
            return built
        }
        return nil
    }

    @discardableResult
    func expandAllFolds(in path: String, store: AgentsStore, session: String) async -> LoadedDiff? {
        guard let existing = diffs[path] else { return nil }
        let foldIDs = existing.items.compactMap { item -> Int? in
            if case .fold(let fold) = item { return fold.id }
            return nil
        }
        guard !foldIDs.isEmpty else { return existing }
        if fullFiles[path] == nil {
            guard let read = try? await store.workspace(.readFile, session: session, path: path),
                  let text = read.text else { return nil }
            fullFiles[path] = text.components(separatedBy: "\n")
        }
        expandedFolds[path, default: []].formUnion(foldIDs)
        let built = await Self.build(
            path: path,
            raw: existing.raw,
            truncated: existing.truncated,
            expanded: expandedFolds[path] ?? [],
            fileLines: fullFiles[path]
        )
        diffs[path] = built
        return built
    }

    /// Fast O(n) highlight overlay on an already syntax-highlighted AttributedString
    /// without re-running regex syntax highlighting on the main thread.
    static func highlightToken(_ token: String, in base: AttributedString) -> AttributedString {
        guard !token.isEmpty, let range = base.range(of: token, options: .caseInsensitive) else {
            return base
        }
        var copy = base
        copy[range].backgroundColor = GuideInk.tokenHighlightBg
        copy[range].foregroundColor = GuideInk.tokenHighlightInk
        return copy
    }

    func seed(_ rawByPath: [String: String]) {
        isSeeded = true
        for (path, raw) in rawByPath {
            diffs[path] = Self.buildSync(path: path, raw: raw, truncated: false, expanded: [], fileLines: nil)
        }
    }

    nonisolated static func build(path: String, raw: String, truncated: Bool, expanded: Set<Int>, fileLines: [String]?) async -> LoadedDiff {
        await Task.detached(priority: .userInitiated) {
            buildSync(path: path, raw: raw, truncated: truncated, expanded: expanded, fileLines: fileLines)
        }.value
    }

    nonisolated static func buildSync(path: String, raw: String, truncated: Bool, expanded: Set<Int>, fileLines: [String]?) -> LoadedDiff {
        let rows = DiffRow.parse(raw)
        let items = DiffLayout.items(rows, expanded: expanded, file: fileLines)
        let split = DiffLayout.split(items)
        let hunks = DiffHunk.parse(raw)
        let language = CodeHighlighter.language(for: path)
        var styled: [String: AttributedString] = [:]
        styled.reserveCapacity(items.count)
        for item in items {
            if case .line(let line) = item {
                styled[line.key] = Self.styleLine(line, language: language)
            }
        }
        return LoadedDiff(
            raw: raw,
            items: items,
            split: split,
            hunks: hunks,
            digits: DiffLayout.digits(rows),
            truncated: truncated,
            styled: styled
        )
    }

    nonisolated static func styleLine(_ line: DiffLayout.Line, language: CodeHighlighter.Language?, spotlight: String? = nil) -> AttributedString {
        let source = line.row.text.isEmpty ? " " : line.row.text
        let indent = source.prefix { $0 == " " || $0 == "\t" }
        let shown = String(indent.flatMap { $0 == "\t" ? Array(repeating: Character("\u{00A0}"), count: 4) : [Character("\u{00A0}")] })
        let raw = shown + source.dropFirst(indent.count)
        let shift = shown.utf16.count - indent.utf16.count
        var string = AttributedString(raw)
        string.foregroundColor = GuideInk.ink
        let length = (raw as NSString).length
        if let language, length <= 1500 {
            for (range, token) in CodeHighlighter.tokens(in: raw, language: language) {
                if let found = Range(range, in: string) {
                    string[found].foregroundColor = tokenColor(token)
                }
            }
        }
        for changed in line.changed {
            let start = changed.lowerBound < indent.utf16.count ? changed.lowerBound : changed.lowerBound + shift
            guard start >= 0, start + changed.count <= length else { continue }
            if let found = Range(NSRange(location: start, length: changed.count), in: string) {
                string[found].backgroundColor = line.row.kind == .add ? GuideInk.diffAddWordBg : GuideInk.diffRemoveWordBg
                string[found].foregroundColor = line.row.kind == .add ? GuideInk.diffAddWordInk : GuideInk.diffRemoveWordInk
            }
        }
        if let token = spotlight, !token.isEmpty,
           let range = string.range(of: token, options: .caseInsensitive) {
            string[range].backgroundColor = GuideInk.tokenHighlightBg
            string[range].foregroundColor = GuideInk.tokenHighlightInk
        }
        return string
    }

    private nonisolated static func tokenColor(_ token: CodeHighlighter.Token) -> Color {
        switch token {
        case .comment: Palette.codeComment
        case .string: Palette.codeString
        case .number: Palette.codeNumber
        case .keyword: Palette.codeKeyword
        case .type: Palette.codeType
        }
    }
}

// MARK: - Reusable Review Controls (1-to-1 with Glassine)

/// Segmented `Guide | Diff` pill toggle (`#EFECE8` track, `#FFFFFF` active pill).
struct ReviewModeToggle: View {
    @Binding var mode: ReviewTabMode
    var compact = false

    var body: some View {
        HStack(spacing: 0) {
            pill("Guide", .guide)
            pill("Diff", .diff)
        }
        .padding(2)
        .background(GuideInk.segmentTrack, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func pill(_ title: String, _ target: ReviewTabMode) -> some View {
        let active = mode == target
        return Button { mode = target } label: {
            Text(title)
                .font(Fonts.sans(compact ? 11.5 : 12, active ? .semibold : .regular))
                .foregroundStyle(active ? GuideInk.ink : GuideInk.muted)
                .padding(.horizontal, compact ? 9 : 10)
                .frame(height: compact ? 21 : 22)
                .background {
                    if active {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(GuideInk.canvas)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Top-bar `✓ 6 hidden ⌄` control that opens the `276px` Line Count Breakdown
/// popover (State 2: `≈ +142 −46 · 6 hidden ⌄` framed pill when open).
struct LineCountBreakdownMenu: View {
    let changes: [WorkspaceChange]
    @Bindable var work: TaskWork
    @State private var open = false

    private var stats: (code: [WorkspaceChange], tests: [WorkspaceChange], gen: [WorkspaceChange]) {
        var code: [WorkspaceChange] = [], tests: [WorkspaceChange] = [], gen: [WorkspaceChange] = []
        for ch in changes {
            switch ch.resolvedCategory {
            case .code: code.append(ch)
            case .tests: tests.append(ch)
            case .generated: gen.append(ch)
            }
        }
        return (code, tests, gen)
    }

    private func sum(_ list: [WorkspaceChange]) -> (added: Int, removed: Int) {
        (list.reduce(0) { $0 + ($1.added ?? 0) }, list.reduce(0) { $0 + ($1.removed ?? 0) })
    }

    var body: some View {
        let s = stats
        let codeSum = sum(s.code)
        let testSum = sum(s.tests)
        let genSum = sum(s.gen)
        let totalSum = sum(changes)
        let hiddenCount = (work.showTests ? 0 : s.tests.count) + (work.showGenerated ? 0 : s.gen.count)

        DropMenu(open: $open, edge: .trailing, width: 276) {
            Group {
                if open {
                    HStack(spacing: 5) {
                        Text("≈").font(Fonts.mono(12, .bold)).foregroundStyle(GuideInk.orange)
                        Text("+\(codeSum.added)").font(Fonts.mono(12)).foregroundStyle(GuideInk.green)
                        Text("−\(codeSum.removed)").font(Fonts.mono(12)).foregroundStyle(GuideInk.red)
                        if hiddenCount > 0 {
                            Text("· \(hiddenCount) hidden ⌄").font(Fonts.sans(12, .medium)).foregroundStyle(GuideInk.muted)
                        }
                    }
                    .padding(.horizontal, 9)
                    .frame(height: 26)
                    .background(Color(light: 0xFFF3E3, dark: 0x2B1D13), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(GuideInk.frameEdge, lineWidth: 1.5)
                    }
                } else {
                    HStack(spacing: 5) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(GuideInk.green)
                        Text(hiddenCount > 0 ? "\(hiddenCount) hidden ⌄" : "All files ⌄")
                            .font(Fonts.sans(12))
                            .foregroundStyle(GuideInk.muted)
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 26)
                    .contentShape(Rectangle())
                }
            }
        } header: {
            EmptyView()
        } content: {
            VStack(spacing: 6) {
                breakdownRow(title: "Code (\(s.code.count))", added: codeSum.added, removed: codeSum.removed, checked: true, locked: true) {}
                if !s.tests.isEmpty {
                    breakdownRow(title: "Tests (\(s.tests.count))", added: testSum.added, removed: testSum.removed, checked: work.showTests, locked: false) {
                        work.showTests.toggle()
                    }
                }
                if !s.gen.isEmpty {
                    breakdownRow(title: "Generated (\(s.gen.count))", added: genSum.added, removed: genSum.removed, checked: work.showGenerated, locked: false) {
                        work.showGenerated.toggle()
                    }
                }
                Rectangle().fill(GuideInk.hairline).frame(height: 1).padding(.vertical, 2)
                HStack {
                    Text("Total · \(changes.count) \(changes.count == 1 ? "file" : "files")")
                        .font(Fonts.sans(12))
                        .foregroundStyle(GuideInk.muted)
                    Spacer()
                    Text("+\(totalSum.added) −\(totalSum.removed)")
                        .font(Fonts.mono(11.5))
                        .foregroundStyle(GuideInk.muted)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .fixedSize()
        .help("Filter code, tests, and generated files")
    }

    private func breakdownRow(title: String, added: Int, removed: Int, checked: Bool, locked: Bool, toggle: @escaping () -> Void) -> some View {
        Button(action: toggle) {
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(checked ? GuideInk.ink : GuideInk.canvas)
                    if !checked {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(GuideInk.checkboxEdge, lineWidth: 1.3)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 8.5, weight: .heavy))
                            .foregroundStyle(GuideInk.canvas)
                    }
                }
                .frame(width: 14, height: 14)

                Text(title)
                    .font(Fonts.sans(12.5, checked ? .semibold : .regular))
                    .foregroundStyle(checked ? GuideInk.ink : GuideInk.muted)
                Spacer(minLength: 8)
                Text("+\(added)")
                    .font(Fonts.mono(12))
                    .foregroundStyle(checked ? GuideInk.green : GuideInk.greenMuted)
                Text("−\(removed)")
                    .font(Fonts.mono(12))
                    .foregroundStyle(checked ? GuideInk.red : GuideInk.redMuted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(locked)
    }
}

/// Renders a chapter's narrative summary with exact Glassine underlines:
/// warm `#D99B72` / `#D2CAC0` underlines by default, and warm `#FFF1E3` wash +
/// `#FF5F1F` underline when actively spotlighted.
struct LinkedNarrativeText: View {
    let chapter: ReviewChapter
    let activeLink: ActiveReviewLink?
    var fontSize: CGFloat = 13.5
    var lineSpacing: CGFloat = 4
    let onTap: (ReviewLink) -> Void

    var body: some View {
        Text(attributed)
            .font(Fonts.sans(fontSize))
            .lineSpacing(lineSpacing)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.openURL, OpenURLAction { url in
                guard url.scheme == "agentman-review",
                      let host = url.host,
                      let idx = Int(host),
                      let links = chapter.links,
                      idx >= 0, idx < links.count else {
                    return .systemAction
                }
                onTap(links[idx])
                return .handled
            })
    }

    private var attributed: AttributedString {
        var result = AttributedString(chapter.summary)
        result.swiftUI.foregroundColor = GuideInk.body
        guard let links = chapter.links, !links.isEmpty else { return result }
        for (idx, link) in links.enumerated() {
            guard !link.text.isEmpty,
                  let range = result.range(of: link.text, options: .caseInsensitive) else { continue }
            let isActive = activeLink?.chapterID == chapter.id && activeLink?.link == link
            result[range].link = URL(string: "agentman-review://\(idx)")
            result[range].swiftUI.foregroundColor = GuideInk.ink
            let underlineColor: Color = isActive
                ? GuideInk.orange
                : (idx == 0 ? GuideInk.linkUnderlineWarm : GuideInk.linkUnderlineNeutral)
            result[range].swiftUI.underlineStyle = Text.LineStyle(pattern: .solid, color: underlineColor)
            if isActive {
                result[range].swiftUI.backgroundColor = GuideInk.activeLinkWash
                result[range].swiftUI.font = Fonts.sans(fontSize, .medium)
            }
        }
        return result
    }
}

// MARK: - Expanded Guided Review (1-to-1 Direction B + States 1, 2, 4)

struct GuidedReviewExpandedView: View {
    @Environment(AgentsStore.self) private var store
    let session: Session
    @Bindable var work: TaskWork
    let scope: DiffScope
    let changes: [WorkspaceChange]
    let hiddenSecrets: Int
    @Binding var mode: ReviewTabMode
    @Binding var rawSplit: Bool
    let cache: GuidedDiffCache
    let askForChanges: () -> Void
    let sendNotes: ([QueuedReviewNote]) -> Void
    let askNow: (String) -> Void
    let onScopeChange: (DiffScope) -> Void

    /// Optional initial Ask state for screenshot tests (path + line range + draft).
    var initialAsk: (path: String, start: Int, end: Int, draft: String)? = nil
    /// Optional path to scroll to when opening Expanded Review from Drill-In.
    var initialScrollPath: String? = nil

    @State private var scrollTarget: String?
    @State private var diffFilter = ""
    @State private var selectedDiffFile: String?

    private var agentLabel: String {
        switch session.kind {
        case "claude": "Claude"
        case "codex": "Codex"
        case "antigravity": "Antigravity"
        case "kiro": "Kiro"
        case "opencode": "OpenCode"
        case "cursor", "cursor-cli": "Cursor"
        default: session.name
        }
    }

    private var agentFullName: String {
        session.kind == "claude" ? "Claude Code" : agentLabel
    }

    var body: some View {
        VStack(spacing: 0) {
            if mode == .guide {
                guideContent
            } else {
                rawDiffContent
            }
            if session.state != .busy, !work.changes.isEmpty {
                GuidedReviewFooter(
                    sessionID: session.id,
                    agentName: agentLabel,
                    work: work,
                    compact: false,
                    askForChanges: askForChanges,
                    sendNotes: sendNotes
                )
            }
        }
    }

    // MARK: - Paired Chapters Guide Canvas (Direction B)

    private var guideContent: some View {
        let guide = work.guide ?? TaskWork.localFallbackGuide(changes: changes, scope: scope, baseBranch: work.branchBase)
        let changeByPath = Dictionary(changes.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        let extraChapters = extraNonCodeChapters(changes: changes, guide: guide)
        let allChapters = guide.chapters + extraChapters

        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    expandedHeader(guide: guide)
                        .padding(.bottom, 32)

                    LazyVStack(alignment: .leading, spacing: 36) {
                        ForEach(allChapters) { chapter in
                            pairedChapterRow(
                                chapter: chapter,
                                totalChapters: allChapters.count,
                                changeByPath: changeByPath
                            )
                        }
                    }

                    if let outcome = work.outcome {
                        HStack(spacing: 8) {
                            Image(systemName: outcome.failed ? "exclamationmark.triangle.fill" : "checkmark")
                                .foregroundStyle(outcome.failed ? GuideInk.red : GuideInk.green)
                            Text(outcome.text)
                                .font(Fonts.sans(13))
                                .foregroundStyle(outcome.failed ? GuideInk.red : GuideInk.body)
                            Spacer()
                            Button("Dismiss") { work.outcome = nil }
                                .buttonStyle(.plain)
                                .font(Fonts.sans(12))
                                .foregroundStyle(GuideInk.muted)
                        }
                        .padding(.top, 20)
                    }
                }
                .padding(.top, 28)
                .padding(.horizontal, 32)
                .padding(.bottom, 40)
            }
            .onAppear {
                if let path = initialScrollPath,
                   let ch = allChapters.first(where: { $0.files.contains(path) }) {
                    scrollTarget = cardID(chapter: ch.id, path: path)
                }
            }
            .onChange(of: scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(target, anchor: .top)
                }
                scrollTarget = nil
            }
        }
        .background(GuideInk.canvas)
    }

    private func expandedHeader(guide: ReviewGuide) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(guide.headline)
                    .font(Fonts.heading(21, classic: Fonts.sans(21, .bold)))
                    .tracking(-0.35)
                    .foregroundStyle(GuideInk.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if (work.canShowBranch && (work.git?.aheadOfDefault ?? 0) > 0) || scope == .branch {
                    HStack(spacing: 2) {
                        scopePill("Uncommitted", .uncommitted)
                        scopePill(work.branchBase.map { "vs \($0)" } ?? "Branch", .branch)
                    }
                    .padding(2)
                    .background(GuideInk.segmentTrack, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }

            HStack(spacing: 7) {
                Text("\(guide.chapters.count) \(guide.chapters.count == 1 ? "change" : "changes")")
                Text("·").foregroundStyle(Color(light: 0xDDD7D0, dark: 0x3A3632))
                let hiddenNonCode = (work.showTests ? 0 : guide.testFiles) + (work.showGenerated ? 0 : guide.generatedFiles)
                if hiddenNonCode > 0 {
                    Text("\(guide.codeFiles) code \(guide.codeFiles == 1 ? "file" : "files") (\(hiddenNonCode) tests & generated hidden)")
                } else {
                    Text("\(changes.count) \(changes.count == 1 ? "file" : "files")")
                }
                if let check = store.manager.verifications[session.id], check.state != "none" {
                    Text("·").foregroundStyle(Color(light: 0xDDD7D0, dark: 0x3A3632))
                    let passed = ["passed", "verified"].contains(check.state)
                    let failed = ["failed", "concerns"].contains(check.state)
                    HStack(spacing: 4) {
                        Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark")
                            .font(.system(size: 10, weight: .bold))
                        Text(passed ? "Tests pass" : failed ? (check.summary ?? "Checks fail") : "Checking…")
                    }
                    .foregroundStyle(failed ? GuideInk.orangeText : passed ? GuideInk.greenText : GuideInk.muted)
                }
                if work.guideLoading {
                    Text("·").foregroundStyle(Color(light: 0xDDD7D0, dark: 0x3A3632))
                    ProgressView().controlSize(.mini)
                    Text("Writing guide…")
                } else if hiddenSecrets > 0 {
                    Text("·").foregroundStyle(Color(light: 0xDDD7D0, dark: 0x3A3632))
                    Text("\(hiddenSecrets) secrets omitted")
                }
            }
            .font(Fonts.sans(13))
            .foregroundStyle(GuideInk.muted)
        }
    }

    private func scopePill(_ title: String, _ target: DiffScope) -> some View {
        let active = scope == target
        return Button { onScopeChange(target) } label: {
            Text(title)
                .font(Fonts.sans(11.5, active ? .semibold : .regular))
                .foregroundStyle(active ? GuideInk.ink : GuideInk.muted)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background(active ? GuideInk.canvas : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func pairedChapterRow(
        chapter: ReviewChapter,
        totalChapters: Int,
        changeByPath: [String: WorkspaceChange]
    ) -> some View {
        let firstUnreviewed = chapter.files.first { !work.reviewedFiles.contains($0) }
        return HStack(alignment: .top, spacing: 44) {
            // Left 296pt column: 01 / 03, Rubik 15.5 semibold title, underlined summary, quiet 30pt file rows.
            VStack(alignment: .leading, spacing: 8) {
                Text(String(format: "%02d / %02d", chapter.index, max(totalChapters, chapter.index)))
                    .font(Fonts.mono(11))
                    .foregroundStyle(GuideInk.faint)

                Text(chapter.title)
                    .font(Fonts.heading(15.5, classic: Fonts.sans(15.5, .semibold)))
                    .tracking(-0.2)
                    .foregroundStyle(GuideInk.ink)
                    .fixedSize(horizontal: false, vertical: true)

                LinkedNarrativeText(
                    chapter: chapter,
                    activeLink: work.activeLink,
                    fontSize: 13.5,
                    lineSpacing: 4.5
                ) { link in
                    work.activeLink = ActiveReviewLink(chapterID: chapter.id, link: link)
                    work.reviewedFiles.remove(link.path)
                    scrollTarget = cardID(chapter: chapter.id, path: link.path)
                }
                .padding(.top, 2)

                VStack(alignment: .leading, spacing: 2) {
                    ForEach(chapter.files, id: \.self) { path in
                        let change = changeByPath[path]
                        let reviewed = work.reviewedFiles.contains(path)
                        let hasNotes = !work.notes(for: path).isEmpty || initialAsk?.path == path
                        let isSpotlight = work.activeLink?.chapterID == chapter.id && work.activeLink?.link.path == path
                        let isHighlighted = isSpotlight || (work.activeLink == nil && path == firstUnreviewed && !reviewed)
                        chapterFileRow(
                            path: path,
                            change: change,
                            reviewed: reviewed,
                            hasNotes: hasNotes,
                            highlighted: isHighlighted
                        ) {
                            work.reviewedFiles.remove(path)
                            scrollTarget = cardID(chapter: chapter.id, path: path)
                        }
                    }
                }
                .padding(.top, 10)
            }
            .frame(width: 296, alignment: .leading)

            // Right flexible column: live diff cards paired with this chapter.
            VStack(alignment: .leading, spacing: 10) {
                ForEach(chapter.files, id: \.self) { path in
                    let change = changeByPath[path] ?? WorkspaceChange(path: path, status: "M")
                    let spotlight: ReviewLink? = (work.activeLink?.chapterID == chapter.id && work.activeLink?.link.path == path)
                        ? work.activeLink?.link : nil
                    let seedAsk: (start: Int, end: Int, draft: String)? =
                        (initialAsk?.path == path) ? (initialAsk!.start, initialAsk!.end, initialAsk!.draft) : nil
                    GuidedFileDiffCard(
                        session: session,
                        change: change,
                        scope: scope,
                        work: work,
                        cache: cache,
                        agentName: agentFullName,
                        spotlight: spotlight,
                        forceSplit: false,
                        initialAsk: seedAsk,
                        onDismissSpotlight: { work.activeLink = nil },
                        onAskNow: askNow
                    )
                    .id(cardID(chapter: chapter.id, path: path))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func cardID(chapter: String, path: String) -> String {
        "card:\(chapter):\(path)"
    }

    private func chapterFileRow(
        path: String,
        change: WorkspaceChange?,
        reviewed: Bool,
        hasNotes: Bool,
        highlighted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        let name = (path as NSString).lastPathComponent
        let parentFolder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
        return Button(action: action) {
            HStack(spacing: 7) {
                ReviewFileDot.dot(path, size: 6, dimmed: reviewed)
                Text(name)
                    .font(Fonts.mono(12, highlighted ? .medium : .regular))
                    .foregroundStyle(highlighted ? GuideInk.ink : GuideInk.body)
                    .lineLimit(1)
                    .layoutPriority(1)
                if !parentFolder.isEmpty, name.count <= 18 {
                    Text(parentFolder)
                        .font(Fonts.mono(11))
                        .foregroundStyle(highlighted ? GuideInk.faint : Color(light: 0xA6A099, dark: 0x6A655F))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 6)
                if hasNotes {
                    Circle().fill(GuideInk.orange).frame(width: 6, height: 6)
                }
                if let change {
                    Text("+\(change.added ?? 0)").font(Fonts.mono(11)).foregroundStyle(GuideInk.green)
                    Text("−\(change.removed ?? 0)").font(Fonts.mono(11)).foregroundStyle(GuideInk.red)
                }
                if reviewed {
                    Image(systemName: "checkmark")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(GuideInk.green)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(highlighted ? GuideInk.activePill : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(path)
    }

    private func extraNonCodeChapters(changes: [WorkspaceChange], guide: ReviewGuide) -> [ReviewChapter] {
        let alreadyCovered = Set(guide.chapters.flatMap(\.files))
        var out: [ReviewChapter] = []
        var nextIndex = guide.chapters.count + 1
        if work.showTests {
            let tests = changes.filter { $0.resolvedCategory == .tests && !alreadyCovered.contains($0.path) }
            if !tests.isEmpty {
                out.append(ReviewChapter(
                    id: "ch-tests",
                    index: nextIndex,
                    title: "Test suite updates",
                    summary: "\(tests.count) test \(tests.count == 1 ? "file" : "files") updated alongside the implementation.",
                    links: nil,
                    files: tests.map(\.path)
                ))
                nextIndex += 1
            }
        }
        if work.showGenerated {
            let gen = changes.filter { $0.resolvedCategory == .generated && !alreadyCovered.contains($0.path) }
            if !gen.isEmpty {
                out.append(ReviewChapter(
                    id: "ch-generated",
                    index: nextIndex,
                    title: "Generated & lockfile changes",
                    summary: "\(gen.count) generated \(gen.count == 1 ? "file" : "files") updated automatically.",
                    links: nil,
                    files: gen.map(\.path)
                ))
            }
        }
        return out
    }

    // MARK: - Grouped Raw Diff Tab (1-to-1 State 4)

    private var rawDiffContent: some View {
        let query = diffFilter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered = query.isEmpty ? changes : changes.filter { $0.path.lowercased().contains(query) }
        let grouped: [(category: ChangeCategory, files: [WorkspaceChange])] = ChangeCategory.allCases.compactMap { cat in
            let list = filtered.filter { $0.resolvedCategory == cat }.sorted { ChangeStatus.treeOrder($0.path, $1.path) }
            return list.isEmpty ? nil : (cat, list)
        }
        let orderedFiles = grouped.flatMap(\.files)
        let activePath = selectedDiffFile ?? orderedFiles.first(where: { !work.reviewedFiles.contains($0.path) })?.path ?? orderedFiles.first?.path

        return HStack(spacing: 0) {
            // Left 268pt grouped file tree on #FAF9F7.
            VStack(spacing: 14) {
                HStack(spacing: 7) {
                    VectorIcon(glyph: .search, size: 12.5, weight: .bold)
                        .foregroundStyle(GuideInk.faint)
                    TextField("Filter files…", text: $diffFilter)
                        .textFieldStyle(.plain)
                        .font(Fonts.sans(12.5))
                    if !diffFilter.isEmpty {
                        Button { diffFilter = "" } label: {
                            VectorIcon(glyph: .close, size: 10, weight: .bold).foregroundStyle(GuideInk.faint)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(GuideInk.canvas, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(GuideInk.cardEdge, lineWidth: 1)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(grouped, id: \.category) { section in
                            let catAdded = section.files.reduce(0) { $0 + ($1.added ?? 0) }
                            let catRemoved = section.files.reduce(0) { $0 + ($1.removed ?? 0) }
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text("\(section.category.title.uppercased()) · \(section.files.count)")
                                        .font(Fonts.mono(10.5, .medium))
                                        .tracking(0.8)
                                        .foregroundStyle(section.category == .code ? GuideInk.muted : GuideInk.faint)
                                    Spacer()
                                    Text("+\(catAdded) −\(catRemoved)")
                                        .font(Fonts.mono(10.5))
                                        .foregroundStyle(section.category == .code ? GuideInk.faint : Color(light: 0xA6A099, dark: 0x6A655F))
                                }
                                .padding(.horizontal, 8)
                                .padding(.bottom, 4)

                                ForEach(section.files) { change in
                                    rawTreeRow(change, category: section.category, selected: change.path == activePath)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
            .frame(width: 268)
            .background(GuideInk.strip)

            Rectangle().fill(GuideInk.hairline).frame(width: 1)

            // Right diff stream on pure #FFFFFF canvas.
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(orderedFiles) { change in
                            GuidedFileDiffCard(
                                session: session,
                                change: change,
                                scope: scope,
                                work: work,
                                cache: cache,
                                agentName: agentFullName,
                                spotlight: nil,
                                forceSplit: rawSplit,
                                onDismissSpotlight: {},
                                onAskNow: askNow
                            )
                            .id("raw:\(change.path)")
                        }
                    }
                    .padding(.horizontal, 28)
                    .padding(.vertical, 20)
                }
                .background(GuideInk.canvas)
                .onChange(of: selectedDiffFile) { _, path in
                    guard let path else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("raw:\(path)", anchor: .top)
                    }
                }
            }
        }
    }

    private func rawTreeRow(_ change: WorkspaceChange, category: ChangeCategory, selected: Bool) -> some View {
        let reviewed = work.reviewedFiles.contains(change.path)
        let name = (change.path as NSString).lastPathComponent
        return Button {
            selectedDiffFile = change.path
            work.reviewedFiles.remove(change.path)
        } label: {
            HStack(spacing: 7) {
                if category == .code {
                    ReviewFileDot.dot(change.path, size: 6, dimmed: reviewed)
                }
                Text(name)
                    .font(Fonts.mono(11.5, selected ? .medium : .regular))
                    .foregroundStyle(
                        selected ? GuideInk.ink
                            : category == .code ? GuideInk.body
                            : category == .tests ? GuideInk.muted
                            : GuideInk.faint
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                if category == .code {
                    if !reviewed {
                        Text("+\(change.added ?? 0)").font(Fonts.mono(10.5)).foregroundStyle(GuideInk.green)
                        Text("−\(change.removed ?? 0)").font(Fonts.mono(10.5)).foregroundStyle(GuideInk.red)
                    } else {
                        Image(systemName: "checkmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(GuideInk.green)
                    }
                } else {
                    Text("+\(change.added ?? 0)")
                        .font(Fonts.mono(10.5))
                        .foregroundStyle(category == .tests ? GuideInk.greenMuted : Color(light: 0xA6A099, dark: 0x6A655F))
                }
            }
            .padding(.horizontal, 8)
            .frame(height: category == .code ? 29 : 27)
            .background(selected ? GuideInk.segmentTrack : .clear, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(change.path)
    }
}

// MARK: - Guided File Diff Card (1-to-1 with Glassine Cards, Folded Strips, Spotlight & Inline Ask)

struct GuidedFileDiffCard: View {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: Session
    let change: WorkspaceChange
    let scope: DiffScope
    @Bindable var work: TaskWork
    let cache: GuidedDiffCache
    let agentName: String
    let spotlight: ReviewLink?
    var forceSplit = false
    var embedded = false
    var initialAsk: (start: Int, end: Int, draft: String)? = nil
    var externalAskTick = 0
    let onDismissSpotlight: () -> Void
    let onAskNow: (String) -> Void

    @State private var menuOpen = false
    @State private var confirmUndoFile = false
    @State private var undoError: String?
    @State private var askRange: (start: Int, end: Int)?
    @State private var askText = ""
    @State private var seededInitialAsk = false
    @State private var loaded: GuidedDiffCache.LoadedDiff?
    @State private var loadError: String?
    @State private var localSplit = false
    @State private var showAllLines = false
    @FocusState private var askFocused: Bool

    private var isReviewed: Bool { work.reviewedFiles.contains(change.path) }
    private var isSplit: Bool { forceSplit || localSplit }
    private var fileNotes: [QueuedReviewNote] { work.notes(for: change.path) }
    private var effectiveDiff: GuidedDiffCache.LoadedDiff? { loaded ?? cache.diffs[change.path] }

    var body: some View {
        Group {
            if isReviewed && !embedded {
                foldedStrip
            } else {
                expandedCard
            }
        }
        .onAppear {
            if loaded == nil, let cached = cache.diffs[change.path] {
                loaded = cached
            }
            localSplit = cache.splitFiles.contains(change.path)
            if !seededInitialAsk, let initialAsk {
                seededInitialAsk = true
                askRange = (initialAsk.start, initialAsk.end)
                askText = initialAsk.draft
            }
        }
        .task(id: "\(session.id)\0\(scope.rawValue)\0\(change.path)\0\(isReviewed)\0\(work.reread)") {
            guard !isReviewed || embedded else { return }
            if let cached = cache.diffs[change.path] {
                loaded = cached
                loadError = nil
                return
            }
            let outcome = await cache.load(path: change.path, store: store, session: session.id, scope: scope)
            switch outcome {
            case .loaded(let diff):
                loaded = diff
                loadError = nil
            case .failed(let message):
                if message != "Cancelled" {
                    loadError = message
                }
            }
        }
        .onChange(of: externalAskTick) { _, _ in
            toggleAskOnBestHunk()
        }
        .onChange(of: askRange != nil) { _, open in
            if open && initialAsk == nil {
                askFocused = true
            }
        }
        .alert("Undo all changes in \((change.path as NSString).lastPathComponent)?", isPresented: $confirmUndoFile) {
            Button("Undo file changes", role: .destructive) { revertFile() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This reverts uncommitted edits to \(change.path). It cannot be undone.")
        }
    }

    private func toggleAskOnBestHunk() {
        let diff = effectiveDiff
        let spotlightHunk = spotlight.flatMap { lnk in
            diff.flatMap { DiffHunk.matching(startLine: lnk.startLine, endLine: lnk.endLine, in: $0.hunks) }
        }
        let hunk = spotlightHunk ?? diff?.hunks.first
        let start = spotlight?.startLine ?? hunk?.newStart ?? 1
        let end = spotlight?.endLine ?? hunk?.newEnd ?? start
        if askRange != nil {
            askRange = nil
        } else {
            askRange = (start, max(start, end))
        }
    }

    // 1-to-1 Glassine 38px folded reviewed strip
    private var foldedStrip: some View {
        let folder = (change.path as NSString).deletingLastPathComponent
        let name = (change.path as NSString).lastPathComponent
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                ReviewFileDot.dot(change.path, size: 7, dimmed: true)
                Text(name)
                    .font(Fonts.mono(12))
                    .foregroundStyle(GuideInk.secondary)
                    .lineLimit(1)
                if !folder.isEmpty {
                    Text(folder + "/")
                        .font(Fonts.mono(11.5))
                        .foregroundStyle(Color(light: 0xA6A099, dark: 0x6A655F))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
                Spacer(minLength: 8)
                Text("+\(change.added ?? 0)").font(Fonts.mono(11.5)).foregroundStyle(GuideInk.green)
                Text("−\(change.removed ?? 0)").font(Fonts.mono(11.5)).foregroundStyle(GuideInk.red)

                Button { work.toggleReviewed(change.path) } label: {
                    HStack(spacing: 6) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(GuideInk.green)
                            Image(systemName: "checkmark")
                                .font(.system(size: 8.5, weight: .heavy))
                                .foregroundStyle(.white)
                        }
                        .frame(width: 14, height: 14)
                        Text("Reviewed")
                            .font(Fonts.sans(12))
                            .foregroundStyle(GuideInk.muted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 10)

                fileActionMenu(name: name)
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(GuideInk.strip, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(GuideInk.hairline, lineWidth: 1)
            }

            if !fileNotes.isEmpty {
                queuedNotesStrips
            }
        }
    }

    private var expandedCard: some View {
        let diff = effectiveDiff
        let spotlightHunk = spotlight.flatMap { lnk in
            diff.flatMap { DiffHunk.matching(startLine: lnk.startLine, endLine: lnk.endLine, in: $0.hunks) }
        }
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 0) {
                if !embedded {
                    cardHeader(diff: diff, spotlightHunk: spotlightHunk)
                    Rectangle().fill(GuideInk.hairline).frame(height: 1)
                }

                if let undoError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(GuideInk.red)
                        Text(undoError).font(Fonts.sans(12)).foregroundStyle(GuideInk.red)
                        Spacer()
                        Button("Dismiss") { self.undoError = nil }.buttonStyle(.plain).font(Fonts.sans(11.5)).foregroundStyle(GuideInk.muted)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Palette.errorWash, in: Rectangle())
                }

                diffBody(diff: diff, spotlight: spotlight, spotlightHunk: spotlightHunk)
            }
            .background(GuideInk.canvas, in: RoundedRectangle(cornerRadius: embedded ? 0 : 10, style: .continuous))
            .overlay {
                if !embedded {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(GuideInk.cardEdge, lineWidth: 1)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: embedded ? 0 : 10, style: .continuous))

            if !fileNotes.isEmpty {
                queuedNotesStrips
                    .padding(.horizontal, embedded ? 14 : 0)
            }
        }
    }

    // 1-to-1 Glassine 38px card header: lang dot + filename + muted folder + +X -Y | Ask | [] Reviewed | ...
    private func cardHeader(diff: GuidedDiffCache.LoadedDiff?, spotlightHunk: DiffHunk?) -> some View {
        let folder = (change.path as NSString).deletingLastPathComponent
        let name = (change.path as NSString).lastPathComponent
        let askActive = askRange != nil

        return HStack(spacing: 8) {
            ReviewFileDot.dot(change.path, size: 7)
            Text(name)
                .font(Fonts.mono(12, .medium))
                .foregroundStyle(GuideInk.ink)
                .lineLimit(1)
            if !folder.isEmpty {
                Text(folder + "/")
                    .font(Fonts.mono(11.5))
                    .foregroundStyle(GuideInk.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 8)
            Text("+\(change.added ?? 0)").font(Fonts.mono(11.5)).foregroundStyle(GuideInk.green)
            Text("−\(change.removed ?? 0)").font(Fonts.mono(11.5)).foregroundStyle(GuideInk.red)

            Rectangle()
                .fill(GuideInk.cardEdge)
                .frame(width: 1, height: 14)
                .padding(.horizontal, 4)

            Button { toggleAskOnBestHunk() } label: {
                Text("Ask")
                    .font(Fonts.sans(askActive ? 11.5 : 12, askActive ? .semibold : .regular))
                    .foregroundStyle(askActive ? GuideInk.orangeText : GuideInk.muted)
                    .padding(.horizontal, askActive ? 8 : 2)
                    .frame(height: 22)
                    .background {
                        if askActive {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(GuideInk.orangePillBg)
                                .overlay {
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .strokeBorder(GuideInk.orangePillEdge, lineWidth: 1)
                                }
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button { work.toggleReviewed(change.path) } label: {
                HStack(spacing: 6) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(GuideInk.canvas)
                        .overlay {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(GuideInk.checkboxEdge, lineWidth: 1.3)
                        }
                        .frame(width: 14, height: 14)
                    Text("Reviewed")
                        .font(Fonts.sans(12))
                        .foregroundStyle(GuideInk.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.leading, 6)

            fileActionMenu(name: name)
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(GuideInk.strip, in: Rectangle())
    }

    private func fileActionMenu(name: String) -> some View {
        DropMenu(open: $menuOpen, edge: .trailing, width: 214) {
            Text("⋯")
                .font(Fonts.sans(13, .medium))
                .foregroundStyle(menuOpen ? GuideInk.ink : Color(light: 0xB8B0A8, dark: 0x6E6862))
                .frame(width: 22, height: 22)
                .background(menuOpen ? Color(light: 0xECE7E0, dark: 0x2A2724) : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        } header: {
            EmptyView()
        } content: {
            DropMenuRow("Open in editor") {
                EditorOpener.open(folder: session.cwd, file: change.path, with: openWindow)
            }
            DropMenuRow(isSplit ? "Inline diff" : "Side-by-side diff", checked: isSplit) {
                if cache.splitFiles.contains(change.path) {
                    cache.splitFiles.remove(change.path)
                    localSplit = false
                } else {
                    cache.splitFiles.insert(change.path)
                    localSplit = true
                }
            }
            DropMenuRow("Expand unchanged lines") {
                Task {
                    if let updated = await cache.expandAllFolds(in: change.path, store: store, session: session.id) {
                        loaded = updated
                        showAllLines = true
                    }
                }
            }
            DropMenuRow("Copy path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(change.path, forType: .string)
            }
            if scope == .uncommitted {
                DropMenuDivider()
                DropMenuRow("Undo file changes…", role: .destructive) {
                    confirmUndoFile = true
                }
            }
        }
        .fixedSize()
        .padding(.leading, 2)
    }

    private func spotlightHeaderBar(spotlight: ReviewLink, hunk: DiffHunk?) -> some View {
        let linesLabel: String = {
            if let s = spotlight.startLine, s > 0 {
                let e = max(s, spotlight.endLine ?? s)
                return e > s ? "lines \(s)–\(e)" : "line \(s)"
            }
            return ""
        }()
        return HStack(spacing: 8) {
            Circle().fill(GuideInk.orange).frame(width: 6, height: 6)
            Text("Linked from “\(spotlight.text)”")
                .font(Fonts.sans(11.5, .semibold))
                .foregroundStyle(GuideInk.orangeText)
                .lineLimit(1)
            if !linesLabel.isEmpty && !embedded {
                Text(linesLabel)
                    .font(Fonts.mono(11))
                    .foregroundStyle(GuideInk.faint)
            }
            Spacer(minLength: 8)
            if scope == .uncommitted, let hunk {
                Button(embedded ? "Undo" : "Undo hunk") { revertHunk(hunk) }
                    .buttonStyle(.plain)
                    .font(Fonts.sans(11.5))
                    .foregroundStyle(GuideInk.muted)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 28)
        .background(GuideInk.spotlightBg, in: Rectangle())
        .overlay(alignment: .leading) { Rectangle().fill(GuideInk.orange).frame(width: 3) }
        .overlay(alignment: .bottom) { Rectangle().fill(GuideInk.spotlightLine).frame(height: 1) }
    }

    @ViewBuilder
    private func diffBody(diff: GuidedDiffCache.LoadedDiff?, spotlight: ReviewLink?, spotlightHunk: DiffHunk?) -> some View {
        if let diff {
            if diff.items.isEmpty {
                Text(diff.truncated ? "This diff is too large to show." : "No line changes: a binary file, or only its mode changed.")
                    .font(Fonts.sans(12.5))
                    .foregroundStyle(GuideInk.muted)
                    .padding(14)
            } else if isSplit {
                splitLinesView(diff: diff)
            } else {
                inlineLinesView(diff: diff, spotlight: spotlight, spotlightHunk: spotlightHunk)
            }
            if diff.truncated, !diff.items.isEmpty {
                Text("The rest of this diff is too large to show.")
                    .font(Fonts.sans(12))
                    .foregroundStyle(GuideInk.muted)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
            }
        } else if let err = loadError ?? cache.errors[change.path] {
            Text(err)
                .font(Fonts.sans(12.5))
                .foregroundStyle(GuideInk.red)
                .padding(14)
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading diff…").font(Fonts.sans(12)).foregroundStyle(GuideInk.muted)
            }
            .padding(14)
        }
    }

    private static let cardPreviewLineLimit = 90

    private func inlineLinesView(diff: GuidedDiffCache.LoadedDiff, spotlight: ReviewLink?, spotlightHunk: DiffHunk?) -> some View {
        let numWidth: CGFloat = CGFloat(max(3, diff.digits)) * 8 + (embedded ? 8 : 10)
        let signWidth: CGFloat = embedded ? 15 : 17
        let hPad: CGFloat = embedded ? 12 : 14
        let codeFontSize: CGFloat = embedded ? 11.5 : 12

        // Locate the first/last item index belonging to the spotlighted hunk so the
        // spotlight header sits directly above THAT hunk (matching State 2 & State 3).
        let firstSpotlightIndex: Int? = {
            guard spotlight != nil else { return nil }
            return diff.items.firstIndex { item in
                guard case .line(let line) = item else { return false }
                return isLineInSpotlight(line: line, spotlight: spotlight, spotlightHunk: spotlightHunk)
            }
        }()

        let lastSpotlightIndex: Int? = {
            guard spotlight != nil else { return nil }
            return diff.items.lastIndex { item in
                guard case .line(let line) = item else { return false }
                return isLineInSpotlight(line: line, spotlight: spotlight, spotlightHunk: spotlightHunk)
            }
        }()

        // Locate the last line index inside `askRange` so the Inline Ask composer
        // opens directly below those highlighted lines (matching State 1).
        let askInsertAfterIndex: Int? = {
            guard let range = askRange else { return nil }
            return diff.items.lastIndex { item in
                guard case .line(let line) = item else { return false }
                let n = line.row.newNumber ?? line.row.oldNumber ?? 0
                return n >= range.start && n <= range.end
            } ?? (diff.items.count - 1)
        }()

        let total = diff.items.count
        let visibleRange: Range<Int> = {
            if embedded || showAllLines || total <= Self.cardPreviewLineLimit {
                return 0..<total
            }
            // Keep spotlight or Ask range inside the visible window for huge files.
            let anchor = firstSpotlightIndex ?? askInsertAfterIndex ?? 0
            let start = max(0, min(anchor - 12, total - Self.cardPreviewLineLimit))
            let end = min(total, start + Self.cardPreviewLineLimit)
            return start..<end
        }()
        let hiddenBefore = visibleRange.lowerBound
        let hiddenAfter = total - visibleRange.upperBound
        let highlightToken = spotlight?.highlight ?? ""

        return LazyVStack(alignment: .leading, spacing: 0) {
            if hiddenBefore > 0 {
                moreLinesBar(count: hiddenBefore, label: "Show \(hiddenBefore) earlier lines")
            }

            ForEach(visibleRange, id: \.self) { idx in
                let item = diff.items[idx]
                if let firstIdx = firstSpotlightIndex, idx == firstIdx, let spotlight {
                    spotlightHeaderBar(spotlight: spotlight, hunk: spotlightHunk)
                }

                switch item {
                case .fold(let fold):
                    foldRow(fold: fold, hasTopDivider: idx > visibleRange.lowerBound, hasBottomDivider: idx < visibleRange.upperBound - 1)

                case .line(let line):
                    let lineNum = line.row.kind == .remove ? line.row.oldNumber : line.row.newNumber
                    let targetLine = line.row.newNumber ?? line.row.oldNumber
                    let inSpotlight = isLineInSpotlight(line: line, spotlight: spotlight, spotlightHunk: spotlightHunk)
                    let inAskSelection: Bool = {
                        guard let range = askRange, let n = targetLine else { return false }
                        return n >= range.start && n <= range.end
                    }()
                    let prevIsLine: Bool = {
                        guard idx > visibleRange.lowerBound else { return false }
                        if case .line = diff.items[idx - 1] { return true }
                        return false
                    }()
                    let nextIsLine: Bool = {
                        guard idx + 1 < visibleRange.upperBound else { return false }
                        if case .line = diff.items[idx + 1] { return true }
                        return false
                    }()
                    let startsBlock = !prevIsLine || idx == firstSpotlightIndex || (askInsertAfterIndex != nil && idx == askInsertAfterIndex! + 1)
                    let endsBlock = !nextIsLine || idx == lastSpotlightIndex || idx == askInsertAfterIndex || (firstSpotlightIndex != nil && idx + 1 == firstSpotlightIndex!)
                    let baseStyled = diff.styled[line.key] ?? AttributedString(line.row.text)
                    let styledText = (inSpotlight && !highlightToken.isEmpty)
                        ? GuidedDiffCache.highlightToken(highlightToken, in: baseStyled)
                        : baseStyled

                    GuidedDiffLineRow(
                        lineNum: lineNum,
                        targetLine: targetLine,
                        kind: line.row.kind,
                        styledText: styledText,
                        inSpotlight: inSpotlight,
                        inAskSelection: inAskSelection,
                        startsBlock: startsBlock,
                        endsBlock: endsBlock,
                        numWidth: numWidth,
                        signWidth: signWidth,
                        hPad: hPad,
                        codeFontSize: codeFontSize,
                        onAskLine: { lineNumber in
                            askRange = (lineNumber, lineNumber)
                        }
                    )
                    .equatable()
                }

                if let askIdx = askInsertAfterIndex, idx == askIdx, let range = askRange {
                    inlineAskBox(startLine: range.start, endLine: range.end)
                }
            }

            if hiddenAfter > 0 {
                moreLinesBar(count: hiddenAfter, label: "Show \(hiddenAfter) more lines")
            }
        }
    }

    private func moreLinesBar(count: Int, label: String) -> some View {
        Button {
            showAllLines = true
        } label: {
            Text("↕ \(label)")
                .font(Fonts.sans(11.5, .medium))
                .foregroundStyle(GuideInk.muted)
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(GuideInk.strip, in: Rectangle())
                .overlay(alignment: .top) { Rectangle().fill(GuideInk.hairline).frame(height: 1) }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func isLineInSpotlight(line: DiffLayout.Line, spotlight: ReviewLink?, spotlightHunk: DiffHunk?) -> Bool {
        guard let spotlight else { return false }
        let num = line.row.newNumber ?? line.row.oldNumber ?? 0
        if let s = spotlight.startLine, s > 0 {
            let e = max(s, spotlight.endLine ?? s)
            if num >= s && num <= e { return true }
        }
        if let hunk = spotlightHunk, let n = line.row.newNumber, hunk.contains(newLine: n) {
            return true
        }
        return false
    }

    private func rowFill(kind: DiffRow.Kind, inSpotlight: Bool, inAsk: Bool) -> Color {
        if inAsk { return GuideInk.askLineBg }
        if inSpotlight {
            return kind == .add ? GuideInk.diffAddSpotlightBg : kind == .remove ? GuideInk.diffRemoveBg : GuideInk.spotlightBg
        }
        switch kind {
        case .add: return GuideInk.diffAddBg
        case .remove: return GuideInk.diffRemoveBg
        default: return .clear
        }
    }

    private func foldRow(fold: DiffLayout.Fold, hasTopDivider: Bool = true, hasBottomDivider: Bool = true) -> some View {
        Button {
            Task {
                if let updated = await cache.expandFold(fold, in: change.path, store: store, session: session.id) {
                    loaded = updated
                    showAllLines = true
                }
            }
        } label: {
            Text("↕ \(fold.count) unchanged \(fold.count == 1 ? "line" : "lines")")
                .font(Fonts.sans(11))
                .foregroundStyle(GuideInk.faint)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(GuideInk.foldBg, in: Rectangle())
                .overlay(alignment: .top) {
                    if hasTopDivider { Rectangle().fill(GuideInk.foldLine).frame(height: 1) }
                }
                .overlay(alignment: .bottom) {
                    if hasBottomDivider { Rectangle().fill(GuideInk.foldLine).frame(height: 1) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func splitLinesView(diff: GuidedDiffCache.LoadedDiff) -> some View {
        let gutterWidth = CGFloat(diff.digits) * 7.0 + 10
        let total = diff.split.count
        let visibleCount = (embedded || showAllLines || total <= Self.cardPreviewLineLimit) ? total : Self.cardPreviewLineLimit
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(0..<visibleCount, id: \.self) { idx in
                let item = diff.split[idx]
                switch item {
                case .fold(let fold):
                    foldRow(fold: fold)
                case .pair(let pair):
                    HStack(alignment: .top, spacing: 0) {
                        splitCell(line: pair.old, old: true, diff: diff, gutterWidth: gutterWidth)
                        Rectangle().fill(GuideInk.hairline).frame(width: 1)
                        splitCell(line: pair.new, old: false, diff: diff, gutterWidth: gutterWidth)
                    }
                }
            }
            if total > visibleCount {
                moreLinesBar(count: total - visibleCount, label: "Show \(total - visibleCount) more lines")
            }
        }
        .padding(.vertical, 4)
    }

    private func splitCell(line: DiffLayout.Line?, old: Bool, diff: GuidedDiffCache.LoadedDiff, gutterWidth: CGFloat) -> some View {
        let num = old ? line?.row.oldNumber : line?.row.newNumber
        let text = line.map { diff.styled[$0.key] ?? AttributedString($0.row.text) } ?? AttributedString(" ")
        let kind = line?.row.kind ?? .context
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(num.map(String.init) ?? "")
                .foregroundStyle(GuideInk.lineNum)
                .frame(width: gutterWidth, alignment: .trailing)
                .padding(.trailing, 8)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
        }
        .font(Fonts.mono(11.5))
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(line == nil ? GuideInk.foldBg : rowFill(kind: kind, inSpotlight: false, inAsk: false), in: Rectangle())
        .textSelection(.enabled)
    }

    // 1-to-1 State 1 compact single-line queued note strip
    private var queuedNotesStrips: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(fileNotes) { note in
                HStack(spacing: 10) {
                    Circle().fill(GuideInk.orange).frame(width: 7, height: 7)
                    Text(note.lineLabel.replacingOccurrences(of: ":", with: " :"))
                        .font(Fonts.mono(11.5, .medium))
                        .foregroundStyle(GuideInk.orangeText)
                    Text("“\(note.text)”")
                        .font(Fonts.sans(13))
                        .foregroundStyle(GuideInk.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text("Queued")
                        .font(Fonts.sans(11.5))
                        .foregroundStyle(GuideInk.faint)
                    Button {
                        work.reviewNotes.removeAll { $0.id == note.id }
                    } label: {
                        Text("×")
                            .font(Fonts.sans(13))
                            .foregroundStyle(GuideInk.faint)
                    }
                    .buttonStyle(.plain)
                    .help("Remove review note")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(GuideInk.queuedCardBg, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(GuideInk.queuedCardEdge, lineWidth: 1)
                }
            }
        }
    }

    // 1-to-1 State 1 framed Inline Ask Composer (1.5px #3A332E border + 0 2px 0 bottom lip)
    private func inlineAskBox(startLine: Int, endLine: Int) -> some View {
        let short = (change.path as NSString).lastPathComponent
        let rangeText = endLine > startLine ? "\(short) :\(startLine)–\(endLine)" : "\(short) :\(startLine)"
        let trimmed = askText.trimmingCharacters(in: .whitespacesAndNewlines)

        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text(rangeText)
                        .font(Fonts.mono(11, .medium))
                        .foregroundStyle(GuideInk.orangeText)
                        .padding(.horizontal, 7)
                        .frame(height: 21)
                        .background(GuideInk.orangePillBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                    Text("Ask \(agentName) to change or explain these lines")
                        .font(Fonts.sans(12))
                        .foregroundStyle(GuideInk.faint)
                        .lineLimit(1)
                }

                TextField("", text: $askText, prompt: Text("Describe what to change…").foregroundStyle(GuideInk.faint), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Fonts.sans(13.5))
                    .foregroundStyle(GuideInk.ink)
                    .lineLimit(1...5)
                    .focused($askFocused)

                HStack(spacing: 8) {
                    Text("⌘↵ to send")
                        .font(Fonts.sans(12))
                        .foregroundStyle(GuideInk.faint)
                    Spacer()
                    Button("Cancel") {
                        askRange = nil
                        askText = ""
                    }
                    .buttonStyle(.plain)
                    .font(Fonts.sans(12.5))
                    .foregroundStyle(GuideInk.muted)
                    .padding(.horizontal, 6)

                    Button("Add to review") {
                        guard !trimmed.isEmpty else { return }
                        work.addNote(path: change.path, startLine: startLine, endLine: endLine, text: trimmed)
                        askText = ""
                        askRange = nil
                    }
                    .buttonStyle(.plain)
                    .font(Fonts.sans(12.5, .medium))
                    .foregroundStyle(GuideInk.ink)
                    .padding(.horizontal, 11)
                    .frame(height: 28)
                    .background(GuideInk.canvas, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .strokeBorder(GuideInk.buttonEdge, lineWidth: 1)
                    }
                    .disabled(trimmed.isEmpty)
                    .opacity(trimmed.isEmpty ? 0.5 : 1)

                    Button("Ask now") {
                        guard !trimmed.isEmpty else { return }
                        let note = QueuedReviewNote(path: change.path, startLine: startLine, endLine: endLine, text: trimmed)
                        let prompt = QueuedReviewNote.composePrompt([note])
                        askText = ""
                        askRange = nil
                        onAskNow(prompt)
                    }
                    .buttonStyle(.plain)
                    .font(Fonts.sans(12.5, .semibold))
                    .foregroundStyle(GuideInk.canvas)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(GuideInk.ink, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .disabled(trimmed.isEmpty)
                    .opacity(trimmed.isEmpty ? 0.5 : 1)
                    .keyboardShortcut(.return, modifiers: .command)
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 11)
            .background(GuideInk.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(GuideInk.frameEdge, lineWidth: 1.5)
            }
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(GuideInk.frameEdge)
                    .offset(y: 2)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 14)
        .background(GuideInk.strip, in: Rectangle())
        .overlay(alignment: .top) { Rectangle().fill(GuideInk.hairline).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(GuideInk.hairline).frame(height: 1) }
    }

    private func marker(_ kind: DiffRow.Kind) -> String {
        switch kind {
        case .add: "+"
        case .remove: "−"
        default: ""
        }
    }

    private func revertHunk(_ hunk: DiffHunk) {
        undoError = nil
        Task {
            do {
                try await store.undoChange(session: session.id, path: change.path, undo: hunk.undoChange)
                cache.invalidate(change.path)
                loaded = nil
                work.bumpReread()
                if case .loaded(let updated) = await cache.load(path: change.path, store: store, session: session.id, scope: scope) {
                    loaded = updated
                }
            } catch {
                undoError = error.localizedDescription
            }
        }
    }

    private func revertFile() {
        undoError = nil
        Task {
            do {
                try await store.undoFile(session: session.id, path: change.path)
                cache.invalidate(change.path)
                loaded = nil
                work.reviewedFiles.remove(change.path)
                work.bumpReread()
            } catch {
                undoError = error.localizedDescription
            }
        }
    }
}

// MARK: - Equatable Diff Line Row (isolates hover state to one 23pt row)

private struct GuidedDiffLineRow: View, Equatable {
    let lineNum: Int?
    let targetLine: Int?
    let kind: DiffRow.Kind
    let styledText: AttributedString
    let inSpotlight: Bool
    let inAskSelection: Bool
    let startsBlock: Bool
    let endsBlock: Bool
    let numWidth: CGFloat
    let signWidth: CGFloat
    let hPad: CGFloat
    let codeFontSize: CGFloat
    let onAskLine: (Int) -> Void

    @State private var hovering = false

    nonisolated static func == (lhs: GuidedDiffLineRow, rhs: GuidedDiffLineRow) -> Bool {
        lhs.lineNum == rhs.lineNum
            && lhs.targetLine == rhs.targetLine
            && lhs.kind == rhs.kind
            && lhs.styledText == rhs.styledText
            && lhs.inSpotlight == rhs.inSpotlight
            && lhs.inAskSelection == rhs.inAskSelection
            && lhs.startsBlock == rhs.startsBlock
            && lhs.endsBlock == rhs.endsBlock
            && lhs.numWidth == rhs.numWidth
            && lhs.signWidth == rhs.signWidth
            && lhs.hPad == rhs.hPad
            && lhs.codeFontSize == rhs.codeFontSize
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if startsBlock {
                Rectangle()
                    .fill(inSpotlight ? GuideInk.spotlightBg : .clear)
                    .frame(height: 6)
                    .overlay(alignment: .leading) {
                        if inSpotlight { Rectangle().fill(GuideInk.orange).frame(width: 3) }
                    }
            }

            HStack(alignment: .firstTextBaseline, spacing: 0) {
                ZStack(alignment: .leading) {
                    Text(lineNum.map(String.init) ?? "")
                        .foregroundStyle(
                            inAskSelection ? GuideInk.orangeText
                                : kind == .add ? GuideInk.lineNumAdd
                                : kind == .remove ? GuideInk.lineNumRem
                                : GuideInk.lineNum
                        )
                        .frame(width: numWidth, alignment: .leading)
                    if hovering, let targetLine {
                        Button {
                            onAskLine(targetLine)
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 15, height: 15)
                                .background(GuideInk.orange, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("Ask about line \(targetLine)")
                    }
                }
                .frame(width: numWidth)

                Text(marker)
                    .foregroundStyle(
                        inAskSelection ? GuideInk.orange
                            : kind == .add ? GuideInk.green
                            : kind == .remove ? GuideInk.red
                            : .clear
                    )
                    .frame(width: signWidth, alignment: .leading)

                Text(styledText)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(Fonts.mono(codeFontSize))
            .padding(.horizontal, hPad)
            .padding(.vertical, 3)
            .background(rowFill, in: Rectangle())
            .overlay(alignment: .leading) {
                if inSpotlight {
                    Rectangle().fill(GuideInk.orange).frame(width: 3)
                } else if inAskSelection {
                    Rectangle().fill(GuideInk.orange).frame(width: 2.5)
                } else if kind == .add {
                    Rectangle().fill(GuideInk.green).frame(width: 2.5)
                } else if kind == .remove {
                    Rectangle().fill(GuideInk.red).frame(width: 2.5)
                }
            }
            .textSelection(.enabled)
            .onHover { hovering = $0 }

            if endsBlock {
                Rectangle()
                    .fill(inSpotlight ? GuideInk.spotlightBg : .clear)
                    .frame(height: 6)
                    .overlay(alignment: .leading) {
                        if inSpotlight { Rectangle().fill(GuideInk.orange).frame(width: 3) }
                    }
            }
        }
    }

    private var marker: String {
        switch kind {
        case .add: "+"
        case .remove: "−"
        default: ""
        }
    }

    private var rowFill: Color {
        if inAskSelection { return GuideInk.askLineBg }
        if inSpotlight {
            return kind == .add ? GuideInk.diffAddSpotlightBg : kind == .remove ? GuideInk.diffRemoveBg : GuideInk.spotlightBg
        }
        switch kind {
        case .add: return GuideInk.diffAddBg
        case .remove: return GuideInk.diffRemoveBg
        default: return .clear
        }
    }
}

// MARK: - 1-to-1 Glassine Footer (Normal Commit Bar + Queued Notes Bar)

struct GuidedReviewFooter: View {
    @Environment(AgentsStore.self) private var store
    let sessionID: String
    let agentName: String
    @Bindable var work: TaskWork
    let compact: Bool
    let askForChanges: () -> Void
    let sendNotes: ([QueuedReviewNote]) -> Void

    @State private var message = ""

    var body: some View {
        if !work.reviewNotes.isEmpty {
            queuedNotesBar
        } else {
            commitBar
        }
    }

    private func secondaryActionButton(_ title: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Fonts.sans(13, .medium))
                .foregroundStyle(GuideInk.secondary)
                .padding(.horizontal, compact ? 14 : 15)
                .frame(height: 36)
                .background(GuideInk.canvas, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(GuideInk.buttonEdge, lineWidth: 1)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.5 : 1)
    }

    private func primaryActionButton(_ title: String, fillWidth: Bool = false, disabled: Bool = false, busy: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let busy {
                    ProgressView().controlSize(.small)
                    Text(busy)
                } else {
                    Text(title)
                }
            }
            .font(Fonts.sans(13, .semibold))
            .foregroundStyle(GuideInk.canvas)
            .padding(.horizontal, 18)
            .frame(maxWidth: fillWidth ? .infinity : nil, minHeight: 36, maxHeight: 36)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color(light: 0x3A332E, dark: 0x9E968E))
                        .offset(y: 2)
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(GuideInk.ink)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }

    private var queuedNotesBar: some View {
        let notes = work.reviewNotes
        let uniqueFiles = Array(NSOrderedSet(array: notes.map(\.shortFile)).compactMap { $0 as? String })
        let filesSummary = uniqueFiles.prefix(2).joined(separator: " · ") + (uniqueFiles.count > 2 ? " +\(uniqueFiles.count - 2)" : "")
        let countLabel = notes.count == 1 ? "1 review note queued" : "\(notes.count) review notes queued"
        let sendLabel = notes.count == 1 ? "Send 1 note to \(agentName)" : "Send \(notes.count) notes to \(agentName)"
        let branch = work.state?.branch

        return Group {
            if compact {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 7) {
                        Circle().fill(GuideInk.orange).frame(width: 7, height: 7)
                        Text(countLabel)
                            .font(Fonts.sans(12.5, .semibold))
                            .foregroundStyle(GuideInk.ink)
                        Text(filesSummary)
                            .font(Fonts.sans(12))
                            .foregroundStyle(GuideInk.muted)
                            .lineLimit(1)
                        Spacer()
                        Button("Clear") { work.clearNotes() }
                            .buttonStyle(.plain)
                            .font(Fonts.sans(12))
                            .foregroundStyle(GuideInk.faint)
                    }
                    HStack(spacing: 8) {
                        secondaryActionButton("Commit anyway", disabled: work.running != nil || branch == nil) {
                            work.run([.commit(paths: work.changes.map(\.path), message: "")], store: store, session: sessionID)
                        }
                        primaryActionButton(sendLabel, fillWidth: true) {
                            let batch = work.reviewNotes
                            work.clearNotes()
                            sendNotes(batch)
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .padding(.bottom, 20)
            } else {
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Circle().fill(GuideInk.orange).frame(width: 8, height: 8)
                        Text(countLabel)
                            .font(Fonts.sans(13.5, .semibold))
                            .foregroundStyle(GuideInk.ink)
                        Text(filesSummary)
                            .font(Fonts.sans(13))
                            .foregroundStyle(GuideInk.muted)
                            .lineLimit(1)
                        Button("Clear") { work.clearNotes() }
                            .buttonStyle(.plain)
                            .font(Fonts.sans(12.5))
                            .foregroundStyle(GuideInk.faint)
                            .padding(.leading, 6)
                    }
                    Spacer(minLength: 12)
                    secondaryActionButton("Commit anyway", disabled: work.running != nil || branch == nil) {
                        work.run([.commit(paths: work.changes.map(\.path), message: "")], store: store, session: sessionID)
                    }
                    primaryActionButton(sendLabel) {
                        let batch = work.reviewNotes
                        work.clearNotes()
                        sendNotes(batch)
                    }
                }
                .padding(.horizontal, 32)
                .frame(height: 58)
            }
        }
        .background(GuideInk.queuedFooterBg, in: Rectangle())
        .overlay(alignment: .top) { Rectangle().fill(GuideInk.hairline).frame(height: 1) }
    }

    private var commitBar: some View {
        let branch = work.state?.branch
        let commitLabel = branch.map { "Commit to \($0)" } ?? "Commit"
        return Group {
            if compact {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Commit message")
                            .font(Fonts.sans(11))
                            .foregroundStyle(GuideInk.faint)
                        TextField("", text: $message, prompt: Text("Leave empty and Agentman writes one").foregroundStyle(GuideInk.faint), axis: .vertical)
                            .textFieldStyle(.plain)
                            .font(Fonts.sans(13))
                            .foregroundStyle(GuideInk.ink)
                            .lineLimit(1...3)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(GuideInk.cardEdge, lineWidth: 1)
                    }

                    HStack(spacing: 8) {
                        secondaryActionButton("Ask for changes", action: askForChanges)
                        primaryActionButton(commitLabel, fillWidth: true, disabled: work.running != nil || branch == nil, busy: work.running) {
                            work.run([.commit(paths: work.changes.map(\.path), message: message.trimmingCharacters(in: .whitespacesAndNewlines))],
                                     store: store, session: sessionID)
                            message = ""
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 14)
                .padding(.bottom, 20)
            } else {
                HStack(spacing: 12) {
                    TextField("", text: $message, prompt: Text("Leave empty and Agentman writes the commit message").foregroundStyle(GuideInk.faint))
                        .textFieldStyle(.plain)
                        .font(Fonts.sans(13))
                        .foregroundStyle(GuideInk.ink)
                        .padding(.horizontal, 13)
                        .frame(height: 36)
                        .background(GuideInk.strip, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(GuideInk.cardEdge, lineWidth: 1)
                        }
                    secondaryActionButton("Ask for changes", action: askForChanges)
                    primaryActionButton(commitLabel, disabled: work.running != nil || branch == nil, busy: work.running) {
                        work.run([.commit(paths: work.changes.map(\.path), message: message.trimmingCharacters(in: .whitespacesAndNewlines))],
                                 store: store, session: sessionID)
                        message = ""
                    }
                }
                .padding(.horizontal, 32)
                .frame(height: 58)
            }
        }
        .background(GuideInk.canvas, in: Rectangle())
        .overlay(alignment: .top) { Rectangle().fill(GuideInk.hairline).frame(height: 1) }
    }
}
