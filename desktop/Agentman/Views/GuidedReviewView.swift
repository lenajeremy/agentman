import AppKit
import CoreText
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

// MARK: - Shared Non-Observable Diff Cache + Per-File Observable Slots
// The cache container itself is NOT @Observable so loading or expanding file B
// never invalidates or redraws file A. Each file path gets its own lightweight
// @Observable GuidedDiffSlot so flat LazyVStacks update only the affected file.

@MainActor
@Observable
final class GuidedDiffSlot {
    var diff: GuidedDiffCache.LoadedDiff?
    var error: String?
    var revision: Int = 0
    @ObservationIgnored var cachedSplit: [DiffLayout.SplitItem]?
}

@MainActor
final class GuidedDiffCache {
    struct TokenSpan: Sendable {
        let location: Int
        let length: Int
        let token: CodeHighlighter.Token
    }

    struct IntSpan: Sendable {
        let location: Int
        let length: Int
    }

    struct StyledLineData: Sendable {
        let displayText: String
        let tokens: [TokenSpan]
        let changed: [IntSpan]
    }

    struct LoadedDiff: Sendable {
        var raw: String
        var items: [DiffLayout.Item]
        var hunks: [DiffHunk]
        var digits: Int
        var truncated: Bool
        var styled: [String: AttributedString]
        var lineData: [String: StyledLineData]
    }

    enum LoadOutcome: Sendable {
        case loaded(LoadedDiff)
        case failed(String)
    }

    private(set) var diffs: [String: LoadedDiff] = [:]
    private(set) var errors: [String: String] = [:]
    var splitFiles: Set<String> = []
    private var slots: [String: GuidedDiffSlot] = [:]
    private var inFlight: [String: Task<LoadOutcome, Never>] = [:]
    private var expandedFolds: [String: Set<Int>] = [:]
    private var fullFiles: [String: [String]] = [:]
    private var cacheTag = ""
    private var isSeeded = false

    func slot(for path: String) -> GuidedDiffSlot {
        if let existing = slots[path] { return existing }
        let created = GuidedDiffSlot()
        created.diff = diffs[path]
        created.error = errors[path]
        slots[path] = created
        return created
    }

    func splitItems(for path: String) -> [DiffLayout.SplitItem] {
        let s = slot(for: path)
        if let cached = s.cachedSplit { return cached }
        guard let diff = s.diff ?? diffs[path] else { return [] }
        let built = DiffLayout.split(diff.items)
        s.cachedSplit = built
        return built
    }

    private func publish(_ path: String, diff: LoadedDiff?, error: String?) {
        if let diff {
            diffs[path] = diff
            errors.removeValue(forKey: path)
        } else {
            diffs.removeValue(forKey: path)
            if let error {
                errors[path] = error
            } else {
                errors.removeValue(forKey: path)
            }
        }
        if let existing = slots[path] {
            existing.diff = diff
            existing.error = error
            existing.cachedSplit = nil
            existing.revision &+= 1
        }
    }

    func resetIfNeeded(tag: String) {
        guard !isSeeded, cacheTag != tag else { return }
        cacheTag = tag
        for task in inFlight.values { task.cancel() }
        inFlight = [:]
        diffs = [:]
        errors = [:]
        expandedFolds = [:]
        fullFiles = [:]
        for slot in slots.values {
            slot.diff = nil
            slot.error = nil
            slot.cachedSplit = nil
            slot.revision &+= 1
        }
    }

    func invalidate(_ path: String) {
        inFlight[path]?.cancel()
        inFlight.removeValue(forKey: path)
        expandedFolds.removeValue(forKey: path)
        fullFiles.removeValue(forKey: path)
        publish(path, diff: nil, error: nil)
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
                self.publish(path, diff: built, error: nil)
                return .loaded(built)
            } catch {
                if self.cacheTag == tag, !Task.isCancelled {
                    self.publish(path, diff: nil, error: error.localizedDescription)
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
            publish(path, diff: built, error: nil)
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
        publish(path, diff: built, error: nil)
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
            let built = Self.buildSync(path: path, raw: raw, truncated: false, expanded: [], fileLines: nil)
            publish(path, diff: built, error: nil)
        }
    }

    nonisolated static func build(path: String, raw: String, truncated: Bool, expanded: Set<Int>, fileLines: [String]?) async -> LoadedDiff {
        await Task.detached(priority: .userInitiated) {
            buildSync(path: path, raw: raw, truncated: truncated, expanded: expanded, fileLines: fileLines)
        }.value
    }

    private nonisolated static let maxLineCharacters = 1200

    nonisolated static func buildSync(path: String, raw: String, truncated: Bool, expanded: Set<Int>, fileLines: [String]?) -> LoadedDiff {
        let rows = DiffRow.parse(raw)
        let items = DiffLayout.items(rows, expanded: expanded, file: fileLines)
        let hunks = DiffHunk.parse(rows: rows)
        let language = CodeHighlighter.language(for: path)
        var styled: [String: AttributedString] = [:]
        var lineData: [String: StyledLineData] = [:]
        styled.reserveCapacity(items.count)
        lineData.reserveCapacity(items.count)
        for item in items {
            if case .line(let line) = item {
                let (attr, data) = Self.styleLineAndData(line, language: language)
                styled[line.key] = attr
                lineData[line.key] = data
            }
        }
        return LoadedDiff(
            raw: raw,
            items: items,
            hunks: hunks,
            digits: DiffLayout.digits(rows),
            truncated: truncated,
            styled: styled,
            lineData: lineData
        )
    }

    nonisolated static func styleLine(_ line: DiffLayout.Line, language: CodeHighlighter.Language?, spotlight: String? = nil) -> AttributedString {
        var (string, _) = styleLineAndData(line, language: language)
        if let token = spotlight, !token.isEmpty,
           let range = string.range(of: token, options: .caseInsensitive) {
            string[range].backgroundColor = GuideInk.tokenHighlightBg
            string[range].foregroundColor = GuideInk.tokenHighlightInk
        }
        return string
    }

    private nonisolated static func styleLineAndData(_ line: DiffLayout.Line, language: CodeHighlighter.Language?) -> (AttributedString, StyledLineData) {
        let rawSource = line.row.text
        let clamped: String
        let wasClamped: Bool
        if rawSource.isEmpty {
            clamped = " "
            wasClamped = false
        } else if rawSource.count > maxLineCharacters {
            clamped = String(rawSource.prefix(maxLineCharacters)) + "…"
            wasClamped = true
        } else {
            clamped = rawSource
            wasClamped = false
        }
        let indent = clamped.prefix { $0 == " " || $0 == "\t" }
        let shown = String(indent.flatMap { $0 == "\t" ? Array(repeating: Character("\u{00A0}"), count: 4) : [Character("\u{00A0}")] })
        let raw = shown + clamped.dropFirst(indent.count)
        let shift = shown.utf16.count - indent.utf16.count
        var string = AttributedString(raw)
        string.foregroundColor = GuideInk.ink
        let length = (raw as NSString).length
        var tokenSpans: [TokenSpan] = []
        if let language, !wasClamped, length <= 1500 {
            let foundTokens = CodeHighlighter.tokens(in: raw, language: language)
            tokenSpans.reserveCapacity(foundTokens.count)
            for (range, token) in foundTokens {
                tokenSpans.append(TokenSpan(location: range.location, length: range.length, token: token))
                if let found = Range(range, in: string) {
                    string[found].foregroundColor = tokenColor(token)
                }
            }
        }
        var changedSpans: [IntSpan] = []
        if !wasClamped {
            changedSpans.reserveCapacity(line.changed.count)
            for changed in line.changed {
                let start = changed.lowerBound < indent.utf16.count ? changed.lowerBound : changed.lowerBound + shift
                guard start >= 0, start + changed.count <= length else { continue }
                changedSpans.append(IntSpan(location: start, length: changed.count))
                if let found = Range(NSRange(location: start, length: changed.count), in: string) {
                    string[found].backgroundColor = line.row.kind == .add ? GuideInk.diffAddWordBg : GuideInk.diffRemoveWordBg
                    string[found].foregroundColor = line.row.kind == .add ? GuideInk.diffAddWordInk : GuideInk.diffRemoveWordInk
                }
            }
        }
        return (string, StyledLineData(displayText: raw, tokens: tokenSpans, changed: changedSpans))
    }

    private nonisolated static func tokenColor(_ token: CodeHighlighter.Token) -> Color {
        CodeHighlighter.swiftUIColor(token)
    }
}

/// Isolated verification badge so `store.manager.verifications` updates for other
/// sessions never invalidate Guided Review's scroll views or diff cards.
struct GuidedVerificationBadge: View {
    @Environment(AgentsStore.self) private var store
    let sessionID: String
    let compact: Bool
    var showGuideLoading: Bool = false

    var body: some View {
        if let check = store.manager.verifications[sessionID], check.state != "none" {
            let passed = ["passed", "verified"].contains(check.state)
            let failed = ["failed", "concerns"].contains(check.state)
            if compact {
                HStack(spacing: 6) {
                    Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(failed ? GuideInk.orangeText : passed ? GuideInk.green : GuideInk.muted)
                    Text(passed ? "Tests pass" : failed ? (check.summary ?? "Checks fail") : "Checking…")
                        .font(Fonts.sans(13))
                        .foregroundStyle(failed ? GuideInk.orangeText : passed ? GuideInk.greenText : GuideInk.muted)
                    if passed {
                        Text("checked by Agentman")
                            .font(Fonts.sans(12))
                            .foregroundStyle(GuideInk.faint)
                    }
                }
            } else {
                HStack(spacing: 7) {
                    Text("·").foregroundStyle(Color(light: 0xDDD7D0, dark: 0x3A3632))
                    HStack(spacing: 4) {
                        Image(systemName: failed ? "exclamationmark.triangle.fill" : "checkmark")
                            .font(.system(size: 10, weight: .bold))
                        Text(passed ? "Tests pass" : failed ? (check.summary ?? "Checks fail") : "Checking…")
                    }
                    .foregroundStyle(failed ? GuideInk.orangeText : passed ? GuideInk.greenText : GuideInk.muted)
                }
            }
        } else if compact && showGuideLoading {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Writing guide…").font(Fonts.sans(12)).foregroundStyle(GuideInk.muted)
            }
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

    /// Current right-panel width so the two-column expanded layout scales cleanly
    /// between 820pt and full-window widths.
    var panelWidth: CGFloat = 0
    /// Optional initial Ask state for screenshot tests (path + line range + draft).
    var initialAsk: (path: String, start: Int, end: Int, draft: String)? = nil
    /// Optional path to scroll to when opening Expanded Review from Drill-In.
    var initialScrollPath: String? = nil

    @State private var scrollTarget: String?
    @State private var scrollSnapTarget: String?
    @State private var diffFilter = ""
    @State private var rawScrollTarget: String?
    @State private var rawScrollSnapTarget: String?
    @State private var rawAsk: (path: String, start: Int, end: Int)?
    @State private var rawAskText = ""
    @State private var rawUndoErrors: [String: String] = [:]
    @State private var rawConfirmUndoPath: String?
    @State private var rawLocalSplit: Set<String> = []
    @State private var guideScroll = GuideScrollTracker()
    @State private var rawScroll = GuideScrollTracker()
    @Environment(\.openWindow) private var openWindow

    private var compactWide: Bool { panelWidth > 0 && panelWidth < 1000 }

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
                .padding(.horizontal, compactWide ? 24 : 32)
                .padding(.bottom, 40)
                .coordinateSpace(name: "guide-content")
            }
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                geo.contentOffset.y + geo.contentInsets.top
            } action: { _, y in
                guideScroll.offsetY = max(0, y)
            }
            .onChange(of: "\(session.id)\0\(scope.rawValue)\0\(work.reread)") { _, _ in
                guideScroll.reset()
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
            .onChange(of: scrollSnapTarget) { _, target in
                guard let target else { return }
                proxy.scrollTo(target, anchor: .top)
                scrollSnapTarget = nil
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
                GuidedVerificationBadge(sessionID: session.id, compact: false)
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
        return StickyChapterRow(
            scroll: guideScroll,
            sidebarWidth: compactWide ? 248 : 296,
            columnGap: compactWide ? 28 : 44
        ) {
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
                    guideScroll.select(section: chapter.id, path: link.path)
                    scrollTarget = cardID(chapter: chapter.id, path: link.path)
                }
                .padding(.top, 2)

                ChapterSidebarFileList(
                    chapter: chapter,
                    changeByPath: changeByPath,
                    work: work,
                    scroll: guideScroll,
                    initialAskPath: initialAsk?.path
                ) { path in
                    work.reviewedFiles.remove(path)
                    if work.activeLink?.link.path != path {
                        work.activeLink = nil
                    }
                    guideScroll.select(section: chapter.id, path: path)
                    scrollTarget = cardID(chapter: chapter.id, path: path)
                }
                .padding(.top, 10)
            }
        } right: {
            // Right flexible column: live diff cards paired with this chapter.
            LazyVStack(alignment: .leading, spacing: 10) {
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
                        isReviewed: work.reviewedFiles.contains(path),
                        fileNotes: work.notes(for: path),
                        reread: work.reread,
                        cache: cache,
                        scroll: guideScroll,
                        chapterID: chapter.id,
                        agentName: agentFullName,
                        spotlight: spotlight,
                        forceSplit: false,
                        initialAsk: seedAsk,
                        onToggleReviewed: {
                            toggleReviewedAndAnchor(
                                section: chapter.id,
                                path: path,
                                targetID: cardID(chapter: chapter.id, path: path),
                                orderedPaths: chapter.files,
                                scroll: guideScroll
                            ) { target in
                                scrollSnapTarget = target
                            }
                        },
                        onAddNote: { start, end, text in work.addNote(path: path, startLine: start, endLine: end, text: text) },
                        onRemoveNote: { id in work.reviewNotes.removeAll { $0.id == id } },
                        onUndoSucceeded: {
                            work.reviewedFiles.remove(path)
                            work.bumpReread()
                        },
                        onAskNow: askNow
                    )
                    .equatable()
                    .id(cardID(chapter: chapter.id, path: path))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func cardID(chapter: String, path: String) -> String {
        "card:\(chapter):\(path)"
    }

    /// Toggles a file's reviewed state. When collapsing a tall file that the user had
    /// scrolled down into, snaps the scroll anchor to the collapsed strip's top so the
    /// next file starts cleanly from line 1 instead of jumping mid-file.
    private func toggleReviewedAndAnchor(
        section: String,
        path: String,
        targetID: String,
        orderedPaths: [String],
        scroll: GuideScrollTracker,
        snapTo: @escaping (String) -> Void
    ) {
        let wasReviewed = work.reviewedFiles.contains(path)
        let startY = scroll.cardMinY(section: section, path: path)
        let scrolledPastTop = startY.map { scroll.offsetY > $0 + 8 } ?? false
        work.toggleReviewed(path)
        guard !wasReviewed else { return }
        scroll.markCollapsed(section: section, path: path)
        if let idx = orderedPaths.firstIndex(of: path) {
            let nextUnreviewed = orderedPaths.dropFirst(idx + 1).first { !work.reviewedFiles.contains($0) }
                ?? orderedPaths.first { !work.reviewedFiles.contains($0) }
            if let nextUnreviewed {
                scroll.select(section: section, path: nextUnreviewed, pinDuration: 0.4)
            }
        }
        if scrolledPastTop {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(24))
                snapTo(targetID)
            }
        }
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
        let fallbackRawPath = orderedFiles.first(where: { !work.reviewedFiles.contains($0.path) })?.path ?? orderedFiles.first?.path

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

                RawDiffSidebarTree(
                    grouped: grouped,
                    fallbackActivePath: fallbackRawPath,
                    work: work,
                    scroll: rawScroll
                ) { path in
                    work.reviewedFiles.remove(path)
                    rawScroll.select(section: "raw", path: path)
                    rawScrollTarget = path
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 14)
            .frame(width: compactWide ? 224 : 268)
            .background(GuideInk.strip)

            Rectangle().fill(GuideInk.hairline).frame(width: 1)

            // Right diff stream on pure #FFFFFF canvas — ONE flat virtualized LazyVStack
            // across all files with pinned file headers so the active file stays visible while scrolling.
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(orderedFiles) { change in
                            rawDiffFileSection(change, orderedPaths: orderedFiles.map(\.path))
                        }
                    }
                    .padding(.horizontal, compactWide ? 20 : 28)
                    .padding(.vertical, 20)
                    .coordinateSpace(name: "raw-content")
                }
                .background(GuideInk.canvas)
                .onScrollGeometryChange(for: CGFloat.self) { geo in
                    geo.contentOffset.y + geo.contentInsets.top
                } action: { _, y in
                    rawScroll.offsetY = max(0, y)
                }
                .onChange(of: "\(session.id)\0\(scope.rawValue)\0\(work.reread)\0\(diffFilter)") { _, _ in
                    rawScroll.reset()
                }
                .onChange(of: rawScrollTarget) { _, path in
                    guard let path else { return }
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("raw:\(path)", anchor: .top)
                    }
                    rawScrollTarget = nil
                }
                .onChange(of: rawScrollSnapTarget) { _, path in
                    guard let path else { return }
                    proxy.scrollTo("raw:\(path)", anchor: .top)
                    rawScrollSnapTarget = nil
                }
            }
        }
        .alert(
            "Undo all changes in \(((rawConfirmUndoPath ?? "") as NSString).lastPathComponent)?",
            isPresented: Binding(get: { rawConfirmUndoPath != nil }, set: { if !$0 { rawConfirmUndoPath = nil } })
        ) {
            Button("Undo file changes", role: .destructive) {
                if let path = rawConfirmUndoPath {
                    rawConfirmUndoPath = nil
                    revertRawFile(path)
                }
            }
            Button("Cancel", role: .cancel) { rawConfirmUndoPath = nil }
        } message: {
            Text("This reverts uncommitted edits to \(rawConfirmUndoPath ?? ""). It cannot be undone.")
        }
    }

    @ViewBuilder
    private func rawDiffFileSection(_ change: WorkspaceChange, orderedPaths: [String]) -> some View {
        let path = change.path
        let reviewed = work.reviewedFiles.contains(path)
        let notes = work.notes(for: path)
        let isSplit = rawSplit || rawLocalSplit.contains(path) || cache.splitFiles.contains(path)
        let askOpen = rawAsk?.path == path

        if reviewed {
            GuidedFoldedStrip(
                change: change,
                scope: scope,
                isSplit: isSplit,
                fileNotes: notes,
                onToggleReviewed: { work.toggleReviewed(path) },
                onOpenInEditor: { EditorOpener.open(folder: session.cwd, file: path, with: openWindow) },
                onToggleSplit: { toggleRawSplit(path) },
                onExpandUnchanged: { expandRawAllFolds(path) },
                onUndoFile: { rawConfirmUndoPath = path },
                onRemoveNote: { id in work.reviewNotes.removeAll { $0.id == id } }
            )
            .id("raw:\(path)")
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("raw-content"))
            } action: { rect in
                rawScroll.registerCard(section: "raw", path: path, rect: rect, collapsed: true)
            }
            .padding(.bottom, 16)
        } else {
            let slot = cache.slot(for: path)
            let noteLayout: (inline: [(afterIndex: Int, notes: [QueuedReviewNote])], overflow: [QueuedReviewNote]) = {
                guard let diff = slot.diff, !isSplit, !diff.items.isEmpty else {
                    return ([], notes)
                }
                return GuidedDiffHelpers.noteInsertGroups(items: diff.items, notes: notes, visibleRange: 0..<diff.items.count)
            }()
            let commentedRanges = GuidedDiffHelpers.commentedRanges(for: notes)
            Section {
                Color.clear
                    .frame(height: 0)
                    .id("raw:\(path)")
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named("raw-content")).minY
                    } action: { topY in
                        rawScroll.registerSectionTop(section: "raw", path: path, minY: topY - 38)
                    }

                if let err = rawUndoErrors[path] {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(GuideInk.red)
                        Text(err).font(Fonts.sans(12)).foregroundStyle(GuideInk.red)
                        Spacer()
                        Button("Dismiss") { rawUndoErrors.removeValue(forKey: path) }
                            .buttonStyle(.plain)
                            .font(Fonts.sans(11.5))
                            .foregroundStyle(GuideInk.muted)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Palette.errorWash)
                    .modifier(GuidedCardSideEdges())
                }

                if let diff = slot.diff {
                    if diff.items.isEmpty {
                        Text(diff.truncated ? "This diff is too large to show." : "No line changes: a binary file, or only its mode changed.")
                            .font(Fonts.sans(12.5))
                            .foregroundStyle(GuideInk.muted)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(GuideInk.canvas)
                            .modifier(GuidedCardSideEdges())
                    } else if isSplit {
                        let splitItems = cache.splitItems(for: path)
                        let gutterWidth = CGFloat(diff.digits) * 7.0 + 10
                        ForEach(splitItems.indices, id: \.self) { idx in
                            switch splitItems[idx] {
                            case .fold(let fold):
                                GuidedFoldRow(fold: fold, framed: true) {
                                    Task { _ = await cache.expandFold(fold, in: path, store: store, session: session.id) }
                                }
                            case .pair(let pair):
                                GuidedDiffSplitRow(
                                    pairKey: pair.key,
                                    revision: slot.revision,
                                    pair: pair,
                                    styled: diff.styled,
                                    gutterWidth: gutterWidth,
                                    framed: true
                                )
                                .equatable()
                            }
                        }
                    } else {
                        let numWidth: CGFloat = CGFloat(max(3, diff.digits)) * 8 + 10
                        let askRange: (start: Int, end: Int)? = askOpen ? (rawAsk!.start, rawAsk!.end) : nil
                        let askInsertAfterIndex = GuidedDiffHelpers.askInsertAfterIndex(items: diff.items, askRange: askRange)
                        let segments = GuidedDiffSegment.build(
                            range: 0..<diff.items.count,
                            firstSpotlightIndex: nil,
                            askInsertAfterIndex: askInsertAfterIndex,
                            noteInsertGroups: noteLayout.inline
                        )
                        ForEach(segments) { seg in
                            switch seg.kind {
                            case .chunk(let chunkRange):
                                GuidedDiffChunkView(
                                    diff: diff,
                                    revision: slot.revision,
                                    range: chunkRange,
                                    fullVisibleRange: 0..<diff.items.count,
                                    spotlight: nil,
                                    spotlightHunk: nil,
                                    firstSpotlightIndex: nil,
                                    lastSpotlightIndex: nil,
                                    askRange: askRange,
                                    askInsertAfterIndex: askInsertAfterIndex,
                                    commentedRanges: commentedRanges,
                                    numWidth: numWidth,
                                    signWidth: 17,
                                    hPad: 24,
                                    codeFontSize: 12,
                                    framed: true,
                                    onSelectLines: { startLine, endLine in
                                        rawAsk = (path, startLine, endLine)
                                        rawAskText = ""
                                    },
                                    onExpandFold: { fold in
                                        Task { _ = await cache.expandFold(fold, in: path, store: store, session: session.id) }
                                    }
                                )
                            case .spotlightHeader:
                                EmptyView()
                            case .inlineNotes(_, let lineNotes):
                                GuidedInlineNotesCard(
                                    notes: lineNotes,
                                    framed: true,
                                    onReply: { note in
                                        rawAsk = (path, note.startLine, note.endLine)
                                        rawAskText = ""
                                    },
                                    onRemove: { id in
                                        work.reviewNotes.removeAll { $0.id == id }
                                    }
                                )
                            case .inlineAsk:
                                if let range = askRange {
                                    GuidedInlineAskBox(
                                        path: path,
                                        startLine: range.start,
                                        endLine: range.end,
                                        agentName: agentFullName,
                                        text: $rawAskText,
                                        framed: true,
                                        onCancel: { rawAsk = nil; rawAskText = "" },
                                        onAddToReview: { trimmed in
                                            work.addNote(path: path, startLine: range.start, endLine: range.end, text: trimmed)
                                            rawAsk = nil
                                            rawAskText = ""
                                        },
                                        onAskNow: { prompt in
                                            rawAsk = nil
                                            rawAskText = ""
                                            askNow(prompt)
                                        }
                                    )
                                }
                            }
                        }
                    }
                    if diff.truncated, !diff.items.isEmpty {
                        Text("The rest of this diff is too large to show.")
                            .font(Fonts.sans(12))
                            .foregroundStyle(GuideInk.muted)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(GuideInk.canvas)
                            .modifier(GuidedCardSideEdges())
                    }
                } else if let err = slot.error {
                    Text(err)
                        .font(Fonts.sans(12.5))
                        .foregroundStyle(GuideInk.red)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(GuideInk.canvas)
                        .modifier(GuidedCardSideEdges())
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading diff…").font(Fonts.sans(12)).foregroundStyle(GuideInk.muted)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GuideInk.canvas)
                    .modifier(GuidedCardSideEdges())
                }

                GuidedCardBottomCap()
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named("raw-content")).maxY
                    } action: { bottomY in
                        rawScroll.registerSectionBottom(section: "raw", path: path, maxY: bottomY)
                    }

                if !noteLayout.overflow.isEmpty {
                    GuidedQueuedNotesStrips(notes: noteLayout.overflow) { id in
                        work.reviewNotes.removeAll { $0.id == id }
                    }
                    .padding(.top, 6)
                }

                Color.clear.frame(height: 16)
            } header: {
                GuidedCardTopHeader(
                    change: change,
                    scope: scope,
                    isSplit: isSplit,
                    askActive: askOpen,
                    onAsk: { toggleRawAsk(path: path, diff: slot.diff) },
                    onToggleReviewed: {
                        toggleReviewedAndAnchor(
                            section: "raw",
                            path: path,
                            targetID: path,
                            orderedPaths: orderedPaths,
                            scroll: rawScroll
                        ) { target in
                            rawScrollSnapTarget = target
                        }
                    },
                    onOpenInEditor: { EditorOpener.open(folder: session.cwd, file: path, with: openWindow) },
                    onToggleSplit: { toggleRawSplit(path) },
                    onExpandUnchanged: { expandRawAllFolds(path) },
                    onUndoFile: { rawConfirmUndoPath = path }
                )
                .task(id: "\(session.id)\0\(scope.rawValue)\0\(path)\0\(work.reread)") {
                    _ = await cache.load(path: path, store: store, session: session.id, scope: scope)
                }
            }
        }
    }

    private func toggleRawAsk(path: String, diff: GuidedDiffCache.LoadedDiff?) {
        if rawAsk?.path == path {
            rawAsk = nil
            rawAskText = ""
        } else {
            let hunk = diff?.hunks.first
            let start = hunk?.newStart ?? 1
            let end = hunk?.newEnd ?? start
            rawAsk = (path, start, max(start, end))
            rawAskText = ""
        }
    }

    private func toggleRawSplit(_ path: String) {
        if cache.splitFiles.contains(path) {
            cache.splitFiles.remove(path)
            rawLocalSplit.remove(path)
        } else {
            cache.splitFiles.insert(path)
            rawLocalSplit.insert(path)
        }
    }

    private func expandRawAllFolds(_ path: String) {
        Task { _ = await cache.expandAllFolds(in: path, store: store, session: session.id) }
    }

    private func revertRawFile(_ path: String) {
        rawUndoErrors.removeValue(forKey: path)
        Task {
            do {
                try await store.undoFile(session: session.id, path: path)
                cache.invalidate(path)
                work.reviewedFiles.remove(path)
                work.bumpReread()
            } catch {
                rawUndoErrors[path] = error.localizedDescription
            }
        }
    }

}

// MARK: - Sticky Paired Chapter Sidebar (CSS `position: sticky`, Zero Diff Redraws)

@MainActor
@Observable
final class GuideScrollTracker {
    var offsetY: CGFloat = 0 {
        didSet {
            if abs(offsetY - oldValue) > 0.5 {
                recomputeActiveFiles()
            }
        }
    }

    private struct SectionSpan {
        var minY: CGFloat
        var maxY: CGFloat?
        var collapsed: Bool = false
    }

    /// Currently viewed file path per section (chapter ID in Guide view, or "raw" in Raw Diff).
    /// Only mutates when the active file actually changes, so reading it in the sidebar never
    /// triggers per-pixel redraws of diff cards.
    private(set) var activeFileBySection: [String: String] = [:]

    @ObservationIgnored
    private var spansBySection: [String: [String: SectionSpan]] = [:]

    @ObservationIgnored
    private var pinnedSelection: [String: (path: String, until: Date)] = [:]

    func registerCard(section: String, path: String, rect: CGRect, collapsed: Bool = false) {
        guard rect.height > 0 else { return }
        var map = spansBySection[section] ?? [:]
        if let prev = map[path],
           abs(prev.minY - rect.minY) <= 0.5,
           let prevMax = prev.maxY,
           abs(prevMax - rect.maxY) <= 0.5,
           prev.collapsed == collapsed {
            return
        }
        map[path] = SectionSpan(minY: rect.minY, maxY: rect.maxY, collapsed: collapsed)
        spansBySection[section] = map
        recomputeActiveFile(for: section)
    }

    func registerSectionTop(section: String, path: String, minY: CGFloat) {
        var map = spansBySection[section] ?? [:]
        if let prev = map[path], abs(prev.minY - minY) <= 0.5, !prev.collapsed {
            return
        }
        let existingMax = map[path]?.maxY
        let clampedMax = existingMax.flatMap { $0 >= minY + 38 ? $0 : nil }
        map[path] = SectionSpan(minY: minY, maxY: clampedMax, collapsed: false)
        spansBySection[section] = map
        recomputeActiveFile(for: section)
    }

    func registerSectionBottom(section: String, path: String, maxY: CGFloat) {
        var map = spansBySection[section] ?? [:]
        guard var span = map[path] else { return }
        if let prevMax = span.maxY, abs(prevMax - maxY) <= 0.5 {
            return
        }
        guard maxY >= span.minY + 38 else { return }
        span.maxY = maxY
        span.collapsed = false
        map[path] = span
        spansBySection[section] = map
        recomputeActiveFile(for: section)
    }

    func cardMinY(section: String, path: String) -> CGFloat? {
        spansBySection[section]?[path]?.minY
    }

    func markCollapsed(section: String, path: String) {
        var map = spansBySection[section] ?? [:]
        if var span = map[path] {
            span.collapsed = true
            span.maxY = span.minY + 38
            map[path] = span
            spansBySection[section] = map
            recomputeActiveFile(for: section)
        }
    }

    func select(section: String, path: String, pinDuration: TimeInterval = 0.45) {
        if pinDuration > 0 {
            pinnedSelection[section] = (path, Date().addingTimeInterval(pinDuration))
        } else {
            pinnedSelection.removeValue(forKey: section)
        }
        if activeFileBySection[section] != path {
            activeFileBySection[section] = path
        }
    }

    func activeFile(in section: String) -> String? {
        activeFileBySection[section]
    }

    func reset() {
        spansBySection.removeAll()
        pinnedSelection.removeAll()
        if !activeFileBySection.isEmpty {
            activeFileBySection.removeAll()
        }
    }

    private func recomputeActiveFiles() {
        for section in spansBySection.keys {
            recomputeActiveFile(for: section)
        }
    }

    private func recomputeActiveFile(for section: String) {
        if let pin = pinnedSelection[section] {
            if Date() < pin.until {
                if activeFileBySection[section] != pin.path {
                    activeFileBySection[section] = pin.path
                }
                return
            }
            pinnedSelection.removeValue(forKey: section)
        }
        guard let map = spansBySection[section], !map.isEmpty else { return }
        let sorted = map.sorted {
            if abs($0.value.minY - $1.value.minY) > 0.5 {
                return $0.value.minY < $1.value.minY
            }
            return $0.key < $1.key
        }
        // Pick the first file in order whose content is still meaningfully visible below
        // the top of the viewport. Once a tall card has scrolled down to just its 38pt
        // pinned header + 8pt cap (~54pt), the next card below it immediately becomes active;
        // a short 38pt folded strip stays active until scrolled halfway past the top.
        var resolved: String?
        for idx in sorted.indices {
            let (path, span) = sorted[idx]
            let nextMinY: CGFloat = (idx + 1 < sorted.count) ? sorted[idx + 1].value.minY : .greatestFiniteMagnitude
            let endY = span.maxY ?? nextMinY
            let height = max(38, endY.isFinite ? (endY - span.minY) : 200)
            let exitMargin = min(height * 0.5, 54)
            if endY > offsetY + exitMargin {
                // When a collapsed reviewed strip sits at the very top above an open
                // diff card right beneath it, prefer the open diff card being read.
                if span.collapsed,
                   let nextOpen = sorted[(idx + 1)...].first(where: { !$0.value.collapsed }),
                   nextOpen.value.minY <= offsetY + 96 {
                    resolved = nextOpen.key
                } else {
                    resolved = path
                }
                break
            }
        }
        let finalPath = resolved ?? sorted.last?.key
        if let finalPath, activeFileBySection[section] != finalPath {
            activeFileBySection[section] = finalPath
        }
    }
}

/// Leaf view for a chapter's left sidebar file list. Reads `scroll.activeFile(in:)`
/// locally so changing the scrolled active file never invalidates the right-side diff cards.
private struct ChapterSidebarFileList: View {
    let chapter: ReviewChapter
    let changeByPath: [String: WorkspaceChange]
    let work: TaskWork
    let scroll: GuideScrollTracker
    let initialAskPath: String?
    let onSelect: (String) -> Void

    var body: some View {
        let scrolledActive = scroll.activeFile(in: chapter.id)
        let activePath: String? = {
            if let scrolledActive, chapter.files.contains(scrolledActive) {
                return scrolledActive
            }
            if let link = work.activeLink, link.chapterID == chapter.id {
                return link.link.path
            }
            return chapter.files.first { !work.reviewedFiles.contains($0) } ?? chapter.files.first
        }()

        VStack(alignment: .leading, spacing: 2) {
            ForEach(chapter.files, id: \.self) { path in
                let change = changeByPath[path]
                let reviewed = work.reviewedFiles.contains(path)
                let hasNotes = !work.notes(for: path).isEmpty || initialAskPath == path
                let highlighted = path == activePath
                let name = (path as NSString).lastPathComponent
                let parentFolder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
                Button { onSelect(path) } label: {
                    HStack(spacing: 7) {
                        ReviewFileDot.dot(path, size: 6, dimmed: reviewed && !highlighted)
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
        }
    }
}

/// Leaf view for the Raw Diff tab's left file tree. Reads `scroll.activeFile(in: "raw")`
/// locally so scroll-spy highlights track the currently viewed file without redrawing diffs.
private struct RawDiffSidebarTree: View {
    let grouped: [(category: ChangeCategory, files: [WorkspaceChange])]
    let fallbackActivePath: String?
    let work: TaskWork
    let scroll: GuideScrollTracker
    let onSelect: (String) -> Void

    var body: some View {
        let activePath = scroll.activeFile(in: "raw") ?? fallbackActivePath
        ScrollViewReader { proxy in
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

                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(section.files) { change in
                                    row(change, category: section.category, selected: change.path == activePath)
                                        .id("tree:\(change.path)")
                                }
                            }
                        }
                    }
                }
            }
            .onChange(of: activePath) { _, now in
                guard let now else { return }
                withAnimation(.easeOut(duration: 0.15)) {
                    proxy.scrollTo("tree:\(now)")
                }
            }
        }
    }

    private func row(_ change: WorkspaceChange, category: ChangeCategory, selected: Bool) -> some View {
        let reviewed = work.reviewedFiles.contains(change.path)
        let name = (change.path as NSString).lastPathComponent
        return Button { onSelect(change.path) } label: {
            HStack(spacing: 7) {
                if category == .code {
                    ReviewFileDot.dot(change.path, size: 6, dimmed: reviewed && !selected)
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

private struct StickyChapterRow<Left: View, Right: View>: View {
    let scroll: GuideScrollTracker
    var sidebarWidth: CGFloat = 296
    var columnGap: CGFloat = 44
    @ViewBuilder let left: () -> Left
    @ViewBuilder let right: () -> Right

    @State private var rowRect: CGRect = .zero

    var body: some View {
        HStack(alignment: .top, spacing: columnGap) {
            StickyChapterSidebar(scroll: scroll, rowRect: rowRect, content: left)
                .frame(width: sidebarWidth, alignment: .leading)
                .zIndex(2)
            right()
        }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("guide-content"))
        } action: { rect in
            if abs(rect.minY - rowRect.minY) > 0.5 || abs(rect.height - rowRect.height) > 0.5 {
                rowRect = rect
            }
        }
    }
}

/// Only this small leaf reads `scroll.offsetY`, so scrolling never invalidates
/// any diff card or CoreText chunk on the right side.
private struct StickyChapterSidebar<Content: View>: View {
    let scroll: GuideScrollTracker
    let rowRect: CGRect
    @ViewBuilder let content: () -> Content

    @State private var sidebarHeight: CGFloat = 0

    private var stickyTopInset: CGFloat { 24 }

    var body: some View {
        let maxShift = max(0, rowRect.height - sidebarHeight)
        let rawShift = scroll.offsetY + stickyTopInset - rowRect.minY
        let shift = rowRect.height > 0 ? min(max(0, rawShift), maxShift) : 0
        content()
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                if abs(h - sidebarHeight) > 0.5 { sidebarHeight = h }
            }
            .offset(y: shift)
    }
}

private struct StickyFileCardHeader<Content: View>: View {
    let scroll: GuideScrollTracker?
    let cardRect: CGRect
    @ViewBuilder let content: () -> Content

    var body: some View {
        let shift: CGFloat = {
            guard let scroll, cardRect.height > 46 else { return 0 }
            let maxShift = max(0, cardRect.height - 38 - 8)
            return min(max(0, scroll.offsetY - cardRect.minY), maxShift)
        }()
        content()
            .offset(y: shift)
    }
}

// MARK: - Shared Guided Review Diff Helpers & Chrome (Zero clipShape, Flat Virtualized)

enum GuidedDiffHelpers {
    static func isLine(_ item: DiffLayout.Item) -> Bool {
        if case .line = item { return true }
        return false
    }

    static func isLineInSpotlight(line: DiffLayout.Line, spotlight: ReviewLink?, spotlightHunk: DiffHunk?) -> Bool {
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

    static func spotlightBounds(items: [DiffLayout.Item], spotlight: ReviewLink?, spotlightHunk: DiffHunk?) -> (first: Int?, last: Int?) {
        guard spotlight != nil else { return (nil, nil) }
        var first: Int?
        var last: Int?
        for idx in items.indices {
            guard case .line(let line) = items[idx],
                  isLineInSpotlight(line: line, spotlight: spotlight, spotlightHunk: spotlightHunk) else { continue }
            if first == nil { first = idx }
            last = idx
        }
        return (first, last)
    }

    static func askInsertAfterIndex(items: [DiffLayout.Item], askRange: (start: Int, end: Int)?) -> Int? {
        guard let range = askRange, !items.isEmpty else { return nil }
        return items.lastIndex { item in
            guard case .line(let line) = item else { return false }
            let n = line.row.newNumber ?? line.row.oldNumber ?? 0
            return n >= range.start && n <= range.end
        } ?? (items.count - 1)
    }

    static func isInAsk(targetLine: Int?, askRange: (start: Int, end: Int)?) -> Bool {
        guard let range = askRange, let n = targetLine else { return false }
        return n >= range.start && n <= range.end
    }

    static func commentedRanges(for notes: [QueuedReviewNote]) -> [ClosedRange<Int>] {
        notes.compactMap { note in
            guard note.startLine > 0 else { return nil }
            return note.startLine...max(note.startLine, note.endLine)
        }
    }

    static func isInCommentedRanges(targetLine: Int?, ranges: [ClosedRange<Int>]) -> Bool {
        guard let n = targetLine, !ranges.isEmpty else { return false }
        return ranges.contains { $0.contains(n) }
    }

    /// Maps queued review notes for a file onto the visible item indices where their
    /// inline comment cards should appear right beneath the commented line or block.
    /// Any notes outside `visibleRange` are returned in `overflow` so nothing is hidden.
    static func noteInsertGroups(
        items: [DiffLayout.Item],
        notes: [QueuedReviewNote],
        visibleRange: Range<Int>
    ) -> (inline: [(afterIndex: Int, notes: [QueuedReviewNote])], overflow: [QueuedReviewNote]) {
        guard !notes.isEmpty else { return ([], []) }
        var grouped: [Int: [QueuedReviewNote]] = [:]
        var overflow: [QueuedReviewNote] = []
        for note in notes {
            let start = note.startLine
            let end = max(start, note.endLine)
            let matchIdx = items.lastIndex { item in
                guard case .line(let line) = item else { return false }
                let n = line.row.newNumber ?? line.row.oldNumber ?? 0
                return n >= start && n <= end
            }
            if let idx = matchIdx, visibleRange.contains(idx) {
                grouped[idx, default: []].append(note)
            } else {
                overflow.append(note)
            }
        }
        let sortedInline = grouped.keys.sorted().map { (afterIndex: $0, notes: grouped[$0]!) }
        return (sortedInline, overflow)
    }
}

/// Crisp 1pt left/right card frame edges applied to flat rows inside rounded
/// diff cards — avoids wrapping multi-hundred-line cards in `.clipShape`.
struct GuidedCardSideEdges: ViewModifier {
    var active: Bool = true

    func body(content: Content) -> some View {
        if active {
            content
                .overlay(alignment: .leading) { GuideInk.cardEdge.frame(width: 1) }
                .overlay(alignment: .trailing) { GuideInk.cardEdge.frame(width: 1) }
        } else {
            content
        }
    }
}

/// Rounded top 38pt card header matching Glassine 1-to-1 without clipping the
/// card body beneath it.
struct GuidedCardTopHeader: View {
    let change: WorkspaceChange
    let scope: DiffScope
    let isSplit: Bool
    let askActive: Bool
    let onAsk: () -> Void
    let onToggleReviewed: () -> Void
    let onOpenInEditor: () -> Void
    let onToggleSplit: () -> Void
    let onExpandUnchanged: () -> Void
    let onUndoFile: () -> Void

    @State private var menuOpen = false

    private static let topShape = UnevenRoundedRectangle(
        topLeadingRadius: 10,
        bottomLeadingRadius: 0,
        bottomTrailingRadius: 0,
        topTrailingRadius: 10,
        style: .continuous
    )

    var body: some View {
        let folder = (change.path as NSString).deletingLastPathComponent
        let name = (change.path as NSString).lastPathComponent

        VStack(spacing: 0) {
            HStack(spacing: 8) {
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

                Button(action: onAsk) {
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

                Button(action: onToggleReviewed) {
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

                GuidedFileActionMenu(
                    path: change.path,
                    scope: scope,
                    isSplit: isSplit,
                    open: $menuOpen,
                    onOpenInEditor: onOpenInEditor,
                    onToggleSplit: onToggleSplit,
                    onExpandUnchanged: onExpandUnchanged,
                    onUndoFile: onUndoFile
                )
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(GuideInk.strip, in: Self.topShape)
            .overlay {
                Self.topShape.strokeBorder(GuideInk.cardEdge, lineWidth: 1)
            }
            .background(GuideInk.canvas)
        }
    }
}

/// 6pt bottom rounded cap closing a flat framed diff card cleanly with zero `.clipShape`.
struct GuidedCardBottomCap: View {
    private static let bottomShape = UnevenRoundedRectangle(
        topLeadingRadius: 0,
        bottomLeadingRadius: 10,
        bottomTrailingRadius: 10,
        topTrailingRadius: 0,
        style: .continuous
    )

    var body: some View {
        Self.bottomShape
            .fill(GuideInk.canvas)
            .frame(height: 8)
            .overlay {
                Self.bottomShape.strokeBorder(GuideInk.cardEdge, lineWidth: 1)
            }
            .overlay(alignment: .top) {
                GuideInk.canvas.frame(height: 1.5).padding(.horizontal, 1)
            }
    }
}

struct GuidedFileActionMenu: View {
    let path: String
    let scope: DiffScope
    let isSplit: Bool
    @Binding var open: Bool
    let onOpenInEditor: () -> Void
    let onToggleSplit: () -> Void
    let onExpandUnchanged: () -> Void
    let onUndoFile: () -> Void

    var body: some View {
        DropMenu(open: $open, edge: .trailing, width: 214) {
            Text("⋯")
                .font(Fonts.sans(13, .medium))
                .foregroundStyle(open ? GuideInk.ink : Color(light: 0xB8B0A8, dark: 0x6E6862))
                .frame(width: 22, height: 22)
                .background(open ? Color(light: 0xECE7E0, dark: 0x2A2724) : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        } header: {
            EmptyView()
        } content: {
            DropMenuRow("Open in editor", action: onOpenInEditor)
            DropMenuRow(isSplit ? "Inline diff" : "Side-by-side diff", checked: isSplit, action: onToggleSplit)
            DropMenuRow("Expand unchanged lines", action: onExpandUnchanged)
            DropMenuRow("Copy path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(path, forType: .string)
            }
            if scope == .uncommitted {
                DropMenuDivider()
                DropMenuRow("Undo file changes…", role: .destructive, action: onUndoFile)
            }
        }
        .fixedSize()
        .padding(.leading, 2)
    }
}

/// 1-to-1 Glassine 38px folded reviewed file strip.
struct GuidedFoldedStrip: View {
    let change: WorkspaceChange
    let scope: DiffScope
    let isSplit: Bool
    let fileNotes: [QueuedReviewNote]
    let onToggleReviewed: () -> Void
    let onOpenInEditor: () -> Void
    let onToggleSplit: () -> Void
    let onExpandUnchanged: () -> Void
    let onUndoFile: () -> Void
    let onRemoveNote: (String) -> Void

    @State private var menuOpen = false

    var body: some View {
        let folder = (change.path as NSString).deletingLastPathComponent
        let name = (change.path as NSString).lastPathComponent
        VStack(alignment: .leading, spacing: 6) {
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

                Button(action: onToggleReviewed) {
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

                GuidedFileActionMenu(
                    path: change.path,
                    scope: scope,
                    isSplit: isSplit,
                    open: $menuOpen,
                    onOpenInEditor: onOpenInEditor,
                    onToggleSplit: onToggleSplit,
                    onExpandUnchanged: onExpandUnchanged,
                    onUndoFile: onUndoFile
                )
            }
            .padding(.horizontal, 14)
            .frame(height: 38)
            .background(GuideInk.strip, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(GuideInk.hairline, lineWidth: 1)
            }

            if !fileNotes.isEmpty {
                GuidedQueuedNotesStrips(notes: fileNotes, onRemove: onRemoveNote)
            }
        }
    }
}

struct GuidedSpotlightHeaderBar: View {
    let spotlight: ReviewLink
    let hunk: DiffHunk?
    let scope: DiffScope
    var embedded: Bool = false
    var framed: Bool = false
    let onUndoHunk: (DiffHunk) -> Void

    var body: some View {
        let linesLabel: String = {
            if let s = spotlight.startLine, s > 0 {
                let e = max(s, spotlight.endLine ?? s)
                return e > s ? "lines \(s)–\(e)" : "line \(s)"
            }
            return ""
        }()
        HStack(spacing: 8) {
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
                Button(embedded ? "Undo" : "Undo hunk") { onUndoHunk(hunk) }
                    .buttonStyle(.plain)
                    .font(Fonts.sans(11.5))
                    .foregroundStyle(GuideInk.muted)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 28)
        .background(GuideInk.spotlightBg)
        .overlay(alignment: .leading) { GuideInk.orange.frame(width: 3).padding(.leading, framed ? 1 : 0) }
        .overlay(alignment: .bottom) { GuideInk.spotlightLine.frame(height: 1) }
        .modifier(GuidedCardSideEdges(active: framed))
    }
}

struct GuidedFoldRow: View {
    let fold: DiffLayout.Fold
    var hasTopDivider: Bool = true
    var hasBottomDivider: Bool = true
    var framed: Bool = false
    let onExpand: () -> Void

    var body: some View {
        Button(action: onExpand) {
            Text("↕ \(fold.count) unchanged \(fold.count == 1 ? "line" : "lines")")
                .font(Fonts.sans(11))
                .foregroundStyle(GuideInk.faint)
                .frame(maxWidth: .infinity, minHeight: 26)
                .background(GuideInk.foldBg)
                .overlay(alignment: .top) {
                    if hasTopDivider { GuideInk.foldLine.frame(height: 1) }
                }
                .overlay(alignment: .bottom) {
                    if hasBottomDivider { GuideInk.foldLine.frame(height: 1) }
                }
                .modifier(GuidedCardSideEdges(active: framed))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct GuidedMoreLinesBar: View {
    let label: String
    var framed: Bool = true
    let onExpand: () -> Void

    var body: some View {
        Button(action: onExpand) {
            Text("↕ \(label)")
                .font(Fonts.sans(11.5, .medium))
                .foregroundStyle(GuideInk.muted)
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(GuideInk.strip)
                .overlay(alignment: .top) { GuideInk.hairline.frame(height: 1) }
                .modifier(GuidedCardSideEdges(active: framed))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct GuidedQueuedNotesStrips: View {
    let notes: [QueuedReviewNote]
    let onRemove: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(notes) { note in
                HStack(spacing: 10) {
                    Circle().fill(GuideInk.orange).frame(width: 7, height: 7)
                    Text(note.lineLabel.replacingOccurrences(of: ":", with: " :"))
                        .font(Fonts.mono(11.5, .medium))
                        .foregroundStyle(GuideInk.orangeText)
                    Text("“\(note.text)”")
                        .font(Fonts.sans(13))
                        .foregroundStyle(GuideInk.secondary)
                        .lineLimit(2)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text("Queued")
                        .font(Fonts.sans(11.5))
                        .foregroundStyle(GuideInk.faint)
                    Button { onRemove(note.id) } label: {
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
        .padding(.leading, 22)
        .overlay(alignment: .leading) {
            // Subtle vertical branch rail nesting these notes visibly under the file card above.
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(GuideInk.orange.opacity(0.35))
                .frame(width: 2)
                .padding(.leading, 10)
                .padding(.vertical, 4)
        }
    }
}

/// GitHub-style inline review comment thread displayed directly underneath the commented
/// line or block inside an open diff card.
struct GuidedInlineNotesCard: View {
    let notes: [QueuedReviewNote]
    var framed: Bool = false
    let onReply: (QueuedReviewNote) -> Void
    let onRemove: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(notes.enumerated()), id: \.element.id) { idx, note in
                    if idx > 0 {
                        Rectangle().fill(GuideInk.queuedCardEdge).frame(height: 1)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Circle().fill(GuideInk.orange).frame(width: 6.5, height: 6.5)
                            Text(lineRangePill(for: note))
                                .font(Fonts.mono(11, .medium))
                                .foregroundStyle(GuideInk.orangeText)
                                .padding(.horizontal, 6)
                                .frame(height: 19)
                                .background(GuideInk.orangePillBg, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                            Text("Review note")
                                .font(Fonts.sans(11.5, .medium))
                                .foregroundStyle(GuideInk.muted)
                            Spacer(minLength: 8)
                            Text("Queued")
                                .font(Fonts.sans(11))
                                .foregroundStyle(GuideInk.faint)
                            Button { onReply(note) } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(GuideInk.muted)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Add another note to these lines")
                            Button { onRemove(note.id) } label: {
                                Text("×")
                                    .font(Fonts.sans(13.5))
                                    .foregroundStyle(GuideInk.faint)
                                    .frame(width: 20, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help("Remove review note")
                        }
                        Text(note.text)
                            .font(Fonts.sans(13))
                            .foregroundStyle(GuideInk.ink)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(.horizontal, 13)
            .padding(.vertical, 10)
            .background(GuideInk.queuedCardBg, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(GuideInk.queuedCardEdge, lineWidth: 1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
        }
        .background(GuideInk.canvas)
        .overlay(alignment: .top) { GuideInk.hairline.frame(height: 1).padding(.horizontal, framed ? 1 : 0) }
        .overlay(alignment: .bottom) { GuideInk.hairline.frame(height: 1).padding(.horizontal, framed ? 1 : 0) }
        .modifier(GuidedCardSideEdges(active: framed))
    }

    private func lineRangePill(for note: QueuedReviewNote) -> String {
        note.endLine > note.startLine ? "L\(note.startLine)–\(note.endLine)" : "L\(note.startLine)"
    }
}

/// 1-to-1 State 1 framed Inline Ask Composer (1.5px #3A332E border + 0 2px 0 bottom lip).
struct GuidedInlineAskBox: View {
    let path: String
    let startLine: Int
    let endLine: Int
    let agentName: String
    @Binding var text: String
    var framed: Bool = false
    var autoFocus: Bool = true
    let onCancel: () -> Void
    let onAddToReview: (String) -> Void
    let onAskNow: (String) -> Void

    @FocusState private var focused: Bool

    var body: some View {
        let short = (path as NSString).lastPathComponent
        let rangeText = endLine > startLine ? "\(short) :\(startLine)–\(endLine)" : "\(short) :\(startLine)"
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        VStack(alignment: .leading, spacing: 0) {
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

                TextField("", text: $text, prompt: Text("Describe what to change…").foregroundStyle(GuideInk.faint), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Fonts.sans(13.5))
                    .foregroundStyle(GuideInk.ink)
                    .lineLimit(1...5)
                    .focused($focused)

                HStack(spacing: 8) {
                    Text("⌘↵ to send")
                        .font(Fonts.sans(12))
                        .foregroundStyle(GuideInk.faint)
                    Spacer()
                    Button("Cancel", action: onCancel)
                        .buttonStyle(.plain)
                        .font(Fonts.sans(12.5))
                        .foregroundStyle(GuideInk.muted)
                        .padding(.horizontal, 6)

                    Button("Add to review") {
                        guard !trimmed.isEmpty else { return }
                        onAddToReview(trimmed)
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
                        let note = QueuedReviewNote(path: path, startLine: startLine, endLine: endLine, text: trimmed)
                        onAskNow(QueuedReviewNote.composePrompt([note]))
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
        .background(GuideInk.strip)
        .overlay(alignment: .top) { GuideInk.hairline.frame(height: 1) }
        .overlay(alignment: .bottom) { GuideInk.hairline.frame(height: 1) }
        .modifier(GuidedCardSideEdges(active: framed))
        .onAppear {
            if autoFocus { focused = true }
        }
    }
}

/// Equatable split-diff row (zero hover tracking, zero per-row textSelection overhead).
struct GuidedDiffSplitRow: View, Equatable {
    let pairKey: String
    let revision: Int
    let pair: DiffLayout.Pair
    let styled: [String: AttributedString]
    let gutterWidth: CGFloat
    var framed: Bool = false

    nonisolated static func == (lhs: GuidedDiffSplitRow, rhs: GuidedDiffSplitRow) -> Bool {
        lhs.pairKey == rhs.pairKey
            && lhs.revision == rhs.revision
            && lhs.gutterWidth == rhs.gutterWidth
            && lhs.framed == rhs.framed
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            cell(line: pair.old, old: true)
            GuideInk.hairline.frame(width: 1)
            cell(line: pair.new, old: false)
        }
        .background(GuideInk.canvas)
        .modifier(GuidedCardSideEdges(active: framed))
    }

    private func cell(line: DiffLayout.Line?, old: Bool) -> some View {
        let num = old ? line?.row.oldNumber : line?.row.newNumber
        let text = line.map { styled[$0.key] ?? AttributedString($0.row.text) } ?? AttributedString(" ")
        let kind = line?.row.kind ?? .context
        let fill: Color = if line == nil {
            GuideInk.foldBg
        } else if kind == .add {
            GuideInk.diffAddBg
        } else if kind == .remove {
            GuideInk.diffRemoveBg
        } else {
            .clear
        }
        return HStack(alignment: .top, spacing: 0) {
            Text(num.map(String.init) ?? "")
                .foregroundStyle(GuideInk.lineNum)
                .frame(width: gutterWidth, alignment: .trailing)
                .padding(.trailing, 8)
            Text(text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
        }
        .font(Fonts.mono(11.5))
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(fill)
    }
}

// MARK: - Guided File Diff Card (Paired Chapters — Equatable, Zero clipShape)

struct GuidedFileDiffCard: View, Equatable {
    @Environment(AgentsStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: Session
    let change: WorkspaceChange
    let scope: DiffScope
    let isReviewed: Bool
    let fileNotes: [QueuedReviewNote]
    let reread: Int
    let cache: GuidedDiffCache
    var scroll: GuideScrollTracker? = nil
    var chapterID: String? = nil
    let agentName: String
    let spotlight: ReviewLink?
    var forceSplit = false
    var initialAsk: (start: Int, end: Int, draft: String)? = nil
    let onToggleReviewed: () -> Void
    let onAddNote: (Int, Int, String) -> Void
    let onRemoveNote: (String) -> Void
    let onUndoSucceeded: () -> Void
    let onAskNow: (String) -> Void

    @State private var confirmUndoFile = false
    @State private var undoError: String?
    @State private var askRange: (start: Int, end: Int)?
    @State private var askText = ""
    @State private var seededInitialAsk = false
    @State private var localSplit = false
    @State private var visibleLimit = GuidedFileDiffCard.initialPreviewLines
    @State private var cardRect: CGRect = .zero

    private static let initialPreviewLines = 45
    private static let expandStepLines = 120

    nonisolated static func == (lhs: GuidedFileDiffCard, rhs: GuidedFileDiffCard) -> Bool {
        lhs.session.id == rhs.session.id
            && lhs.change == rhs.change
            && lhs.scope == rhs.scope
            && lhs.isReviewed == rhs.isReviewed
            && lhs.fileNotes == rhs.fileNotes
            && lhs.reread == rhs.reread
            && lhs.chapterID == rhs.chapterID
            && lhs.agentName == rhs.agentName
            && lhs.spotlight == rhs.spotlight
            && lhs.forceSplit == rhs.forceSplit
            && lhs.initialAsk?.start == rhs.initialAsk?.start
            && lhs.initialAsk?.end == rhs.initialAsk?.end
            && lhs.initialAsk?.draft == rhs.initialAsk?.draft
    }

    private var isSplit: Bool { forceSplit || localSplit }

    var body: some View {
        let slot = cache.slot(for: change.path)
        Group {
            if isReviewed {
                GuidedFoldedStrip(
                    change: change,
                    scope: scope,
                    isSplit: isSplit,
                    fileNotes: fileNotes,
                    onToggleReviewed: onToggleReviewed,
                    onOpenInEditor: { EditorOpener.open(folder: session.cwd, file: change.path, with: openWindow) },
                    onToggleSplit: toggleSplit,
                    onExpandUnchanged: expandAllFolds,
                    onUndoFile: { confirmUndoFile = true },
                    onRemoveNote: onRemoveNote
                )
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named("guide-content"))
                } action: { rect in
                    if let chapterID {
                        scroll?.registerCard(section: chapterID, path: change.path, rect: rect, collapsed: true)
                    }
                }
            } else {
                expandedCard(slot: slot)
            }
        }
        .onAppear {
            localSplit = cache.splitFiles.contains(change.path)
            if !seededInitialAsk, let initialAsk {
                seededInitialAsk = true
                askRange = (initialAsk.start, initialAsk.end)
                askText = initialAsk.draft
            }
        }
        .task(id: "\(session.id)\0\(scope.rawValue)\0\(change.path)\0\(isReviewed)\0\(reread)") {
            guard !isReviewed else { return }
            _ = await cache.load(path: change.path, store: store, session: session.id, scope: scope)
        }
        .alert("Undo all changes in \((change.path as NSString).lastPathComponent)?", isPresented: $confirmUndoFile) {
            Button("Undo file changes", role: .destructive) { revertFile() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This reverts uncommitted edits to \(change.path). It cannot be undone.")
        }
    }

    private func toggleSplit() {
        if cache.splitFiles.contains(change.path) {
            cache.splitFiles.remove(change.path)
            localSplit = false
        } else {
            cache.splitFiles.insert(change.path)
            localSplit = true
        }
    }

    private func expandAllFolds() {
        Task {
            if let updated = await cache.expandAllFolds(in: change.path, store: store, session: session.id) {
                visibleLimit = max(visibleLimit, updated.items.count)
            }
        }
    }

    private func toggleAskOnBestHunk(diff: GuidedDiffCache.LoadedDiff?) {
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

    private func expandedCard(slot: GuidedDiffSlot) -> some View {
        let diff = slot.diff
        let spotlightHunk = spotlight.flatMap { lnk in
            diff.flatMap { DiffHunk.matching(startLine: lnk.startLine, endLine: lnk.endLine, in: $0.hunks) }
        }
        let overflowNotes: [QueuedReviewNote] = {
            guard let diff, !isSplit, !diff.items.isEmpty else { return fileNotes }
            let bounds = GuidedDiffHelpers.spotlightBounds(items: diff.items, spotlight: spotlight, spotlightHunk: spotlightHunk)
            let askInsertAfterIndex = GuidedDiffHelpers.askInsertAfterIndex(items: diff.items, askRange: askRange)
            let visibleRange = inlineVisibleRange(total: diff.items.count, firstSpotlightIndex: bounds.first, askInsertAfterIndex: askInsertAfterIndex)
            return GuidedDiffHelpers.noteInsertGroups(items: diff.items, notes: fileNotes, visibleRange: visibleRange).overflow
        }()

        return VStack(alignment: .leading, spacing: 6) {
            VStack(alignment: .leading, spacing: 0) {
                StickyFileCardHeader(scroll: scroll, cardRect: cardRect) {
                    GuidedCardTopHeader(
                        change: change,
                        scope: scope,
                        isSplit: isSplit,
                        askActive: askRange != nil,
                        onAsk: { toggleAskOnBestHunk(diff: diff) },
                        onToggleReviewed: onToggleReviewed,
                        onOpenInEditor: { EditorOpener.open(folder: session.cwd, file: change.path, with: openWindow) },
                        onToggleSplit: toggleSplit,
                        onExpandUnchanged: expandAllFolds,
                        onUndoFile: { confirmUndoFile = true }
                    )
                }
                .zIndex(10)

                if let undoError {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(GuideInk.red)
                        Text(undoError).font(Fonts.sans(12)).foregroundStyle(GuideInk.red)
                        Spacer()
                        Button("Dismiss") { self.undoError = nil }.buttonStyle(.plain).font(Fonts.sans(11.5)).foregroundStyle(GuideInk.muted)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Palette.errorWash)
                    .modifier(GuidedCardSideEdges())
                }

                if let diff {
                    if diff.items.isEmpty {
                        Text(diff.truncated ? "This diff is too large to show." : "No line changes: a binary file, or only its mode changed.")
                            .font(Fonts.sans(12.5))
                            .foregroundStyle(GuideInk.muted)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(GuideInk.canvas)
                            .modifier(GuidedCardSideEdges())
                    } else if isSplit {
                        splitBody(diff: diff, revision: slot.revision)
                    } else {
                        inlineBody(diff: diff, revision: slot.revision, spotlight: spotlight, spotlightHunk: spotlightHunk)
                    }
                    if diff.truncated, !diff.items.isEmpty {
                        Text("The rest of this diff is too large to show.")
                            .font(Fonts.sans(12))
                            .foregroundStyle(GuideInk.muted)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(GuideInk.canvas)
                            .modifier(GuidedCardSideEdges())
                    }
                } else if let err = slot.error {
                    Text(err)
                        .font(Fonts.sans(12.5))
                        .foregroundStyle(GuideInk.red)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(GuideInk.canvas)
                        .modifier(GuidedCardSideEdges())
                } else {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading diff…").font(Fonts.sans(12)).foregroundStyle(GuideInk.muted)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(GuideInk.canvas)
                    .modifier(GuidedCardSideEdges())
                }

                GuidedCardBottomCap()
            }
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("guide-content"))
            } action: { rect in
                if abs(rect.minY - cardRect.minY) > 0.5 || abs(rect.height - cardRect.height) > 0.5 {
                    cardRect = rect
                }
                if let chapterID {
                    scroll?.registerCard(section: chapterID, path: change.path, rect: rect, collapsed: false)
                }
            }

            if !overflowNotes.isEmpty {
                GuidedQueuedNotesStrips(notes: overflowNotes, onRemove: onRemoveNote)
            }
        }
    }

    private func inlineVisibleRange(total: Int, firstSpotlightIndex: Int?, askInsertAfterIndex: Int?) -> Range<Int> {
        if total <= visibleLimit { return 0..<total }
        let anchor = firstSpotlightIndex ?? askInsertAfterIndex ?? 0
        let start = max(0, min(anchor - 10, total - visibleLimit))
        let end = min(total, start + visibleLimit)
        return start..<end
    }

    private func inlineBody(
        diff: GuidedDiffCache.LoadedDiff,
        revision: Int,
        spotlight: ReviewLink?,
        spotlightHunk: DiffHunk?
    ) -> some View {
        let numWidth: CGFloat = CGFloat(max(3, diff.digits)) * 8 + 10
        let bounds = GuidedDiffHelpers.spotlightBounds(items: diff.items, spotlight: spotlight, spotlightHunk: spotlightHunk)
        let firstSpotlightIndex = bounds.first
        let lastSpotlightIndex = bounds.last
        let askInsertAfterIndex = GuidedDiffHelpers.askInsertAfterIndex(items: diff.items, askRange: askRange)

        let total = diff.items.count
        let visibleRange = inlineVisibleRange(total: total, firstSpotlightIndex: firstSpotlightIndex, askInsertAfterIndex: askInsertAfterIndex)
        let hiddenBefore = visibleRange.lowerBound
        let hiddenAfter = total - visibleRange.upperBound
        let noteLayout = GuidedDiffHelpers.noteInsertGroups(items: diff.items, notes: fileNotes, visibleRange: visibleRange)
        let commentedRanges = GuidedDiffHelpers.commentedRanges(for: fileNotes)
        let segments = GuidedDiffSegment.build(
            range: visibleRange,
            firstSpotlightIndex: firstSpotlightIndex,
            askInsertAfterIndex: askInsertAfterIndex,
            noteInsertGroups: noteLayout.inline
        )

        return LazyVStack(alignment: .leading, spacing: 0) {
            if hiddenBefore > 0 {
                GuidedMoreLinesBar(label: "Show \(hiddenBefore) earlier lines", framed: true) {
                    visibleLimit = max(visibleLimit + Self.expandStepLines, total)
                }
            }

            ForEach(segments) { seg in
                switch seg.kind {
                case .spotlightHeader:
                    if let spotlight {
                        GuidedSpotlightHeaderBar(
                            spotlight: spotlight,
                            hunk: spotlightHunk,
                            scope: scope,
                            embedded: false,
                            framed: true,
                            onUndoHunk: revertHunk
                        )
                    }
                case .chunk(let chunkRange):
                    GuidedDiffChunkView(
                        diff: diff,
                        revision: revision,
                        range: chunkRange,
                        fullVisibleRange: visibleRange,
                        spotlight: spotlight,
                        spotlightHunk: spotlightHunk,
                        firstSpotlightIndex: firstSpotlightIndex,
                        lastSpotlightIndex: lastSpotlightIndex,
                        askRange: askRange,
                        askInsertAfterIndex: askInsertAfterIndex,
                        commentedRanges: commentedRanges,
                        numWidth: numWidth,
                        signWidth: 17,
                        hPad: 24,
                        codeFontSize: 12,
                        framed: true,
                        onSelectLines: { startLine, endLine in
                            askRange = (startLine, endLine)
                        },
                        onExpandFold: { fold in
                            Task {
                                if let updated = await cache.expandFold(fold, in: change.path, store: store, session: session.id) {
                                    visibleLimit = max(visibleLimit, updated.items.count)
                                }
                            }
                        }
                    )
                case .inlineNotes(_, let lineNotes):
                    GuidedInlineNotesCard(
                        notes: lineNotes,
                        framed: true,
                        onReply: { note in
                            askRange = (note.startLine, note.endLine)
                        },
                        onRemove: onRemoveNote
                    )
                case .inlineAsk:
                    if let range = askRange {
                        GuidedInlineAskBox(
                            path: change.path,
                            startLine: range.start,
                            endLine: range.end,
                            agentName: agentName,
                            text: $askText,
                            framed: true,
                            autoFocus: initialAsk == nil,
                            onCancel: {
                                askRange = nil
                                askText = ""
                            },
                            onAddToReview: { trimmed in
                                onAddNote(range.start, range.end, trimmed)
                                askText = ""
                                askRange = nil
                            },
                            onAskNow: { prompt in
                                askText = ""
                                askRange = nil
                                onAskNow(prompt)
                            }
                        )
                    }
                }
            }

            if hiddenAfter > 0 {
                let nextCount = hiddenAfter <= 180 ? hiddenAfter : min(Self.expandStepLines, hiddenAfter)
                let label = nextCount == hiddenAfter
                    ? "Show \(hiddenAfter) more lines"
                    : "Show \(nextCount) more of \(hiddenAfter) lines"
                GuidedMoreLinesBar(label: label, framed: true) {
                    visibleLimit += (hiddenAfter <= 180 ? hiddenAfter : Self.expandStepLines)
                }
            }
        }
    }

    private func splitBody(diff: GuidedDiffCache.LoadedDiff, revision: Int) -> some View {
        let splitItems = cache.splitItems(for: change.path)
        let gutterWidth = CGFloat(diff.digits) * 7.0 + 10
        let total = splitItems.count
        let visibleCount = min(total, visibleLimit)
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(0..<visibleCount, id: \.self) { idx in
                switch splitItems[idx] {
                case .fold(let fold):
                    GuidedFoldRow(fold: fold, framed: true) {
                        Task {
                            if let updated = await cache.expandFold(fold, in: change.path, store: store, session: session.id) {
                                visibleLimit = max(visibleLimit, updated.items.count)
                            }
                        }
                    }
                case .pair(let pair):
                    GuidedDiffSplitRow(
                        pairKey: pair.key,
                        revision: revision,
                        pair: pair,
                        styled: diff.styled,
                        gutterWidth: gutterWidth,
                        framed: true
                    )
                    .equatable()
                }
            }
            if total > visibleCount {
                let remaining = total - visibleCount
                GuidedMoreLinesBar(label: "Show \(remaining) more lines", framed: true) {
                    visibleLimit += max(Self.expandStepLines, remaining <= 180 ? remaining : Self.expandStepLines)
                }
            }
        }
    }

    private func revertHunk(_ hunk: DiffHunk) {
        undoError = nil
        Task {
            do {
                try await store.undoChange(session: session.id, path: change.path, undo: hunk.undoChange)
                cache.invalidate(change.path)
                onUndoSucceeded()
                _ = await cache.load(path: change.path, store: store, session: session.id, scope: scope)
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
                onUndoSucceeded()
            } catch {
                undoError = error.localizedDescription
            }
        }
    }
}

// MARK: - 120fps Equatable Diff Line Row
// Zero .onHover tracking areas, zero per-row .textSelection NSViews, zero
// .fixedSize multi-pass layout, and O(1) Equatable diffing by lineKey + revision.

struct GuidedDiffLineRow: View, Equatable {
    let lineKey: String
    let revision: Int
    let highlightToken: String
    let lineNum: Int?
    let targetLine: Int?
    let kind: DiffRow.Kind
    let rawText: String
    let styledText: AttributedString
    let inSpotlight: Bool
    let inAskSelection: Bool
    let startsBlock: Bool
    let endsBlock: Bool
    let framed: Bool
    let numWidth: CGFloat
    let signWidth: CGFloat
    let hPad: CGFloat
    let codeFontSize: CGFloat
    let onAskLine: (Int) -> Void

    nonisolated static func == (lhs: GuidedDiffLineRow, rhs: GuidedDiffLineRow) -> Bool {
        lhs.lineKey == rhs.lineKey
            && lhs.revision == rhs.revision
            && lhs.highlightToken == rhs.highlightToken
            && lhs.inSpotlight == rhs.inSpotlight
            && lhs.inAskSelection == rhs.inAskSelection
            && lhs.startsBlock == rhs.startsBlock
            && lhs.endsBlock == rhs.endsBlock
            && lhs.framed == rhs.framed
            && lhs.numWidth == rhs.numWidth
            && lhs.signWidth == rhs.signWidth
            && lhs.hPad == rhs.hPad
            && lhs.codeFontSize == rhs.codeFontSize
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if let targetLine {
                Button {
                    onAskLine(targetLine)
                } label: {
                    Text(lineNum.map(String.init) ?? "")
                        .foregroundStyle(numColor)
                        .frame(width: numWidth, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } else {
                Text(lineNum.map(String.init) ?? "")
                    .foregroundStyle(numColor)
                    .frame(width: numWidth, alignment: .leading)
            }

            Text(marker)
                .foregroundStyle(signColor)
                .frame(width: signWidth, alignment: .leading)

            Text(styledText)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(Fonts.mono(codeFontSize))
        .padding(.horizontal, hPad)
        .padding(.vertical, 3)
        .background(rowFill)
        .overlay(alignment: .leading) {
            if let barColor = leftAccentColor {
                barColor.frame(width: leftAccentWidth).padding(.leading, framed ? 1 : 0)
            }
        }
        .padding(.top, startsBlock ? 6 : 0)
        .padding(.bottom, endsBlock ? 6 : 0)
        .background(blockGround)
        .overlay(alignment: .leading) {
            if inSpotlight && (startsBlock || endsBlock) {
                GuideInk.orange.frame(width: 3).padding(.leading, framed ? 1 : 0)
            }
        }
        .modifier(GuidedCardSideEdges(active: framed))
        .contextMenu {
            if let targetLine {
                Button("Ask about line \(targetLine)") { onAskLine(targetLine) }
            }
            Button("Copy line") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(rawText, forType: .string)
            }
        }
    }

    private var numColor: Color {
        if inAskSelection { return GuideInk.orangeText }
        switch kind {
        case .add: return GuideInk.lineNumAdd
        case .remove: return GuideInk.lineNumRem
        default: return GuideInk.lineNum
        }
    }

    private var signColor: Color {
        if inAskSelection { return GuideInk.orange }
        switch kind {
        case .add: return GuideInk.green
        case .remove: return GuideInk.red
        default: return .clear
        }
    }

    private var marker: String {
        switch kind {
        case .add: "+"
        case .remove: "−"
        default: ""
        }
    }

    private var leftAccentColor: Color? {
        if inSpotlight || inAskSelection { return GuideInk.orange }
        switch kind {
        case .add: return GuideInk.green
        case .remove: return GuideInk.red
        default: return nil
        }
    }

    private var leftAccentWidth: CGFloat {
        inSpotlight ? 3 : 2.5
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

    private var blockGround: Color {
        if inSpotlight && (startsBlock || endsBlock) {
            return GuideInk.spotlightBg
        }
        return GuideInk.canvas
    }
}

// MARK: - Native CoreText Diff Chunk Renderer (Locked 120fps, 60-Row Virtualized Chunks)

struct GuidedDiffSegment: Identifiable {
    enum Kind {
        case chunk(Range<Int>)
        case spotlightHeader
        case inlineNotes(Int, [QueuedReviewNote])
        case inlineAsk
    }

    let id: String
    let kind: Kind

    static let chunkSize = 60

    static func build(
        range: Range<Int>,
        firstSpotlightIndex: Int?,
        askInsertAfterIndex: Int?,
        noteInsertGroups: [(afterIndex: Int, notes: [QueuedReviewNote])] = []
    ) -> [GuidedDiffSegment] {
        guard !range.isEmpty else { return [] }
        var out: [GuidedDiffSegment] = []
        var cursor = range.lowerBound

        func emitChunks(from start: Int, to end: Int) {
            var pos = start
            while pos < end {
                let next = min(pos + chunkSize, end)
                out.append(GuidedDiffSegment(id: "c:\(pos)-\(next)", kind: .chunk(pos..<next)))
                pos = next
            }
        }

        // Collect structural split points inside `range` in ascending order:
        // - Spotlight header sits BEFORE `firstSpotlightIndex` (priority 0).
        // - Inline review comments sit AFTER `afterIndex` (priority 1).
        // - Inline Ask box sits AFTER `askInsertAfterIndex` (priority 2).
        enum Event {
            case spotlight(Int)
            case notesAfter(Int, [QueuedReviewNote])
            case askAfter(Int)
        }
        var events: [Event] = []
        if let s = firstSpotlightIndex, range.contains(s) { events.append(.spotlight(s)) }
        for group in noteInsertGroups where range.contains(group.afterIndex) && !group.notes.isEmpty {
            events.append(.notesAfter(group.afterIndex, group.notes))
        }
        if let a = askInsertAfterIndex, range.contains(a) { events.append(.askAfter(a)) }
        events.sort { lhs, rhs in
            let lPos: (Int, Int) = switch lhs {
            case .spotlight(let i): (i, 0)
            case .notesAfter(let i, _): (i, 1)
            case .askAfter(let i): (i, 2)
            }
            let rPos: (Int, Int) = switch rhs {
            case .spotlight(let i): (i, 0)
            case .notesAfter(let i, _): (i, 1)
            case .askAfter(let i): (i, 2)
            }
            return lPos < rPos
        }

        for event in events {
            switch event {
            case .spotlight(let idx):
                if cursor < idx { emitChunks(from: cursor, to: idx) }
                out.append(GuidedDiffSegment(id: "sp:\(idx)", kind: .spotlightHeader))
                cursor = idx
            case .notesAfter(let idx, let notes):
                let end = min(idx + 1, range.upperBound)
                if cursor < end { emitChunks(from: cursor, to: end) }
                out.append(GuidedDiffSegment(id: "notes:\(idx):\(notes.map(\.id).joined(separator: ","))", kind: .inlineNotes(idx, notes)))
                cursor = end
            case .askAfter(let idx):
                let end = min(idx + 1, range.upperBound)
                if cursor < end { emitChunks(from: cursor, to: end) }
                out.append(GuidedDiffSegment(id: "ask:\(idx)", kind: .inlineAsk))
                cursor = end
            }
        }
        if cursor < range.upperBound {
            emitChunks(from: cursor, to: range.upperBound)
        }
        return out
    }
}

struct GuidedDiffChunkView: NSViewRepresentable {
    let diff: GuidedDiffCache.LoadedDiff
    let revision: Int
    let range: Range<Int>
    let fullVisibleRange: Range<Int>
    let spotlight: ReviewLink?
    let spotlightHunk: DiffHunk?
    let firstSpotlightIndex: Int?
    let lastSpotlightIndex: Int?
    let askRange: (start: Int, end: Int)?
    let askInsertAfterIndex: Int?
    var commentedRanges: [ClosedRange<Int>] = []
    let numWidth: CGFloat
    let signWidth: CGFloat
    let hPad: CGFloat
    let codeFontSize: CGFloat
    let framed: Bool
    let onSelectLines: (Int, Int) -> Void
    let onExpandFold: (DiffLayout.Fold) -> Void

    func makeNSView(context: Context) -> GuidedDiffChunkNSView {
        let view = GuidedDiffChunkNSView()
        apply(to: view)
        return view
    }

    func updateNSView(_ nsView: GuidedDiffChunkNSView, context: Context) {
        apply(to: nsView)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: GuidedDiffChunkNSView, context: Context) -> CGSize? {
        let width = max(proposal.width ?? 600, 140)
        apply(to: nsView)
        let height = nsView.measureHeight(forWidth: width)
        return CGSize(width: width, height: height)
    }

    private func apply(to view: GuidedDiffChunkNSView) {
        view.configure(
            diff: diff,
            revision: revision,
            range: range,
            fullVisibleRange: fullVisibleRange,
            spotlight: spotlight,
            spotlightHunk: spotlightHunk,
            firstSpotlightIndex: firstSpotlightIndex,
            lastSpotlightIndex: lastSpotlightIndex,
            askRange: askRange,
            askInsertAfterIndex: askInsertAfterIndex,
            commentedRanges: commentedRanges,
            numWidth: numWidth,
            signWidth: signWidth,
            hPad: hPad,
            codeFontSize: codeFontSize,
            framed: framed,
            onSelectLines: onSelectLines,
            onExpandFold: onExpandFold
        )
    }
}

@MainActor
final class GuidedDiffChunkNSView: NSView {
    private struct PaletteColors {
        let canvas: CGColor
        let foldBg: CGColor
        let foldLine: CGColor
        let cardEdge: CGColor
        let ink: NSColor
        let faint: NSColor
        let lineNum: NSColor
        let lineNumAdd: NSColor
        let lineNumRem: NSColor
        let green: NSColor
        let red: NSColor
        let orange: NSColor
        let orangeText: NSColor
        let spotlightBg: CGColor
        let askLineBg: CGColor
        let commentedBg: CGColor
        let orangeSoftBar: CGColor
        let diffAddBg: CGColor
        let diffAddSpotlightBg: CGColor
        let diffRemoveBg: CGColor
        let diffAddWordBg: CGColor
        let diffAddWordInk: NSColor
        let diffRemoveWordBg: CGColor
        let diffRemoveWordInk: NSColor
        let tokenHighlightBg: CGColor
        let tokenHighlightInk: NSColor
        let codeComment: NSColor
        let codeString: NSColor
        let codeNumber: NSColor
        let codeKeyword: NSColor
        let codeType: NSColor
        let codeFunction: NSColor
        let codeProperty: NSColor

        static let light = PaletteColors(dark: false)
        static let dark = PaletteColors(dark: true)

        private init(dark: Bool) {
            func c(_ l: UInt32, _ d: UInt32) -> NSColor { NSColor(rgb: dark ? d : l) }
            canvas = c(0xFFFFFF, 0x0D0D0D).cgColor
            foldBg = c(0xFCFBFA, 0x100F0E).cgColor
            foldLine = c(0xF2EFEA, 0x1E1C1A).cgColor
            cardEdge = c(0xE6E1DB, 0x2B2825).cgColor
            ink = c(0x141210, 0xF2F0ED)
            faint = c(0x96908A, 0x75706A)
            lineNum = c(0xC4BDB4, 0x5A5550)
            lineNumAdd = c(0x72B890, 0x4E946C)
            lineNumRem = c(0xD89898, 0xA86062)
            green = c(0x12A66A, 0x2BC784)
            red = c(0xD64545, 0xF06666)
            orange = c(0xFF5F1F, 0xFF753B)
            orangeText = c(0xC2451A, 0xFF9868)
            spotlightBg = c(0xFFF9F2, 0x1F1610).cgColor
            askLineBg = c(0xFFF4E8, 0x2A1C12).cgColor
            commentedBg = c(0xFFFBF5, 0x1C140E).cgColor
            orangeSoftBar = c(0xFF8B5C, 0xD46B3E).cgColor
            diffAddBg = c(0xECF9F1, 0x12261B).cgColor
            diffAddSpotlightBg = c(0xEAF7EE, 0x142A1E).cgColor
            diffRemoveBg = c(0xFEF0F0, 0x2A1416).cgColor
            diffAddWordBg = c(0xC2ECD2, 0x1F5134).cgColor
            diffAddWordInk = c(0x0F4A2D, 0xB8F0CE)
            diffRemoveWordBg = c(0xF8C9CB, 0x5C2427).cgColor
            diffRemoveWordInk = c(0x5E2424, 0xFFC8CA)
            tokenHighlightBg = c(0xFFE1C6, 0x5A2E14).cgColor
            tokenHighlightInk = c(0x9E380B, 0xFFB085)
            codeComment = c(0x8A8D94, 0x6E727B)
            codeString = c(0x1C7F4B, 0x7FD3A0)
            codeNumber = c(0xB25A12, 0xF2A867)
            codeKeyword = c(0x8E3BB8, 0xD19AF5)
            codeType = c(0x1F5FB8, 0x8DB8F5)
            codeFunction = c(0x8A6100, 0xE8D08A)
            codeProperty = c(0x0E6F8A, 0x86D1E3)
        }

        func tokenColor(_ token: CodeHighlighter.Token) -> NSColor {
            switch token {
            case .comment: codeComment
            case .string: codeString
            case .number: codeNumber
            case .keyword: codeKeyword
            case .type: codeType
            case .function: codeFunction
            case .property: codeProperty
            }
        }
    }

    private struct HighlightRectSpan {
        let location: Int
        let length: Int
        let color: CGColor
    }

    private enum MeasuredKind {
        case fold(DiffLayout.Fold, topDivider: Bool, bottomDivider: Bool, labelLine: CTLine, labelWidth: CGFloat)
        case line(
            lineNumLine: CTLine?,
            lineNumActiveLine: CTLine?,
            markerLine: CTLine?,
            targetLine: Int?,
            kind: DiffRow.Kind,
            rawText: String,
            inSpotlight: Bool,
            inAsk: Bool,
            inCommented: Bool,
            ctLines: [CTLine],
            highlights: [HighlightRectSpan]
        )
    }

    private struct MeasuredRow {
        let y: CGFloat
        let height: CGFloat
        let topPad: CGFloat
        let bottomPad: CGFloat
        let kind: MeasuredKind
    }

    private struct ConfigKey: Equatable {
        let revision: Int
        let rangeStart: Int
        let rangeEnd: Int
        let fullStart: Int
        let fullEnd: Int
        let spotlight: ReviewLink?
        let firstSpotlightIndex: Int?
        let lastSpotlightIndex: Int?
        let askStart: Int?
        let askEnd: Int?
        let askInsertAfterIndex: Int?
        let commentedBounds: [Int]
        let numWidth: CGFloat
        let signWidth: CGFloat
        let hPad: CGFloat
        let codeFontSize: CGFloat
        let framed: Bool
    }

    private var diff: GuidedDiffCache.LoadedDiff?
    private var range: Range<Int> = 0..<0
    private var fullVisibleRange: Range<Int> = 0..<0
    private var spotlight: ReviewLink?
    private var spotlightHunk: DiffHunk?
    private var firstSpotlightIndex: Int?
    private var lastSpotlightIndex: Int?
    private var askRange: (start: Int, end: Int)?
    private var askInsertAfterIndex: Int?
    private var commentedRanges: [ClosedRange<Int>] = []
    private var numWidth: CGFloat = 34
    private var signWidth: CGFloat = 17
    private var hPad: CGFloat = 26
    private var codeFontSize: CGFloat = 12
    private var framed: Bool = false
    private var onSelectLines: ((Int, Int) -> Void)?
    private var onExpandFold: ((DiffLayout.Fold) -> Void)?

    private var configKey: ConfigKey?
    private var cachedWidth: CGFloat = 0
    private var cachedDark: Bool?
    private var cachedRows: [MeasuredRow] = []
    private var cachedHeight: CGFloat = 0
    private var cachedAscent: CGFloat = 11
    private var cachedLineHeight: CGFloat = 16
    private var cachedFoldAscent: CGFloat = 9
    private var cachedFoldLineHeight: CGFloat = 13

    private var hoverTrackingArea: NSTrackingArea?
    private var hoveredRowIndex: Int?
    private var pointerInGutter = false
    private var dragAnchorLine: Int?
    private var dragCurrentLine: Int?

    private static var monoFontCache: [CGFloat: NSFont] = [:]
    private static let foldFont = NSFont.systemFont(ofSize: 11, weight: .regular)

    private static func monoFont(size: CGFloat) -> NSFont {
        if let existing = monoFontCache[size] { return existing }
        let font = NSFont(name: "Google Sans Code", size: size)
            ?? NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        monoFontCache[size] = font
        return font
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        cachedDark = nil
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = hoverTrackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    func configure(
        diff: GuidedDiffCache.LoadedDiff,
        revision: Int,
        range: Range<Int>,
        fullVisibleRange: Range<Int>,
        spotlight: ReviewLink?,
        spotlightHunk: DiffHunk?,
        firstSpotlightIndex: Int?,
        lastSpotlightIndex: Int?,
        askRange: (start: Int, end: Int)?,
        askInsertAfterIndex: Int?,
        commentedRanges: [ClosedRange<Int>],
        numWidth: CGFloat,
        signWidth: CGFloat,
        hPad: CGFloat,
        codeFontSize: CGFloat,
        framed: Bool,
        onSelectLines: @escaping (Int, Int) -> Void,
        onExpandFold: @escaping (DiffLayout.Fold) -> Void
    ) {
        self.onSelectLines = onSelectLines
        self.onExpandFold = onExpandFold
        let commentedBounds = commentedRanges.flatMap { [$0.lowerBound, $0.upperBound] }
        let nextKey = ConfigKey(
            revision: revision,
            rangeStart: range.lowerBound,
            rangeEnd: range.upperBound,
            fullStart: fullVisibleRange.lowerBound,
            fullEnd: fullVisibleRange.upperBound,
            spotlight: spotlight,
            firstSpotlightIndex: firstSpotlightIndex,
            lastSpotlightIndex: lastSpotlightIndex,
            askStart: askRange?.start,
            askEnd: askRange?.end,
            askInsertAfterIndex: askInsertAfterIndex,
            commentedBounds: commentedBounds,
            numWidth: numWidth,
            signWidth: signWidth,
            hPad: hPad,
            codeFontSize: codeFontSize,
            framed: framed
        )
        guard configKey != nextKey else { return }
        self.configKey = nextKey
        self.diff = diff
        self.range = range
        self.fullVisibleRange = fullVisibleRange
        self.spotlight = spotlight
        self.spotlightHunk = spotlightHunk
        self.firstSpotlightIndex = firstSpotlightIndex
        self.lastSpotlightIndex = lastSpotlightIndex
        self.askRange = askRange
        self.askInsertAfterIndex = askInsertAfterIndex
        self.commentedRanges = commentedRanges
        self.numWidth = numWidth
        self.signWidth = signWidth
        self.hPad = hPad
        self.codeFontSize = codeFontSize
        self.framed = framed
        self.cachedWidth = 0
        self.cachedDark = nil
        self.needsDisplay = true
    }

    private var currentIsDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    func measureHeight(forWidth width: CGFloat) -> CGFloat {
        ensureLayout(width: width, dark: currentIsDark)
        return cachedHeight
    }

    private func ensureLayout(width: CGFloat, dark: Bool) {
        let clampedW = max(width, 140)
        if abs(cachedWidth - clampedW) < 0.5 && cachedDark == dark {
            return
        }
        cachedWidth = clampedW
        cachedDark = dark
        cachedRows.removeAll(keepingCapacity: true)

        guard let diff, !range.isEmpty else {
            cachedHeight = 0
            return
        }

        let colors = dark ? PaletteColors.dark : PaletteColors.light
        let mono = Self.monoFont(size: codeFontSize)
        let ascent = ceil(CTFontGetAscent(mono))
        let descent = ceil(CTFontGetDescent(mono))
        let leading = ceil(CTFontGetLeading(mono))
        let lineH = max(ceil(ascent + descent + leading), codeFontSize + 4)
        cachedAscent = ascent
        cachedLineHeight = lineH

        let fAscent = ceil(CTFontGetAscent(Self.foldFont))
        let fDescent = ceil(CTFontGetDescent(Self.foldFont))
        cachedFoldAscent = fAscent
        cachedFoldLineHeight = ceil(fAscent + fDescent)

        let codeX = hPad + numWidth + signWidth
        let codeMaxW = max(clampedW - codeX - hPad, 60)
        let highlightToken = spotlight?.highlight ?? ""

        var y: CGFloat = 0
        cachedRows.reserveCapacity(range.count)

        for idx in range {
            guard idx < diff.items.count else { break }
            let item = diff.items[idx]
            switch item {
            case .fold(let fold):
                let label = "↕ \(fold.count) unchanged \(fold.count == 1 ? "line" : "lines")"
                let attr = NSAttributedString(string: label, attributes: [
                    .font: Self.foldFont,
                    .foregroundColor: colors.faint,
                ])
                let ctLine = CTLineCreateWithAttributedString(attr)
                let labelW = CGFloat(CTLineGetTypographicBounds(ctLine, nil, nil, nil))
                let rowH: CGFloat = 26
                cachedRows.append(MeasuredRow(
                    y: y,
                    height: rowH,
                    topPad: 0,
                    bottomPad: 0,
                    kind: .fold(
                        fold,
                        topDivider: idx > fullVisibleRange.lowerBound,
                        bottomDivider: idx < fullVisibleRange.upperBound - 1,
                        labelLine: ctLine,
                        labelWidth: labelW
                    )
                ))
                y += rowH

            case .line(let line):
                let kind = line.row.kind
                let lineNum = kind == .remove ? line.row.oldNumber : line.row.newNumber
                let targetLine = line.row.newNumber ?? line.row.oldNumber
                let inSpotlight = GuidedDiffHelpers.isLineInSpotlight(line: line, spotlight: spotlight, spotlightHunk: spotlightHunk)
                let inAsk = GuidedDiffHelpers.isInAsk(targetLine: targetLine, askRange: askRange)
                let inCommented = GuidedDiffHelpers.isInCommentedRanges(targetLine: targetLine, ranges: commentedRanges)
                let prevIsLine = idx > fullVisibleRange.lowerBound && GuidedDiffHelpers.isLine(diff.items[idx - 1])
                let nextIsLine = idx + 1 < fullVisibleRange.upperBound && GuidedDiffHelpers.isLine(diff.items[idx + 1])
                let startsBlock = !prevIsLine || idx == firstSpotlightIndex || (askInsertAfterIndex != nil && idx == askInsertAfterIndex! + 1)
                let endsBlock = !nextIsLine || idx == lastSpotlightIndex || idx == askInsertAfterIndex || (firstSpotlightIndex != nil && idx + 1 == firstSpotlightIndex!)
                let topPad: CGFloat = startsBlock ? 6 : 0
                let bottomPad: CGFloat = endsBlock ? 6 : 0

                let numColor: NSColor = if inAsk || inCommented {
                    colors.orangeText
                } else if kind == .add {
                    colors.lineNumAdd
                } else if kind == .remove {
                    colors.lineNumRem
                } else {
                    colors.lineNum
                }
                let numLine: CTLine? = lineNum.map { num in
                    let a = NSAttributedString(string: String(num), attributes: [
                        .font: mono,
                        .foregroundColor: numColor,
                    ])
                    return CTLineCreateWithAttributedString(a)
                }
                let numActiveLine: CTLine? = lineNum.map { num in
                    let a = NSAttributedString(string: String(num), attributes: [
                        .font: mono,
                        .foregroundColor: colors.orangeText,
                    ])
                    return CTLineCreateWithAttributedString(a)
                }

                let markerStr: String = kind == .add ? "+" : kind == .remove ? "−" : ""
                let markerLine: CTLine? = markerStr.isEmpty ? nil : {
                    let mColor = inAsk ? colors.orange : (kind == .add ? colors.green : colors.red)
                    let a = NSAttributedString(string: markerStr, attributes: [
                        .font: mono,
                        .foregroundColor: mColor,
                    ])
                    return CTLineCreateWithAttributedString(a)
                }()

                let data = diff.lineData[line.key]
                let displayText = data?.displayText ?? (line.row.text.isEmpty ? " " : line.row.text)
                let nsText = displayText as NSString
                let totalLen = nsText.length
                let attr = NSMutableAttributedString(string: displayText, attributes: [
                    .font: mono,
                    .foregroundColor: colors.ink,
                ])
                if let tokens = data?.tokens {
                    for span in tokens where span.location >= 0 && span.location + span.length <= totalLen {
                        attr.addAttribute(.foregroundColor, value: colors.tokenColor(span.token), range: NSRange(location: span.location, length: span.length))
                    }
                }
                var highlights: [HighlightRectSpan] = []
                if let changed = data?.changed, !changed.isEmpty {
                    let wordBg = kind == .add ? colors.diffAddWordBg : colors.diffRemoveWordBg
                    let wordInk = kind == .add ? colors.diffAddWordInk : colors.diffRemoveWordInk
                    for span in changed where span.location >= 0 && span.location + span.length <= totalLen {
                        attr.addAttribute(.foregroundColor, value: wordInk, range: NSRange(location: span.location, length: span.length))
                        highlights.append(HighlightRectSpan(location: span.location, length: span.length, color: wordBg))
                    }
                }
                if inSpotlight && !highlightToken.isEmpty {
                    let found = nsText.range(of: highlightToken, options: .caseInsensitive)
                    if found.location != NSNotFound && found.length > 0 {
                        attr.addAttribute(.foregroundColor, value: colors.tokenHighlightInk, range: found)
                        highlights.append(HighlightRectSpan(location: found.location, length: found.length, color: colors.tokenHighlightBg))
                    }
                }

                // Wrap into 1..N CTLines using CTTypesetter (fast path: 1 call for lines that fit).
                let typesetter = CTTypesetterCreateWithAttributedString(attr)
                var ctLines: [CTLine] = []
                var offset = 0
                while offset < totalLen {
                    let count = CTTypesetterSuggestLineBreak(typesetter, offset, Double(codeMaxW))
                    let take = max(1, count)
                    let ctLine = CTTypesetterCreateLine(typesetter, CFRange(location: offset, length: take))
                    ctLines.append(ctLine)
                    offset += take
                }
                if ctLines.isEmpty {
                    ctLines.append(CTLineCreateWithAttributedString(attr))
                }

                let bodyH = CGFloat(ctLines.count) * lineH + 6
                let totalH = topPad + bodyH + bottomPad
                cachedRows.append(MeasuredRow(
                    y: y,
                    height: totalH,
                    topPad: topPad,
                    bottomPad: bottomPad,
                    kind: .line(
                        lineNumLine: numLine,
                        lineNumActiveLine: numActiveLine,
                        markerLine: markerLine,
                        targetLine: targetLine,
                        kind: kind,
                        rawText: line.row.text,
                        inSpotlight: inSpotlight,
                        inAsk: inAsk,
                        inCommented: inCommented,
                        ctLines: ctLines,
                        highlights: highlights
                    )
                ))
                y += totalH
            }
        }
        cachedHeight = y
    }

    private func rowIndex(at y: CGFloat) -> Int? {
        var lo = 0
        var hi = cachedRows.count - 1
        while lo <= hi {
            let mid = (lo + hi) >> 1
            let row = cachedRows[mid]
            if y < row.y {
                hi = mid - 1
            } else if y >= row.y + row.height {
                lo = mid + 1
            } else {
                return mid
            }
        }
        return nil
    }

    private func firstVisibleRow(minY: CGFloat) -> Int {
        var lo = 0
        var hi = cachedRows.count
        while lo < hi {
            let mid = (lo + hi) >> 1
            if cachedRows[mid].y + cachedRows[mid].height < minY {
                lo = mid + 1
            } else {
                hi = mid
            }
        }
        return lo
    }

    override func draw(_ dirtyRect: NSRect) {
        let clipRect = dirtyRect.intersection(bounds)
        guard !clipRect.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let dark = currentIsDark
        ensureLayout(width: bounds.width, dark: dark)
        let colors = dark ? PaletteColors.dark : PaletteColors.light

        ctx.setFillColor(colors.canvas)
        ctx.fill(clipRect)

        let fullW = bounds.width
        let leftInset: CGFloat = framed ? 1 : 0
        let codeX = hPad + numWidth + signWidth

        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)

        let activeDragRange: ClosedRange<Int>? = {
            guard let a = dragAnchorLine, let b = dragCurrentLine else { return nil }
            return min(a, b)...max(a, b)
        }()

        var idx = firstVisibleRow(minY: clipRect.minY)
        while idx < cachedRows.count {
            let rowIdx = idx
            let row = cachedRows[idx]
            if row.y > clipRect.maxY { break }
            idx += 1

            switch row.kind {
            case .fold(_, let topDiv, let bottomDiv, let labelLine, let labelW):
                let rect = CGRect(x: 0, y: row.y, width: fullW, height: row.height)
                ctx.setFillColor(colors.foldBg)
                ctx.fill(rect)
                ctx.setFillColor(colors.foldLine)
                if topDiv {
                    ctx.fill(CGRect(x: 0, y: row.y, width: fullW, height: 1))
                }
                if bottomDiv {
                    ctx.fill(CGRect(x: 0, y: row.y + row.height - 1, width: fullW, height: 1))
                }
                let textX = floor((fullW - labelW) * 0.5)
                let textY = row.y + floor((row.height - cachedFoldLineHeight) * 0.5) + cachedFoldAscent
                ctx.textPosition = CGPoint(x: textX, y: textY)
                CTLineDraw(labelLine, ctx)

            case .line(let numLine, let numActiveLine, let markerLine, let targetLine, let kind, _, let inSpotlight, let inAsk, let inCommented, let ctLines, let highlights):
                let inDrag = targetLine.map { activeDragRange?.contains($0) ?? false } ?? false
                let effectiveAsk = inAsk || inDrag
                let isHovered = (hoveredRowIndex == rowIdx) && (targetLine != nil)
                let bodyY = row.y + row.topPad
                let bodyH = row.height - row.topPad - row.bottomPad

                if inSpotlight && (row.topPad > 0 || row.bottomPad > 0) {
                    ctx.setFillColor(colors.spotlightBg)
                    if row.topPad > 0 {
                        ctx.fill(CGRect(x: 0, y: row.y, width: fullW, height: row.topPad))
                    }
                    if row.bottomPad > 0 {
                        ctx.fill(CGRect(x: 0, y: bodyY + bodyH, width: fullW, height: row.bottomPad))
                    }
                    ctx.setFillColor(colors.orange.cgColor)
                    if row.topPad > 0 {
                        ctx.fill(CGRect(x: leftInset, y: row.y, width: 3, height: row.topPad))
                    }
                    if row.bottomPad > 0 {
                        ctx.fill(CGRect(x: leftInset, y: bodyY + bodyH, width: 3, height: row.bottomPad))
                    }
                }

                let fill: CGColor? = if effectiveAsk {
                    colors.askLineBg
                } else if inSpotlight {
                    kind == .add ? colors.diffAddSpotlightBg : kind == .remove ? colors.diffRemoveBg : colors.spotlightBg
                } else if kind == .add {
                    colors.diffAddBg
                } else if kind == .remove {
                    colors.diffRemoveBg
                } else if inCommented {
                    colors.commentedBg
                } else {
                    nil
                }
                if let fill {
                    ctx.setFillColor(fill)
                    ctx.fill(CGRect(x: 0, y: bodyY, width: fullW, height: bodyH))
                }
                if inCommented && !effectiveAsk && (kind == .add || kind == .remove) {
                    // Subtle warm tint on the line-number gutter so commented +/- blocks stand out
                    // cleanly without cluttering the margin or obscuring green/red code fills.
                    ctx.setFillColor(colors.commentedBg)
                    ctx.fill(CGRect(x: 0, y: bodyY, width: hPad + numWidth, height: bodyH))
                }

                let barColor: CGColor? = if inSpotlight || effectiveAsk {
                    colors.orange.cgColor
                } else if inCommented {
                    colors.orangeSoftBar
                } else if kind == .add {
                    colors.green.cgColor
                } else if kind == .remove {
                    colors.red.cgColor
                } else {
                    nil
                }
                if let barColor {
                    ctx.setFillColor(barColor)
                    ctx.fill(CGRect(x: leftInset, y: bodyY, width: (inSpotlight || effectiveAsk) ? 3 : 2.5, height: bodyH))
                }

                let firstTextY = bodyY + 3 + cachedAscent
                if isHovered && hPad >= 20 {
                    // GitHub-style orange `+` button on hover (click or drag to comment on lines).
                    let badgeSize: CGFloat = 13
                    let badgeX: CGFloat = leftInset + 5
                    let badgeY: CGFloat = bodyY + floor((cachedLineHeight + 6 - badgeSize) * 0.5)
                    let pillRect = CGRect(x: badgeX, y: badgeY, width: badgeSize, height: badgeSize)
                    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: 3.5, cornerHeight: 3.5, transform: nil)
                    ctx.setFillColor(colors.orange.cgColor)
                    ctx.addPath(pillPath)
                    ctx.fillPath()
                    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
                    let cx = pillRect.midX
                    let cy = pillRect.midY
                    ctx.fill(CGRect(x: cx - 3.25, y: cy - 0.7, width: 6.5, height: 1.4))
                    ctx.fill(CGRect(x: cx - 0.7, y: cy - 3.25, width: 1.4, height: 6.5))
                }

                if let drawnNum = (inDrag ? numActiveLine : numLine) {
                    ctx.textPosition = CGPoint(x: hPad, y: firstTextY)
                    CTLineDraw(drawnNum, ctx)
                }
                if let markerLine {
                    ctx.textPosition = CGPoint(x: hPad + numWidth, y: firstTextY)
                    CTLineDraw(markerLine, ctx)
                }

                for (lineIdx, ctLine) in ctLines.enumerated() {
                    let lineTopY = bodyY + 3 + CGFloat(lineIdx) * cachedLineHeight
                    if !highlights.isEmpty {
                        let cfRange = CTLineGetStringRange(ctLine)
                        let lineStart = cfRange.location
                        let lineEnd = cfRange.location + cfRange.length
                        for span in highlights {
                            let sStart = max(lineStart, span.location)
                            let sEnd = min(lineEnd, span.location + span.length)
                            guard sEnd > sStart else { continue }
                            let x1 = CTLineGetOffsetForStringIndex(ctLine, sStart, nil)
                            let x2 = CTLineGetOffsetForStringIndex(ctLine, sEnd, nil)
                            let hRect = CGRect(x: codeX + min(x1, x2) - 1, y: lineTopY, width: abs(x2 - x1) + 2, height: cachedLineHeight)
                            ctx.setFillColor(span.color)
                            ctx.fill(hRect)
                        }
                    }
                    ctx.textPosition = CGPoint(x: codeX, y: lineTopY + cachedAscent)
                    CTLineDraw(ctLine, ctx)
                }
            }
        }

        if framed {
            ctx.setFillColor(colors.cardEdge)
            ctx.fill(CGRect(x: 0, y: clipRect.minY, width: 1, height: clipRect.height))
            ctx.fill(CGRect(x: fullW - 1, y: clipRect.minY, width: 1, height: clipRect.height))
        }
    }

    private func targetLine(near y: CGFloat) -> Int? {
        guard !cachedRows.isEmpty else { return nil }
        let clampedY = min(max(y, 0), max(0, cachedHeight - 1))
        if let idx = rowIndex(at: clampedY) {
            if case .line(_, _, _, let lineNum, _, _, _, _, _, _, _) = cachedRows[idx].kind, let lineNum {
                return lineNum
            }
            for delta in 1..<cachedRows.count {
                if idx + delta < cachedRows.count,
                   case .line(_, _, _, let lineNum, _, _, _, _, _, _, _) = cachedRows[idx + delta].kind,
                   let lineNum {
                    return lineNum
                }
                if idx - delta >= 0,
                   case .line(_, _, _, let lineNum, _, _, _, _, _, _, _) = cachedRows[idx - delta].kind,
                   let lineNum {
                    return lineNum
                }
            }
        }
        return nil
    }

    private func setHoveredRow(_ next: Int?, inGutter: Bool) {
        if pointerInGutter != inGutter {
            pointerInGutter = inGutter
            if inGutter {
                NSCursor.pointingHand.set()
            } else {
                NSCursor.arrow.set()
            }
        }
        guard hoveredRowIndex != next else { return }
        let old = hoveredRowIndex
        hoveredRowIndex = next
        if let old, old < cachedRows.count {
            let r = cachedRows[old]
            setNeedsDisplay(CGRect(x: 0, y: r.y, width: bounds.width, height: r.height))
        }
        if let next, next < cachedRows.count {
            let r = cachedRows[next]
            setNeedsDisplay(CGRect(x: 0, y: r.y, width: bounds.width, height: r.height))
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let idx = rowIndex(at: pt.y) else {
            setHoveredRow(nil, inGutter: false)
            return
        }
        switch cachedRows[idx].kind {
        case .fold:
            setHoveredRow(nil, inGutter: true)
        case .line(_, _, _, let lineNum, _, _, _, _, _, _, _):
            let gutterRight = hPad + numWidth + signWidth + 4
            setHoveredRow(lineNum != nil ? idx : nil, inGutter: lineNum != nil && pt.x <= gutterRight)
        }
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredRow(nil, inGutter: false)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        guard let idx = rowIndex(at: pt.y) else {
            super.mouseDown(with: event)
            return
        }
        switch cachedRows[idx].kind {
        case .fold(let fold, _, _, _, _):
            onExpandFold?(fold)
        case .line(_, _, _, let targetLine, _, _, _, _, _, _, _):
            let gutterRight = hPad + numWidth + signWidth + 4
            if pt.x <= gutterRight, let targetLine {
                if event.modifierFlags.contains(.shift), let existing = askRange {
                    onSelectLines?(min(existing.start, targetLine), max(existing.end, targetLine))
                    return
                }
                dragAnchorLine = targetLine
                dragCurrentLine = targetLine
                needsDisplay = true
            } else {
                super.mouseDown(with: event)
            }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragAnchorLine != nil else {
            super.mouseDragged(with: event)
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        if let nextLine = targetLine(near: pt.y), nextLine != dragCurrentLine {
            dragCurrentLine = nextLine
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard let anchor = dragAnchorLine else {
            super.mouseUp(with: event)
            return
        }
        let pt = convert(event.locationInWindow, from: nil)
        let end = targetLine(near: pt.y) ?? dragCurrentLine ?? anchor
        dragAnchorLine = nil
        dragCurrentLine = nil
        needsDisplay = true
        onSelectLines?(min(anchor, end), max(anchor, end))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        guard let idx = rowIndex(at: pt.y),
              case .line(_, _, _, let targetLine, _, let rawText, _, _, _, _, _) = cachedRows[idx].kind else {
            return nil
        }
        let menu = NSMenu()
        if let targetLine {
            if let existing = askRange, targetLine >= existing.start && targetLine <= existing.end, existing.end > existing.start {
                let askItem = NSMenuItem(title: "Comment on lines \(existing.start)–\(existing.end)", action: #selector(handleAskRangeMenuItem(_:)), keyEquivalent: "")
                askItem.target = self
                askItem.representedObject = [existing.start, existing.end]
                menu.addItem(askItem)
            } else {
                let askItem = NSMenuItem(title: "Comment on line \(targetLine)", action: #selector(handleAskMenuItem(_:)), keyEquivalent: "")
                askItem.target = self
                askItem.representedObject = targetLine
                menu.addItem(askItem)
            }
        }
        let copyItem = NSMenuItem(title: "Copy line", action: #selector(handleCopyMenuItem(_:)), keyEquivalent: "")
        copyItem.target = self
        copyItem.representedObject = rawText
        menu.addItem(copyItem)
        return menu
    }

    @objc private func handleAskMenuItem(_ sender: NSMenuItem) {
        if let line = sender.representedObject as? Int {
            onSelectLines?(line, line)
        }
    }

    @objc private func handleAskRangeMenuItem(_ sender: NSMenuItem) {
        if let pair = sender.representedObject as? [Int], pair.count == 2 {
            onSelectLines?(pair[0], pair[1])
        }
    }

    @objc private func handleCopyMenuItem(_ sender: NSMenuItem) {
        if let text = sender.representedObject as? String {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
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
