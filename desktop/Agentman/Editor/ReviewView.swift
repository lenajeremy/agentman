import SwiftUI

/// One change in a file's diff (a hunk): where it starts on each side, and
/// its lines.
struct ReviewChange: Identifiable, Equatable {
    let id: Int
    let oldStart: Int
    let oldCount: Int
    let newStart: Int
    let newCount: Int
    let rows: [DiffRow]

    /// The lines it replaced, and the lines it made (with those around them).
    var oldLines: [String] { rows.filter { $0.kind == .context || $0.kind == .remove }.map(\.text) }
    var newLines: [String] { rows.filter { $0.kind == .context || $0.kind == .add }.map(\.text) }
    var added: Int { rows.filter { $0.kind == .add }.count }
    var removed: Int { rows.filter { $0.kind == .remove }.count }

    /// The lines it changed, as the file has them now: "1–4", "16".
    var span: String {
        let new = rows.filter { $0.kind == .add }.compactMap(\.newNumber)
        let lines = new.isEmpty ? rows.filter { $0.kind == .remove }.compactMap(\.oldNumber) : new
        guard let first = lines.min(), let last = lines.max() else { return "\(newStart)" }
        return first == last ? "\(first)" : "\(first)–\(last)"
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
    @State private var titles: [String] = []
    @State private var fileLines: [String] = []
    @State private var opened: Set<String> = []
    @State private var problem: String?
    @State private var reread = 0

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(EditorInk.line).frame(height: 1)
            if let diff, changes.isEmpty {
                Text(diff.isEmpty ? "No line changes here: it may be a picture, or only its mode changed." : "Nothing to show.")
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if diff == nil {
                Loader(size: 12).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        let gaps = ReviewChange.gaps(changes, lines: fileLines.count)
                        ForEach(changes) { change in
                            fold(id: "b\(change.id)", count: gaps.before[safe: change.id] ?? 0,
                                 firstLine: change.newStart - (gaps.before[safe: change.id] ?? 0))
                            changeHeader(change)
                            if sideBySide { SideBySide(rows: change.rows) } else { Inline(rows: change.rows) }
                        }
                        if let last = changes.last {
                            fold(id: "after", count: gaps.after, firstLine: last.newStart + last.newCount)
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
            Rectangle().fill(EditorInk.line).frame(height: 1)
            footer
        }
        .background(EditorInk.code)
        .task(id: "\(path)·\(reread)·\(store.marks[path].map { "\($0)" } ?? "")") { await load() }
        // An agent changing the file again: read it again, so what's
        // committed is what was shown.
        .task(id: path) {
            var seen = store.stamp(path)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                let now = store.stamp(path)
                if now != seen { seen = now; reread += 1 }
            }
        }
        .alert(problem ?? "", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK", role: .cancel) { problem = nil }
        }
    }

    private func load() async {
        let text = await store.diff(of: path)
        let found = ReviewChange.make(text)
        let data = (try? Data(contentsOf: store.root.appendingPathComponent(path))) ?? Data()
        var lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        diff = text
        changes = found
        fileLines = lines
        store.reviewChangeCount = found.count
        store.loadLooked()
        titles = Array(repeating: "", count: found.count)
        guard !found.isEmpty, !PrivatePaths.isPrivate(path),
              let written = await agents.changeTitles(path: path, diff: text) else { return }
        if diff == text { titles = written }
    }

    // MARK: - The bars

    private var header: some View {
        HStack(spacing: 4) {
            let parts = path.split(separator: "/").map(String.init)
            ForEach(Array(parts.enumerated()), id: \.offset) { index, part in
                if index > 0 {
                    Image(systemName: "chevron.right").font(.system(size: 7.5, weight: .semibold)).foregroundStyle(Palette.faint)
                }
                Text(part).font(Fonts.sans(12)).foregroundStyle(index == parts.count - 1 ? Palette.text : Palette.muted).lineLimit(1)
            }
            Text("+\(changes.reduce(0) { $0 + $1.added })").font(Fonts.mono(11.5)).foregroundStyle(Palette.ok).padding(.leading, 8)
            Text("−\(changes.reduce(0) { $0 + $1.removed })").font(Fonts.mono(11.5)).foregroundStyle(Palette.errorText)
            Spacer(minLength: 12)
            HStack(spacing: 0) {
                modeButton("Inline", on: !sideBySide) { sideBySide = false }
                modeButton("Side by side", on: sideBySide) { sideBySide = true }
            }
            .padding(2)
            .background(EditorInk.side, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(EditorInk.line))
            Button("Back to code") { store.endReview() }
                .buttonStyle(.plain)
                .font(Fonts.sans(12.5, .medium))
                .foregroundStyle(Palette.text)
                .padding(.leading, 10)
                .help("The file, to edit")
        }
        .padding(.horizontal, 14)
        .frame(height: 34)
    }

    private func modeButton(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(Fonts.sans(11.5, on ? .medium : .regular))
                .foregroundStyle(on ? Palette.text : Palette.muted)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .background { if on { RoundedRectangle(cornerRadius: 5, style: .continuous).fill(EditorInk.code) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var footer: some View {
        let paths = store.marks.keys.sorted()
        let next = paths.firstIndex(of: path).flatMap { $0 + 1 < paths.count ? paths[$0 + 1] : nil }
        let _ = store.changeRevision
        let looked = store.isLooked(path)
        return HStack(spacing: 10) {
            Button {
                store.setLooked(path, !looked)
            } label: {
                HStack(spacing: 8) {
                    LookedBox(on: looked)
                    Text("Looked at this file").font(Fonts.sans(12.5)).foregroundStyle(Palette.text)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(diff == nil)
            Spacer(minLength: 8)
            if let next {
                Button { store.review(next) } label: {
                    HStack(spacing: 6) {
                        Text("Next file:").foregroundStyle(Palette.muted)
                        Text((next as NSString).lastPathComponent).foregroundStyle(Palette.text)
                        Text("⌘]").font(Fonts.sans(10.5)).foregroundStyle(Palette.faint)
                            .padding(.horizontal, 4).frame(height: 16)
                            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(EditorInk.line))
                    }
                    .font(Fonts.sans(12.5))
                }
                .buttonStyle(.plain)
                .keyboardShortcut("]", modifiers: .command)
            } else {
                Text(paths.count == 1 ? "The only file" : "The last file").font(Fonts.sans(12.5)).foregroundStyle(Palette.faint)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(EditorInk.code)
    }

    // MARK: - A change

    private func changeHeader(_ change: ReviewChange) -> some View {
        let title = titles[safe: change.id] ?? ""
        return HStack(spacing: 10) {
            Text(change.span).font(Fonts.mono(11.5)).foregroundStyle(Palette.faint)
            Text(title.isEmpty ? (change.span.contains("–") ? "Lines \(change.span)" : "Line \(change.span)") : title)
                .font(Fonts.sans(12.5, title.isEmpty ? .regular : .medium))
                .foregroundStyle(title.isEmpty ? Palette.muted : Palette.text)
                .lineLimit(1)
            Spacer(minLength: 8)
            if store.marks[path] != .untracked, store.marks[path] != .added {
                Button("Undo") {
                    if let problem = store.undo(change, in: path) { self.problem = problem } else { reread += 1 }
                }
                .buttonStyle(.plain)
                .font(Fonts.sans(12))
                .foregroundStyle(Palette.muted)
                .help("Put these lines back as they were")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 30)
        .background(EditorInk.side)
        .overlay(alignment: .top) { Rectangle().fill(EditorInk.line).frame(height: 1) }
        .overlay(alignment: .bottom) { Rectangle().fill(EditorInk.line).frame(height: 1) }
    }

    /// Unchanged lines, folded: a click shows them.
    @ViewBuilder private func fold(id: String, count: Int, firstLine: Int) -> some View {
        if count > 0 {
            if opened.contains(id) {
                let lines = Array(fileLines.dropFirst(max(firstLine - 1, 0)).prefix(count))
                Inline(rows: lines.enumerated().map { offset, text in
                    DiffRow(id: -1 - offset, kind: .context, text: text, oldNumber: nil, newNumber: firstLine + offset)
                })
            } else {
                Button { opened.insert(id) } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .medium))
                        Text(count == 1 ? "1 unchanged line" : "\(count) unchanged lines")
                    }
                    .font(Fonts.sans(11.5))
                    .foregroundStyle(Palette.faint)
                    .frame(maxWidth: .infinity)
                    .frame(height: 24)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Show them")
            }
        }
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

/// A change's lines one under another: each with its number, + or −.
private struct Inline: View {
    let rows: [DiffRow]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                HStack(spacing: 0) {
                    Text((row.newNumber ?? row.oldNumber).map(String.init) ?? "")
                        .frame(width: 44, alignment: .trailing)
                        .foregroundStyle(ReviewInk.number(row.kind))
                    Text(ReviewInk.marker(row.kind)).frame(width: 22).foregroundStyle(ReviewInk.number(row.kind))
                    Text(row.text.isEmpty ? " " : row.text)
                        .foregroundStyle(Palette.text)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 2)
                    Spacer(minLength: 0)
                }
                .font(Fonts.mono(12.5))
                .frame(minHeight: 21)
                .background(ReviewInk.ground(row.kind))
            }
        }
    }
}

/// A change's lines as they were on the left, as they are on the right.
private struct SideBySide: View {
    let rows: [DiffRow]

    var body: some View {
        let pairs = Self.pairs(rows)
        VStack(spacing: 0) {
            ForEach(Array(pairs.enumerated()), id: \.offset) { _, pair in
                HStack(spacing: 0) {
                    half(pair.0, number: pair.0?.oldNumber)
                    Rectangle().fill(EditorInk.line).frame(width: 1)
                    half(pair.1, number: pair.1?.newNumber)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(minHeight: 21)
            }
        }
    }

    private func half(_ row: DiffRow?, number: Int?) -> some View {
        HStack(spacing: 0) {
            Text(number.map(String.init) ?? "").frame(width: 40, alignment: .trailing)
                .foregroundStyle(row.map { ReviewInk.number($0.kind) } ?? Palette.faint)
            Text(row.map { ReviewInk.marker($0.kind) } ?? "").frame(width: 18).foregroundStyle(row.map { ReviewInk.number($0.kind) } ?? Palette.faint)
            Text(row?.text ?? " ").foregroundStyle(Palette.text).fixedSize(horizontal: false, vertical: true).padding(.vertical, 2)
            Spacer(minLength: 0)
        }
        .font(Fonts.mono(12.5))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(row.map { ReviewInk.ground($0.kind) } ?? EditorInk.side.opacity(0.5))
    }

    /// Unchanged lines on both sides; removed lines beside the added lines
    /// that took their place, a side left empty where one has more.
    nonisolated static func pairs(_ rows: [DiffRow]) -> [(DiffRow?, DiffRow?)] {
        var pairs: [(DiffRow?, DiffRow?)] = []
        var removed: [DiffRow] = [], added: [DiffRow] = []
        func flush() {
            for index in 0..<max(removed.count, added.count) {
                pairs.append((removed[safe: index], added[safe: index]))
            }
            removed = []
            added = []
        }
        for row in rows {
            switch row.kind {
            case .remove: removed.append(row)
            case .add: added.append(row)
            default:
                flush()
                pairs.append((row, row))
            }
        }
        flush()
        return pairs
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

/// Beside a review, in place of the conversation: what the agent did, in
/// Agentman's words, its check, and committing every file at once.
struct ReviewSummary: View {
    @Environment(AgentsStore.self) private var agents
    let session: Session
    let editor: EditorStore
    @State private var work = TaskWork()

    var body: some View {
        let brief = agents.manager.briefs[session.id]
        VStack(alignment: .leading, spacing: 12) {
            Text("What \(AgentName.of(session.kind)) did")
                .font(Fonts.sans(12))
                .foregroundStyle(Palette.muted)
            if let headline = TaskPanel.headline(brief: brief) {
                Text(headline)
                    .font(Fonts.heading(17, classic: Fonts.sans(17, .semibold)))
                    .foregroundStyle(Palette.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let done = brief?.done, !done.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(done.prefix(5).enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            Circle().fill(Palette.faint).frame(width: 4, height: 4).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 4 }
                            Text(inlineMarkdown(line))
                                .font(Fonts.sans(13.5))
                                .foregroundStyle(Palette.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            if let check = agents.manager.verifications[session.id], ["passed", "verified"].contains(check.state) {
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: "checkmark").font(.system(size: 10.5, weight: .bold)).foregroundStyle(Palette.muted)
                    Text(check.summary ?? "Checks pass").foregroundStyle(Palette.textSecondary)
                }
                .font(Fonts.sans(13))
            }
            Spacer(minLength: 12)
            if let outcome = work.outcome {
                Text(outcome.text)
                    .font(Fonts.sans(12.5))
                    .foregroundStyle(outcome.failed ? Palette.errorText : Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            let count = work.changes.count
            Button {
                work.run([.commit(paths: work.changes.map(\.path), message: "")], store: agents, session: session.id)
            } label: {
                HStack(spacing: 7) {
                    if let running = work.running {
                        ProgressView().controlSize(.small)
                        Text(running)
                    } else {
                        Text(work.state?.branch.map { "Commit to \($0)" } ?? "Commit")
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.brand)
            .controlSize(.large)
            .disabled(count == 0 || work.running != nil || work.state?.branch == nil)
            Text(count == 1 ? "Saves the file as one commit. Nothing is pushed." : "Saves all \(count) files as one commit. Nothing is pushed.")
                .font(Fonts.sans(12))
                .foregroundStyle(Palette.muted)
                .frame(maxWidth: .infinity)
        }
        .padding(16)
        .task(id: "\(editor.marks.count)·\(work.reread)") { await work.read(agents, session: session.id) }
        // Committed: nothing left to review.
        .onChange(of: work.changes.isEmpty) { _, empty in
            if empty, work.loaded, work.outcome?.failed == false { editor.reviewPath = nil }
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
