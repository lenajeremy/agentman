import SwiftUI

// Search across the folder's files on ⇧⌘F, in the sidebar: the words, how
// they match, and every line they are on under its file, a match opening its
// file at the match. It searches when typing stops for a second, or at once
// on Return, never on every key: a big folder takes a moment.

/// How the words are matched.
nonisolated struct SearchOptions: Hashable, Sendable {
    var caseSensitive = false
    var wholeWord = false
    var regex = false

    private var on: [String] {
        [(caseSensitive, "Match case"), (wholeWord, "Whole word"), (regex, "Regular expression")].filter(\.0).map(\.1)
    }
    var narrowingCount: Int { on.count }
    /// What is on, said as a sentence; nil with nothing on.
    var narrowing: String? {
        guard let first = on.first else { return nil }
        let words = [first] + on.dropFirst().map { $0.lowercased() }
        return words.count == 1 ? "\(first) is on." : "\(words.dropLast().joined(separator: ", ")) and \(words.last!) are on."
    }
}

/// A line the words were found on, as many times as they are on it.
nonisolated struct SearchMatch: Identifiable, Hashable, Sendable {
    let path: String
    /// From 1.
    let line: Int
    /// The first match on the line, from 1, in UTF-16 units, as the editor
    /// counts them.
    let column: Int
    let length: Int
    /// The line, trimmed and clipped around the first match.
    let preview: String
    /// Where the matches are in the preview, in UTF-16 units.
    var highlights: [NSRange]
    /// How many times the words are on the line.
    var count = 1

    var id: String { "\(path):\(line):\(column)" }
}

nonisolated struct SearchFile: Identifiable, Sendable {
    let path: String
    let matches: [SearchMatch]
    var id: String { path }
}

nonisolated struct SearchResults: Sendable {
    let query: String
    let options: SearchOptions
    var files: [SearchFile] = []
    var total = 0
    /// Stopped at FolderSearch.maxMatches.
    var truncated = false
    /// Why there are none: words that aren't a regular expression.
    var problem: String?
}

nonisolated enum FolderSearch {
    /// Enough to read through; more says to narrow the words instead.
    static let maxMatches = 2000
    /// Bigger files are data, not code.
    static let maxFileBytes = 2 << 20
    static let previewChars = 160

    static func expression(_ query: String, _ options: SearchOptions) throws -> NSRegularExpression {
        var pattern = options.regex ? query : NSRegularExpression.escapedPattern(for: query)
        if options.wholeWord { pattern = "\\b(?:" + pattern + ")\\b" }
        return try NSRegularExpression(pattern: pattern, options: options.caseSensitive ? [] : [.caseInsensitive])
    }

    /// Searches files, relative to root, in order. Text given for a path
    /// (an open file's unsaved edits) is searched instead of the file on
    /// disk.
    static func run(_ query: String, options: SearchOptions, files: [String], root: URL,
                    edited: [String: String] = [:]) -> SearchResults {
        var results = SearchResults(query: query, options: options)
        guard !query.isEmpty else { return results }
        let expression: NSRegularExpression
        do {
            expression = try self.expression(query, options)
        } catch {
            results.problem = "Invalid regular expression"
            return results
        }
        // By path, as git lists them: a folder walked comes in disk order.
        for path in files.sorted() {
            if Task.isCancelled || results.truncated { break }
            // A folder walked, not listed by git: what git would ignore.
            if path.split(separator: "/").dropLast().contains(where: { EditorStore.quietFolders.contains(String($0)) }) { continue }
            let text: NSString
            if let open = edited[path] {
                text = open as NSString
            } else {
                guard let data = try? Data(contentsOf: root.appendingPathComponent(path), options: .mappedIfSafe),
                      data.count <= maxFileBytes, !data.prefix(8000).contains(0) else { continue }
                text = String(decoding: data, as: UTF8.self) as NSString
            }
            let found = matches(of: expression, in: text, path: path, room: maxMatches - results.total)
            guard !found.matches.isEmpty else { continue }
            results.files.append(SearchFile(path: path, matches: found.matches))
            results.total += found.matches.reduce(0) { $0 + $1.count }
            results.truncated = found.more
        }
        return results
    }

    /// The lines of one file the words are on, with at most room matches
    /// between them, and whether there were more.
    static func matches(of expression: NSRegularExpression, in text: NSString, path: String,
                        room: Int) -> (matches: [SearchMatch], more: Bool) {
        var out: [SearchMatch] = []
        var more = false
        var line = 1, counted = 0, found = 0
        // Where the line's preview starts in the line, for its later matches.
        var shift = 0
        expression.enumerateMatches(in: text as String, range: NSRange(location: 0, length: text.length)) { result, _, stop in
            guard let range = result?.range, range.length > 0 else { return }
            if found == room {
                more = true
                stop.pointee = true
                return
            }
            found += 1
            // Lines counted on from the last match: one pass through the file.
            for index in counted..<range.location where text.character(at: index) == 10 {
                line += 1
            }
            counted = range.location
            let lineRange = text.lineRange(for: NSRange(location: range.location, length: 0))
            let column = range.location - lineRange.location
            let length = min(range.length, lineRange.location + lineRange.length - range.location)
            if var last = out.last, last.line == line {
                // Another on the same line: marked in its row, where it shows.
                last.count += 1
                let start = column - shift
                if start >= 0, start + length <= (last.preview as NSString).length {
                    last.highlights.append(NSRange(location: start, length: length))
                }
                out[out.count - 1] = last
                return
            }
            let preview = self.preview(of: text.substring(with: lineRange), at: column, length: length)
            shift = preview.shift
            out.append(SearchMatch(path: path, line: line, column: column + 1, length: range.length,
                                   preview: preview.text, highlights: [preview.highlight]))
        }
        return (out, more)
    }

    /// The line as a result shows it: without its indent or line end, and a
    /// long one cut down to the part around the match. shift is how much
    /// sooner a column of the line is in the preview.
    static func preview(of line: String, at column: Int, length: Int) -> (text: String, highlight: NSRange, shift: Int) {
        var text = line as NSString
        var start = column
        while text.length > 0, text.character(at: text.length - 1) == 10 || text.character(at: text.length - 1) == 13 {
            text = text.substring(to: text.length - 1) as NSString
        }
        var indent = 0
        while indent < text.length, indent < start, text.character(at: indent) == 32 || text.character(at: indent) == 9 {
            indent += 1
        }
        text = text.substring(from: indent) as NSString
        start -= indent
        var prefix = "", cut = 0
        if text.length > previewChars, start > 40 {
            cut = start - 40
            text = text.substring(from: cut) as NSString
            start -= cut
            prefix = "…"
        }
        if text.length > previewChars {
            text = (text.substring(to: previewChars) + "…") as NSString
        }
        let length = max(0, min(length, text.length - start))
        let lead = (prefix as NSString).length
        return (prefix + (text as String), NSRange(location: start + lead, length: length), indent + cut - lead)
    }
}

// MARK: - Searching

extension EditorStore {
    /// ⇧⌘F: the sidebar's search, ready to type in, with what was searched
    /// last. Files may have changed since, so it is searched again.
    func showSearch() {
        quickOpen = false
        showSide(.search)
        searchFocus += 1
        if !searchQuery.isEmpty { runSearch(searchQuery, again: true) }
    }

    /// Searches the folder for query, unless that search is already done
    /// (`again` searches all the same) or under way. Files with unsaved
    /// edits are searched as edited.
    func runSearch(_ query: String, again: Bool = false) {
        let options = searchOptions
        searchQuery = query
        if !again, let results = searchResults, results.query == query, results.options == options { return }
        if searchRunning, searching == SearchKey(query: query, options: options) { return }
        searchWork?.cancel()
        guard !query.isEmpty else {
            searchResults = nil
            searchRunning = false
            return
        }
        searchRunning = true
        searching = SearchKey(query: query, options: options)
        let root = self.root
        var edited: [String: String] = [:]
        for document in documents where document.isDirty && !document.readOnly {
            edited[document.path] = document.text
        }
        Task { [weak self] in
            await self?.loadAllFiles()
            guard let self, self.searching == SearchKey(query: query, options: options) else { return }
            let files = self.allFiles
            let work = Task.detached(priority: .userInitiated) { @Sendable [files, edited] () -> SearchResults in
                FolderSearch.run(query, options: options, files: files, root: root, edited: edited)
            }
            self.searchWork = work
            let results = await work.value
            guard self.searching == SearchKey(query: query, options: options), !work.isCancelled else { return }
            if self.searchResults?.query != query || self.searchResults?.options != options {
                self.searchFolded = []
                self.searchSelection = nil
            }
            self.searchResults = results
            self.searchRunning = false
        }
    }

    /// Opens a match's file with the match selected.
    func openMatch(_ match: SearchMatch) {
        searchSelection = match.id
        open(match.path, line: match.line, column: match.column, length: match.length)
    }
}

nonisolated struct SearchKey: Equatable {
    let query: String
    let options: SearchOptions
}

/// The sidebar's search: the words and how they match, how many were found,
/// then each file with the lines they are on.
struct SearchList: View {
    @Bindable var store: EditorStore
    @State private var typing: Task<Void, Never>?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                field
                if let status {
                    Text(status)
                        .font(Fonts.sans(12))
                        .foregroundStyle(store.searchResults?.problem == nil ? Palette.muted : Palette.errorText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 2)
                }
                // Nothing found with the search narrowed: a way to widen it.
                if nothing, let on = store.searchOptions.narrowing {
                    Text(on)
                        .font(Fonts.sans(12))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 2)
                    Button("Search without \(store.searchOptions.narrowingCount == 1 ? "it" : "them")") { store.searchOptions = SearchOptions() }
                        .buttonStyle(EditorButtonStyle())
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.top, 10)
            .padding(.bottom, 6)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(store.searchResults?.files ?? []) { file in
                            SearchFileRow(store: store, file: file)
                            if !store.searchFolded.contains(file.path) {
                                ForEach(file.matches) { match in
                                    SearchMatchRow(store: store, match: match, selected: store.searchSelection == match.id)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 10)
                }
                .scrollIndicators(.automatic)
                .onChange(of: store.searchSelection) { _, id in if let id { proxy.scrollTo(id) } }
            }
        }
        .onChange(of: store.searchFocus, initial: true) {
            // Asked for with ⇧⌘F or its icon, the field takes the keyboard
            // with the words in it picked, to type over.
            DispatchQueue.main.async {
                focused = true
                DispatchQueue.main.async { (store.window?.firstResponder as? NSTextView)?.selectAll(nil) }
            }
        }
        .onChange(of: store.searchOptions) { store.runSearch(store.searchQuery) }
        .onDisappear { typing?.cancel() }
    }

    private var field: some View {
        HStack(spacing: 1) {
            TextField("", text: Binding(get: { store.searchQuery }, set: typed), prompt: Text("Search").foregroundStyle(Palette.faint))
                .textFieldStyle(.plain)
                .font(Fonts.sans(13))
                .focused($focused)
                .onSubmit(submitted)
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.escape) {
                    store.focusEditor()
                    return .handled
                }
                .accessibilityLabel("Search in \(store.name)")
            if !store.searchQuery.isEmpty {
                CrossButton(help: "Clear the search", size: 18) {
                    typing?.cancel()
                    store.runSearch("")
                    focused = true
                }
            }
            toggle("Aa", \.caseSensitive, help: "Match case")
            toggle("ab", \.wholeWord, help: "Match whole word", underline: true)
            toggle(".*", \.regex, help: "Use regular expression")
        }
        .padding(.leading, 9)
        .padding(.trailing, 4)
        .frame(height: 28)
        .background(EditorInk.code, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(focused ? EditorInk.accent : EditorInk.edge))
    }

    private func typed(_ query: String) {
        guard query != store.searchQuery else { return }
        store.searchQuery = query
        typing?.cancel()
        guard !query.isEmpty else { return store.runSearch("") }
        // A second after the typing stops.
        typing = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            store.runSearch(query)
        }
    }

    /// Return searches at once when what shows is for other words, and
    /// opens the match picked, or the first, when it isn't.
    private func submitted() {
        typing?.cancel()
        guard store.searchResults?.query == store.searchQuery, store.searchResults?.options == store.searchOptions else {
            return store.runSearch(store.searchQuery)
        }
        let matches = shown
        if let match = matches.first(where: { $0.id == store.searchSelection }) ?? matches.first { store.openMatch(match) }
    }

    /// The matches not folded away, top to bottom.
    private var shown: [SearchMatch] {
        (store.searchResults?.files ?? []).filter { !store.searchFolded.contains($0.path) }.flatMap(\.matches)
    }

    private func move(_ step: Int) -> KeyPress.Result {
        let matches = shown
        guard !matches.isEmpty else { return .ignored }
        let at = matches.firstIndex { $0.id == store.searchSelection }
        let next = at.map { min(max($0 + step, 0), matches.count - 1) } ?? (step > 0 ? 0 : matches.count - 1)
        store.searchSelection = matches[next].id
        return .handled
    }

    /// Whether the search is done and found nothing.
    private var nothing: Bool {
        guard !store.searchRunning, let results = store.searchResults, results.problem == nil else { return false }
        return !results.query.isEmpty && results.query == store.searchQuery && results.total == 0
    }

    private var status: String? {
        if store.searchQuery.isEmpty { return "Finds words in every file in \(store.name)." }
        if store.searchRunning { return "Searching…" }
        if let problem = store.searchResults?.problem { return problem }
        guard let results = store.searchResults, !results.query.isEmpty else { return nil }
        if results.total == 0 { return "No results" }
        let files = results.files.count
        return "\(results.total) result\(results.total == 1 ? "" : "s") in \(files) file\(files == 1 ? "" : "s")"
            + (results.truncated ? " (showing first \(FolderSearch.maxMatches))" : "")
    }

    private func toggle(_ label: String, _ option: WritableKeyPath<SearchOptions, Bool>, help: String,
                        underline: Bool = false) -> some View {
        let on = store.searchOptions[keyPath: option]
        return Button { store.searchOptions[keyPath: option].toggle() } label: {
            Text(label)
                .font(Fonts.mono(11))
                .underline(underline)
                .foregroundStyle(on ? Palette.text : Palette.muted)
                .frame(width: 22, height: 20)
                .background(on ? EditorInk.row : Color.clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A file in the results: a click folds its lines away.
private struct SearchFileRow: View {
    let store: EditorStore
    let file: SearchFile
    @State private var hovering = false

    var body: some View {
        let folded = store.searchFolded.contains(file.path)
        let name = (file.path as NSString).lastPathComponent
        let count = file.matches.reduce(0) { $0 + $1.count }
        Button {
            if store.searchFolded.remove(file.path) == nil { store.searchFolded.insert(file.path) }
        } label: {
            HStack(spacing: 6) {
                TreeArrow(open: !folded)
                FileTypeIcon(name: name, size: 16)
                FileNameText(name: name)
                    .font(Fonts.sans(13))
                    .foregroundStyle(Palette.text)
                    .layoutPriority(1)
                Text((file.path as NSString).deletingLastPathComponent)
                    .font(Fonts.sans(11.5))
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
                Spacer(minLength: 4)
                Text(String(count))
                    .font(Fonts.sans(11))
                    .monospacedDigit()
                    .foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 12)
            .frame(height: SideRow.height)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(hovering ? EditorInk.hover : .clear)
                    .padding(.horizontal, 6)
                    .padding(.vertical, SideRow.gap)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(file.path)
        .accessibilityValue(folded ? "Collapsed" : "Expanded")
        .contextMenu {
            Button("Open File") { store.open(file.path) }
            Divider()
            PathButtons(store: store, path: file.path)
        }
    }
}

/// A line the words are on.
private struct SearchMatchRow: View {
    let store: EditorStore
    let match: SearchMatch
    let selected: Bool
    @State private var hovering = false

    var body: some View {
        Button { store.openMatch(match) } label: {
            Text(Self.line(match))
                .font(Fonts.mono(12))
                .foregroundStyle(Palette.muted)
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.leading, 34)
                .padding(.trailing, 12)
                .frame(height: SideRow.height - 2)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(alignment: .leading) {
                    Rectangle().fill(EditorInk.guide).frame(width: 1).padding(.leading, 19)
                }
                .background {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(selected ? EditorInk.row : hovering ? EditorInk.hover : .clear)
                        .padding(.horizontal, 6)
                        .padding(.vertical, SideRow.gap)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Line \(match.line): \(match.preview)")
        .accessibilityLabel("Line \(match.line): \(match.preview)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// The line with the words marked, cut at its start when the first of
    /// them would be out of sight in a narrow column.
    static func line(_ match: SearchMatch) -> AttributedString {
        let cut = SearchMatch.clip(match.preview, match.highlights)
        var text = AttributedString(cut.text)
        for highlight in cut.highlights {
            guard let range = Range(highlight, in: cut.text), let span = Range(range, in: text) else { continue }
            text[span].foregroundColor = Palette.text
            text[span].backgroundColor = Palette.findMatch
        }
        return text
    }
}

extension SearchMatch {
    /// The words before the first match, at most this many of them in UTF-16
    /// units, so the match is in sight.
    nonisolated static let lead = 14

    nonisolated static func clip(_ preview: String, _ highlights: [NSRange]) -> (text: String, highlights: [NSRange]) {
        guard let first = highlights.map(\.location).min(), first > lead + 2 else { return (preview, highlights) }
        // Never in the middle of a character.
        let text = preview as NSString
        let start = text.rangeOfComposedCharacterSequence(at: first - lead).location
        return ("…" + text.substring(from: start), highlights.map { NSRange(location: $0.location - start + 1, length: $0.length) })
    }
}
