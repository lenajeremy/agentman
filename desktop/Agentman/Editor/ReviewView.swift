import SwiftUI

/// One change in a file's diff (a hunk): where it starts on each side, and
/// its lines.
struct ReviewChange: Identifiable, Equatable, Sendable {
    struct Pair: Equatable, Sendable {
        let left: DiffRow?
        let right: DiffRow?
    }

    let id: Int
    let oldStart: Int
    let oldCount: Int
    let newStart: Int
    let newCount: Int
    let rows: [DiffRow]
    let added: Int
    let removed: Int
    let span: String
    let pairs: [Pair]

    nonisolated init(id: Int, oldStart: Int, oldCount: Int, newStart: Int, newCount: Int, rows: [DiffRow]) {
        self.id = id
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.rows = rows

        var addedCount = 0
        var removedCount = 0
        var minAdd = Int.max, maxAdd = Int.min
        var minRem = Int.max, maxRem = Int.min
        for row in rows {
            switch row.kind {
            case .add:
                addedCount += 1
                if let n = row.newNumber {
                    if n < minAdd { minAdd = n }
                    if n > maxAdd { maxAdd = n }
                }
            case .remove:
                removedCount += 1
                if let n = row.oldNumber {
                    if n < minRem { minRem = n }
                    if n > maxRem { maxRem = n }
                }
            default:
                break
            }
        }
        added = addedCount
        removed = removedCount
        if minAdd <= maxAdd {
            span = minAdd == maxAdd ? "\(minAdd)" : "\(minAdd)–\(maxAdd)"
        } else if minRem <= maxRem {
            span = minRem == maxRem ? "\(minRem)" : "\(minRem)–\(maxRem)"
        } else {
            span = "\(newStart)"
        }
        pairs = Self.makePairs(rows)
    }

    /// The lines it replaced, and the lines it made (with those around them).
    var oldLines: [String] { rows.filter { $0.kind == .context || $0.kind == .remove }.map(\.text) }
    var newLines: [String] { rows.filter { $0.kind == .context || $0.kind == .add }.map(\.text) }

    /// Unchanged lines on both sides; removed lines beside the added lines
    /// that took their place, a side left empty where one has more.
    nonisolated static func makePairs(_ rows: [DiffRow]) -> [Pair] {
        var pairs: [Pair] = []
        pairs.reserveCapacity(rows.count)
        var removed: [DiffRow] = [], added: [DiffRow] = []
        func flush() {
            let count = max(removed.count, added.count)
            for index in 0..<count {
                pairs.append(Pair(left: removed[safe: index], right: added[safe: index]))
            }
            removed.removeAll(keepingCapacity: true)
            added.removeAll(keepingCapacity: true)
        }
        for row in rows {
            switch row.kind {
            case .remove: removed.append(row)
            case .add: added.append(row)
            default:
                flush()
                pairs.append(Pair(left: row, right: row))
            }
        }
        flush()
        return pairs
    }

    /// The changes in a unified diff, in order.
    nonisolated static func make(_ diff: String) -> [ReviewChange] {
        let header = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/
        var changes: [ReviewChange] = []
        var start: (Int, Int, Int, Int)?
        var rows: [DiffRow] = []
        func close() {
            if let start { changes.append(ReviewChange(id: changes.count, oldStart: start.0, oldCount: start.1, newStart: start.2, newCount: start.3, rows: rows)) }
        }
        for row in DiffRow.parse(diff) {
            if row.kind == .hunk, let m = row.text.firstMatch(of: header) {
                close()
                start = (Int(m.1) ?? 0, m.2.flatMap { Int($0) } ?? 1, Int(m.3) ?? 0, m.4.flatMap { Int($0) } ?? 1)
                rows = []
            } else if row.kind != .meta, start != nil {
                rows.append(row)
            }
        }
        close()
        return changes
    }

    /// The unchanged lines before each change (by the file as it is now),
    /// and after the last, given how long the file is.
    nonisolated static func gaps(_ changes: [ReviewChange], lines total: Int) -> (before: [Int], after: Int) {
        var shown = 0
        var before: [Int] = []
        for change in changes {
            before.append(max(0, change.newStart - 1 - shown))
            shown = change.newStart - 1 + change.newCount
        }
        return (before, max(0, total - shown))
    }
}

/// A changed file, reviewed: each change under a line saying what it does
/// (Agentman's, or its line numbers), Undo beside it; the lines in between
/// folded; whether it's been looked at, and the next file.
struct ReviewDiff: View {
    @Environment(AgentsStore.self) private var agents
    let store: EditorStore
    let path: String
    @AppStorage("reviewSideBySide") private var sideBySide = false
    @State private var diff: String?
    @State private var changes: [ReviewChange] = []
    @State private var totalAdded = 0
    @State private var totalRemoved = 0
    @State private var titles: [String] = []
    @State private var fileLines: [String] = []
    @State private var opened: Set<String> = []
    @State private var items: [ReviewItem] = []
    @State private var canUndo = false
    @State private var problem: String?
    @State private var reread = 0
    @State private var position = ScrollPosition(idType: String.self)

    nonisolated private static let maxFileBytes = 4 * 1024 * 1024

    var body: some View {
        VStack(spacing: 0) {
            header
            if let diff, changes.isEmpty {
                Text(diff.isEmpty ? "No diff available (binary file or permissions change only)." : "Nothing to show.")
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if diff == nil {
                Loader(size: 12).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(items) { item in
                            switch item.kind {
                            case .fold(let id, let count):
                                ReviewFoldButton(count: count) {
                                    opened.insert(id)
                                    rebuildItems()
                                }
                                .equatable()
                            case .header(let changeID):
                                if let change = changes[safe: changeID] {
                                    ReviewChangeHeader(
                                        span: change.span,
                                        title: titles[safe: changeID] ?? "",
                                        canUndo: canUndo,
                                        here: store.reviewChange == changeID
                                    ) {
                                        if let problem = store.undo(change, in: path) { self.problem = problem } else { reread += 1 }
                                    }
                                    .equatable()
                                }
                            case .inline(let row):
                                ReviewInlineRow(row: row).equatable()
                            case .split(let pair):
                                ReviewSplitRow(pair: pair).equatable()
                            }
                        }
                    }
                    .scrollTargetLayout()
                    .padding(.bottom, 12)
                    // The first change's own top line on the line above it.
                    .padding(.top, -1)
                }
                .scrollPosition($position, anchor: .top)
                .onScrollPhaseChange { _, phase in
                    if phase == .tracking || phase == .interacting { store.reviewChange = nil }
                }
            }
            Rectangle().fill(EditorInk.line).frame(height: 1)
            ReviewFooter(store: store, path: path, ready: diff != nil)
        }
        .background(EditorInk.code)
        .task(id: "\(path)·\(reread)") { await load() }
        .onChange(of: sideBySide) { _, _ in rebuildItems() }
        .onAppear { store.reviewChange = nil }
        .onChange(of: store.reviewStep) { _, step in if let step { go(step.by) } }
        .background(ReviewStampWatcher(store: store, path: path) { reread += 1 })
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) { problem = nil }
        }
    }

    /// To the change after or before the one at the top.
    private func go(_ step: Int) {
        let top = position.viewID(type: String.self).flatMap { id in items.firstIndex { $0.id == id } } ?? 0
        guard let target = ReviewItem.change(items, from: top, at: store.reviewChange, step: step) else { return }
        store.reviewChange = target
        withAnimation(.easeOut(duration: 0.18)) { position.scrollTo(id: "h:\(target)", anchor: .top) }
    }

    private func rebuildItems() {
        items = ReviewItem.build(changes: changes, fileLines: fileLines, opened: opened, sideBySide: sideBySide)
    }

    private func load() async {
        let root = store.root
        let path = self.path
        let mark = store.marks[path]
        let isSideBySide = sideBySide
        let openedSnapshot = opened
        let text = await store.diff(of: path)
        guard !Task.isCancelled else { return }
        let prepared = await Task.detached(priority: .userInitiated) {
            let found = ReviewChange.make(text)
            let url = root.appendingPathComponent(path)
            var lines: [String] = []
            if let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.intValue,
               size <= Self.maxFileBytes,
               let data = try? Data(contentsOf: url, options: .mappedIfSafe),
               !data.prefix(8192).contains(0) {
                lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
                if lines.last == "" { lines.removeLast() }
            }
            let added = found.reduce(0) { $0 + $1.added }
            let removed = found.reduce(0) { $0 + $1.removed }
            let built = ReviewItem.build(changes: found, fileLines: lines, opened: openedSnapshot, sideBySide: isSideBySide)
            return (found, lines, added, removed, built)
        }.value
        guard !Task.isCancelled else { return }
        diff = text
        changes = prepared.0
        fileLines = prepared.1
        totalAdded = prepared.2
        totalRemoved = prepared.3
        canUndo = mark != .untracked && mark != .added
        items = (isSideBySide == sideBySide && openedSnapshot == opened)
            ? prepared.4
            : ReviewItem.build(changes: prepared.0, fileLines: prepared.1, opened: opened, sideBySide: sideBySide)
        if store.reviewChangeCount != prepared.0.count { store.reviewChangeCount = prepared.0.count }
        store.loadLooked()
        titles = Array(repeating: "", count: prepared.0.count)
        guard !prepared.0.isEmpty, !PrivatePaths.isPrivate(path),
              let written = await agents.changeTitles(path: path, diff: text) else { return }
        if diff == text, titles != written { titles = written }
    }

    // MARK: - The bars

    private var header: some View {
        EditorFileBar(store: store, path: path) { tight in
            // Beside the file in Changes too, so the name has the room.
            if !tight {
                HStack(spacing: 5) {
                    Text("+\(totalAdded)").foregroundStyle(Palette.ok)
                    Text("−\(totalRemoved)").foregroundStyle(Palette.errorText)
                }
                .font(Fonts.mono(11.5))
                .padding(.trailing, 4)
            }
            if changes.count > 1 {
                HStack(spacing: 0) {
                    jumpButton("Previous change (⇧F7)", icon: "chevron.up") { go(-1) }
                    Rectangle().fill(EditorInk.edge).frame(width: 1)
                    jumpButton("Next change (F7)", icon: "chevron.down") { go(1) }
                }
                .fixedSize(horizontal: true, vertical: false)
                .frame(height: 22)
                .background(EditorInk.side, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(EditorInk.edge))
            }
            HStack(spacing: 0) {
                modeButton("Inline", icon: tight ? "list.bullet" : nil, on: !sideBySide) { sideBySide = false }
                modeButton("Side by side", icon: tight ? "rectangle.split.2x1" : nil, on: sideBySide) { sideBySide = true }
            }
            .frame(height: 22)
            .background(EditorInk.side, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(EditorInk.edge))
            Button { store.endReview() } label: { EditorButtonLabel(title: tight ? "Back" : "Back to code", icon: "chevron.left") }
                .buttonStyle(EditorButtonStyle())
                .help("Back to code")
        }
    }

    private func jumpButton(_ help: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
            .buttonStyle(JumpButtonStyle())
            .focusable(false)
            .help(help)
            .accessibilityLabel(help)
    }

    private func modeButton(_ title: String, icon: String?, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let icon {
                    Image(systemName: icon).font(.system(size: 11))
                } else {
                    Text(title).font(Fonts.sans(11.5, on ? .medium : .regular))
                }
            }
                .foregroundStyle(on ? Palette.text : Palette.muted)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background { if on { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(EditorInk.row).padding(2) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Half of a pair of buttons: lit under the pointer, the pair's own edge
/// around both.
private struct JumpButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

    private struct Face: View {
        let configuration: Configuration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .foregroundStyle(hovering ? Palette.text : Palette.textSecondary)
                .frame(width: 26, height: 22)
                .background(hovering ? EditorInk.row : .clear)
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// Observes `store.changeRevision` and `store.marks[path]` in isolation so an
/// agent touching an unrelated file never invalidates ReviewDiff's LazyVStack.
private struct ReviewStampWatcher: View {
    let store: EditorStore
    let path: String
    let changed: () -> Void
    @State private var seenStamp: String?
    @State private var seenMark: GitMark?
    @State private var initialised = false

    var body: some View {
        let rev = store.changeRevision
        let mark = store.marks[path]
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onChange(of: "\(rev)·\(mark.map { "\($0)" } ?? "")", initial: true) { _, _ in
                let stamp = store.cachedStamp(path)
                if !initialised {
                    initialised = true
                    seenStamp = stamp
                    seenMark = mark
                    return
                }
                if stamp != seenStamp || mark != seenMark {
                    seenStamp = stamp
                    seenMark = mark
                    changed()
                }
            }
    }
}

/// Isolated footer so unrelated file changes (`changeRevision` / `marks`) only
/// redraw the 38pt footer instead of every visible diff row.
private struct ReviewFooter: View {
    let store: EditorStore
    let path: String
    let ready: Bool

    @State private var width: CGFloat = 1000

    var body: some View {
        let paths = store.changedPaths
        let at = paths.firstIndex(of: path)
        let next = at.flatMap { $0 + 1 < paths.count ? paths[$0 + 1] : nil }
        let previous = at.flatMap { $0 > 0 ? paths[$0 - 1] : nil }
        let _ = store.changeRevision
        let looked = store.isLookedCached(path)
        let tight = width < 520
        HStack(spacing: 6) {
            Button { store.setLooked(path, !looked) } label: {
                HStack(spacing: 6) {
                    LookedBox(on: looked)
                    Text(looked ? "Reviewed" : "Mark as reviewed")
                }
            }
            .buttonStyle(EditorButtonStyle())
            .fixedSize()
            .disabled(!ready)
            .help(looked ? "Mark as not reviewed" : "Mark as reviewed")
            Spacer(minLength: 8)
            if let at, paths.count > 1 {
                Text("\(at + 1) of \(paths.count)")
                    .font(Fonts.sans(12))
                    .monospacedDigit()
                    .foregroundStyle(Palette.muted)
                    .fixedSize()
                    .padding(.trailing, 4)
                Button { if let previous { store.review(previous) } } label: {
                    if tight { Image(systemName: "chevron.left") } else { EditorButtonLabel(title: "Previous", icon: "chevron.left") }
                }
                .buttonStyle(EditorButtonStyle())
                .fixedSize()
                .disabled(previous == nil)
                .help(previous.map { "Previous file: \($0) (⌘[)" } ?? "This is the first file")
                .accessibilityLabel("Previous file")
                // The one to press once this file has been looked at.
                Button { if let next { store.review(next) } } label: {
                    EditorButtonLabel(title: next.map { tight ? "Next" : "Next: \(($0 as NSString).lastPathComponent)" } ?? "Next",
                                      icon: "chevron.right", iconLast: true)
                        .frame(maxWidth: 220)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(EditorButtonStyle(kind: looked && next != nil ? .main : .plain))
                .disabled(next == nil)
                .help(next.map { "Next file: \($0) (⌘])" } ?? "This is the last file")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(EditorInk.code)
    }
}

/// One virtualised row in `ReviewDiff`'s `LazyVStack` (line/pair granularity).
struct ReviewItem: Identifiable, Sendable {
    enum Kind: Sendable {
        case fold(id: String, count: Int)
        case header(changeID: Int)
        case inline(DiffRow)
        case split(ReviewChange.Pair)
    }

    let id: String
    let kind: Kind

    /// The change to go to: past the one the buttons last went to, or from
    /// the row at the top of the screen. Nil at either end.
    nonisolated static func change(_ items: [ReviewItem], from top: Int, at jumped: Int?, step: Int) -> Int? {
        let heads = items.enumerated().compactMap { index, item -> (row: Int, change: Int)? in
            if case .header(let change) = item.kind { (index, change) } else { nil }
        }
        if let jumped, let at = heads.firstIndex(where: { $0.change == jumped }) {
            return heads[safe: at + step]?.change
        }
        return step > 0 ? heads.first { $0.row > top }?.change : heads.last { $0.row < top }?.change
    }

    nonisolated static func build(changes: [ReviewChange], fileLines: [String], opened: Set<String>, sideBySide: Bool) -> [ReviewItem] {
        let gaps = ReviewChange.gaps(changes, lines: fileLines.count)
        var out: [ReviewItem] = []
        out.reserveCapacity(changes.reduce(0) { $0 + (sideBySide ? $1.pairs.count : $1.rows.count) + 2 })

        func appendFold(id: String, count: Int, firstLine: Int) {
            guard count > 0 else { return }
            if opened.contains(id) {
                let start = max(firstLine - 1, 0)
                let end = min(start + count, fileLines.count)
                guard start < end else { return }
                for idx in start..<end {
                    let offset = idx - start
                    let row = DiffRow(id: -1 - offset, kind: .context, text: fileLines[idx], oldNumber: nil, newNumber: firstLine + offset)
                    out.append(ReviewItem(id: "f:\(id):\(offset)", kind: .inline(row)))
                }
            } else {
                out.append(ReviewItem(id: "fb:\(id)", kind: .fold(id: id, count: count)))
            }
        }

        for change in changes {
            let before = gaps.before[safe: change.id] ?? 0
            appendFold(id: "b\(change.id)", count: before, firstLine: change.newStart - before)
            out.append(ReviewItem(id: "h:\(change.id)", kind: .header(changeID: change.id)))
            if sideBySide {
                for (offset, pair) in change.pairs.enumerated() {
                    out.append(ReviewItem(id: "s:\(change.id):\(offset)", kind: .split(pair)))
                }
            } else {
                for (offset, row) in change.rows.enumerated() {
                    out.append(ReviewItem(id: "i:\(change.id):\(offset)", kind: .inline(row)))
                }
            }
        }
        if let last = changes.last {
            appendFold(id: "after", count: gaps.after, firstLine: last.newStart + last.newCount)
        }
        return out
    }
}

private struct ReviewChangeHeader: View, Equatable {
    let span: String
    let title: String
    let canUndo: Bool
    /// The change the buttons just went to.
    let here: Bool
    let undo: () -> Void

    nonisolated static func == (lhs: ReviewChangeHeader, rhs: ReviewChangeHeader) -> Bool {
        lhs.span == rhs.span && lhs.title == rhs.title && lhs.canUndo == rhs.canUndo && lhs.here == rhs.here
    }

    var body: some View {
        HStack(spacing: 10) {
            // Without a title the line numbers are the title.
            if !title.isEmpty { Text(span).font(Fonts.mono(11.5)).foregroundStyle(Palette.faint) }
            Text(title.isEmpty ? (span.contains("–") ? "Lines \(span)" : "Line \(span)") : title)
                .font(Fonts.sans(12.5, title.isEmpty ? .regular : .medium))
                .foregroundStyle(title.isEmpty ? Palette.muted : Palette.text)
                .lineLimit(1)
            Spacer(minLength: 8)
            if canUndo {
                Button(action: undo) { EditorButtonLabel(title: "Undo", icon: "arrow.uturn.backward") }
                    .buttonStyle(EditorButtonStyle())
                    .fixedSize()
                    .help("Put these lines back as they were")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .frame(height: 32)
        .background(here ? EditorInk.row : EditorInk.side)
        .overlay(alignment: .top) { Rectangle().fill(EditorInk.line).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(EditorInk.line).frame(height: 1) }
    }
}

private struct ReviewFoldButton: View, Equatable {
    let count: Int
    let open: () -> Void
    @State private var hovering = false

    nonisolated static func == (lhs: ReviewFoldButton, rhs: ReviewFoldButton) -> Bool {
        lhs.count == rhs.count
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .medium))
                Text(count == 1 ? "1 unchanged line" : "\(count) unchanged lines")
            }
            .font(Fonts.sans(11.5))
            .foregroundStyle(hovering ? Palette.text : Palette.muted)
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .background(hovering ? EditorInk.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(count == 1 ? "Show the line" : "Show these lines")
    }
}

/// The ticked box beside a file looked at.
struct LookedBox: View {
    let on: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 4, style: .continuous)
            .fill(on ? Palette.ok : Color.clear)
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(on ? Palette.ok : Palette.faint.opacity(0.7), lineWidth: 1.2))
            .overlay { if on { Image(systemName: "checkmark").font(.system(size: 8.5, weight: .heavy)).foregroundStyle(.white) } }
            .frame(width: 14, height: 14)
    }
}

private enum ReviewLineText {
    private static let maxChars = 4000
    nonisolated static func display(_ text: String) -> String {
        if text.isEmpty { return " " }
        if text.count > maxChars { return String(text.prefix(maxChars)) + "…" }
        return text
    }
}

/// One inline diff line, virtualised directly inside `ReviewDiff`'s `LazyVStack`.
private struct ReviewInlineRow: View, Equatable {
    let row: DiffRow

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text((row.newNumber ?? row.oldNumber).map(String.init) ?? "")
                .frame(width: 44, alignment: .trailing)
                .foregroundStyle(ReviewInk.number(row.kind))
                .padding(.vertical, 2)
            Text(ReviewInk.marker(row.kind))
                .frame(width: 22)
                .foregroundStyle(ReviewInk.number(row.kind))
                .padding(.vertical, 2)
            Text(ReviewLineText.display(row.text))
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
        }
        .font(Fonts.mono(12.5))
        .frame(minHeight: 21)
        .background(ReviewInk.ground(row.kind))
    }
}

/// One side-by-side diff pair, virtualised directly inside `ReviewDiff`'s `LazyVStack`.
private struct ReviewSplitRow: View, Equatable {
    let pair: ReviewChange.Pair

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            half(pair.left, number: pair.left?.oldNumber)
            half(pair.right, number: pair.right?.newNumber)
                .overlay(alignment: .leading) { Rectangle().fill(EditorInk.line).frame(width: 1) }
        }
        .frame(minHeight: 21)
        .background {
            HStack(spacing: 0) {
                pair.left.map { ReviewInk.ground($0.kind) } ?? EditorInk.side.opacity(0.5)
                pair.right.map { ReviewInk.ground($0.kind) } ?? EditorInk.side.opacity(0.5)
            }
        }
    }

    private func half(_ row: DiffRow?, number: Int?) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(number.map(String.init) ?? "")
                .frame(width: 40, alignment: .trailing)
                .foregroundStyle(row.map { ReviewInk.number($0.kind) } ?? Palette.faint)
                .padding(.vertical, 2)
            Text(row.map { ReviewInk.marker($0.kind) } ?? "")
                .frame(width: 18)
                .foregroundStyle(row.map { ReviewInk.number($0.kind) } ?? Palette.faint)
                .padding(.vertical, 2)
            Text(row.map { ReviewLineText.display($0.text) } ?? " ")
                .foregroundStyle(Palette.text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 2)
        }
        .font(Fonts.mono(12.5))
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

private enum ReviewInk {
    static func marker(_ kind: DiffRow.Kind) -> String {
        switch kind {
        case .add: "+"
        case .remove: "−"
        default: ""
        }
    }

    static func ground(_ kind: DiffRow.Kind) -> Color {
        switch kind {
        case .add: Palette.diffAdd
        case .remove: Palette.diffRemove
        default: .clear
        }
    }

    static func number(_ kind: DiffRow.Kind) -> Color {
        switch kind {
        case .add: Palette.ok.opacity(0.75)
        case .remove: Palette.errorText.opacity(0.75)
        default: Palette.faint
        }
    }
}

/// The files whose contents never leave the Mac, as the daemon decides
/// (internal/secrets.PrivatePart): keys, credential stores, .env files.
enum PrivatePaths {
    static func isPrivate(_ path: String) -> Bool {
        path.split(separator: "/").contains { part(String($0)) }
    }

    static func part(_ part: String) -> Bool {
        let lower = part.lowercased()
        let named: Set<String> = [".git", ".hg", ".svn", ".ssh", ".gnupg", ".aws", ".azure", ".kube", ".docker",
                                  ".npmrc", ".netrc", ".pypirc", ".pgpass", ".my.cnf", ".git-credentials", ".terraformrc",
                                  ".htpasswd", "credentials", "credentials.json", ".agentman", "node_modules"]
        if named.contains(lower) { return true }
        return lower.hasPrefix(".env") || lower.hasPrefix("id_rsa") || lower.hasPrefix("id_ed25519")
            || [".pem", ".key", ".p12", ".pfx", ".keystore"].contains { lower.hasSuffix($0) }
            || lower.contains("secret") || lower.contains("credential")
    }
}
