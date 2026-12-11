import Foundation

/// A unified diff as rows to show, numbered by the lines they were and
/// became. The phone reads diffs the same way (mobile/lib/diff.ts).
struct DiffRow: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable { case meta, hunk, add, remove, context }
    let id: Int
    let kind: Kind
    let text: String
    var oldNumber: Int?
    var newNumber: Int?

    /// Rows before a file's first `@@` are its `diff --git`/`---`/`+++`
    /// preamble and are dropped. A diff of several files, as an agent's edit
    /// of several is, names each file in a meta row over its hunks instead.
    /// The rows with each hunk's header said as how many lines it skips
    /// ("36 lines unchanged"), or gone when it skips none.
    static func folded(_ rows: [DiffRow]) -> [DiffRow] {
        let hunk = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/
        var out: [DiffRow] = []
        out.reserveCapacity(rows.count)
        var shown = 0
        for row in rows {
            guard row.kind == .hunk, row.text.hasPrefix("@@"), let m = row.text.firstMatch(of: hunk) else {
                out.append(row)
                continue
            }
            let start = Int(m.1) ?? 1
            let count = m.2.flatMap { Int($0) } ?? 1
            let skipped = max(0, start - 1 - shown)
            shown = start - 1 + count
            if skipped > 0 {
                out.append(DiffRow(id: row.id, kind: .hunk, text: skipped == 1 ? "1 line unchanged" : "\(skipped) lines unchanged"))
            }
        }
        return out
    }

    static func parse(_ diff: String) -> [DiffRow] {
        let rawLines = diff.split(separator: "\n", omittingEmptySubsequences: false)
        var rows: [DiffRow] = []
        rows.reserveCapacity(rawLines.count)
        var old = 0, new = 0
        // The lines the hunk being read still has, by its header. Past them,
        // a preamble line starts the next file rather than being a change.
        var oldLeft = 0, newLeft = 0
        var inHunk = false
        var named: String?
        var firstMetaIndex: Int?
        var metaCount = 0
        let hunk = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/
        // What git writes ahead of a file's hunks.
        let preamble = /^(diff |index |--- |\+\+\+ |new file|deleted file|old mode|new mode|similarity |rename |copy |Binary files)/
        for line in rawLines {
            if line.hasPrefix("@@"), let m = line.firstMatch(of: hunk) {
                if let name = named {
                    if firstMetaIndex == nil { firstMetaIndex = rows.count }
                    metaCount += 1
                    rows.append(DiffRow(id: rows.count, kind: .meta, text: name))
                    named = nil
                }
                inHunk = true
                old = Int(m.1) ?? 0
                oldLeft = m.2.flatMap { Int($0) } ?? 1
                new = Int(m.3) ?? 0
                newLeft = m.4.flatMap { Int($0) } ?? 1
                rows.append(DiffRow(id: rows.count, kind: .hunk, text: String(line)))
                continue
            }
            if inHunk, oldLeft <= 0, newLeft <= 0, line.firstMatch(of: preamble) != nil { inHunk = false }
            guard inHunk else {
                if line.hasPrefix("---") || line.hasPrefix("+++") {
                    named = preambleName(line) ?? named
                }
                continue
            }
            if let first = line.first {
                switch first {
                case "\\":
                    rows.append(DiffRow(id: rows.count, kind: .meta, text: String(line)))
                case "+":
                    rows.append(DiffRow(id: rows.count, kind: .add, text: String(line.dropFirst()), newNumber: new))
                    new += 1
                    newLeft -= 1
                case "-":
                    rows.append(DiffRow(id: rows.count, kind: .remove, text: String(line.dropFirst()), oldNumber: old))
                    old += 1
                    oldLeft -= 1
                default:
                    rows.append(DiffRow(id: rows.count, kind: .context, text: first == " " ? String(line.dropFirst()) : String(line),
                                        oldNumber: old, newNumber: new))
                    old += 1
                    new += 1
                    oldLeft -= 1
                    newLeft -= 1
                }
            } else {
                rows.append(DiffRow(id: rows.count, kind: .context, text: "", oldNumber: old, newNumber: new))
                old += 1
                new += 1
                oldLeft -= 1
                newLeft -= 1
            }
        }
        if let last = rows.last, last.kind == .context, last.text.isEmpty { rows.removeLast() }
        if metaCount == 1, let dropIndex = firstMetaIndex {
            rows.remove(at: dropIndex)
            for index in dropIndex..<rows.count {
                let row = rows[index]
                rows[index] = DiffRow(id: index, kind: row.kind, text: row.text, oldNumber: row.oldNumber, newNumber: row.newNumber)
            }
        }
        return rows
    }

    /// The file a `---` or `+++` line names, by its own name; "+++" comes
    /// second, so it wins unless the file was deleted.
    private static func preambleName(_ line: Substring) -> String? {
        guard line.count > 4,
              (line.hasPrefix("--- ") || line.hasPrefix("+++ ")) else { return nil }
        var path = line.dropFirst(4)
        guard path != "/dev/null" else { return nil }
        if path.hasPrefix("a/") || path.hasPrefix("b/") { path = path.dropFirst(2) }
        return path.split(separator: "/").last.map(String.init) ?? String(path)
    }
}

/// One unified diff hunk parsed with its exact line bounds and UndoChange
/// payload so Guided Review can spotlight linked lines, quote ranges, and
/// revert a single hunk cleanly via `undo_change`.
struct DiffHunk: Identifiable, Hashable, Sendable {
    let id: Int
    let oldStart: Int
    let newStart: Int
    let newEnd: Int
    let oldLines: [String]
    let newLines: [String]
    let rows: [DiffRow]

    var undoChange: UndoChange {
        UndoChange(newStart: newStart, newLines: newLines, oldLines: oldLines)
    }

    /// True if `line` (1-based in the new file) falls inside this hunk.
    func contains(newLine line: Int) -> Bool {
        guard line > 0 else { return false }
        return line >= newStart && line <= max(newStart, newEnd)
    }

    /// Best matching hunk for an optional start/end line range, falling back to
    /// the closest hunk when the line is slightly outside.
    static func matching(startLine: Int?, endLine: Int?, in hunks: [DiffHunk]) -> DiffHunk? {
        guard !hunks.isEmpty else { return nil }
        guard let start = startLine, start > 0 else { return hunks.first }
        let end = max(start, endLine ?? start)
        if let exact = hunks.first(where: { $0.newStart <= end && max($0.newStart, $0.newEnd) >= start }) {
            return exact
        }
        return hunks.min(by: { abs($0.newStart - start) < abs($1.newStart - start) })
    }

    static func parse(_ diff: String) -> [DiffHunk] {
        parse(rows: DiffRow.parse(diff))
    }

    static func parse(rows: [DiffRow]) -> [DiffHunk] {
        let header = /^@@ -(\d+)(?:,\d+)? \+(\d+)(?:,\d+)? @@/
        var hunks: [DiffHunk] = []
        var currentOldStart = 0
        var currentNewStart = 0
        var currentRows: [DiffRow] = []
        var oldLines: [String] = []
        var newLines: [String] = []
        var inHunk = false

        func flush() {
            guard inHunk else { return }
            let lastNew = currentRows.compactMap(\.newNumber).max() ?? currentNewStart
            hunks.append(DiffHunk(
                id: hunks.count,
                oldStart: currentOldStart,
                newStart: currentNewStart,
                newEnd: max(currentNewStart, lastNew),
                oldLines: oldLines,
                newLines: newLines,
                rows: currentRows
            ))
            currentRows = []
            oldLines = []
            newLines = []
        }

        for row in rows {
            switch row.kind {
            case .meta:
                continue
            case .hunk:
                flush()
                if let m = row.text.firstMatch(of: header) {
                    currentOldStart = Int(m.1) ?? 0
                    currentNewStart = Int(m.2) ?? 0
                    inHunk = true
                }
            case .context:
                guard inHunk else { continue }
                currentRows.append(row)
                oldLines.append(row.text)
                newLines.append(row.text)
            case .remove:
                guard inHunk else { continue }
                currentRows.append(row)
                oldLines.append(row.text)
            case .add:
                guard inHunk else { continue }
                currentRows.append(row)
                newLines.append(row.text)
            }
        }
        flush()
        return hunks
    }
}
