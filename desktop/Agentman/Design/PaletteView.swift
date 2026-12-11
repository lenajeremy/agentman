import SwiftUI

/// One row in a palette: a file to open, a command to run.
struct PaletteItem: Identifiable {
    let id: String
    let title: String
    var detail: String? = nil
    var icon: String = "doc"
    var tint: Color = Palette.muted
    /// A file's own icon from the asset catalogue, shown instead of `icon`.
    var fileIcon: String? = nil
    /// A shortcut shown at the row's end, such as "⌘P".
    var shortcut: String? = nil
    /// A line of text shown instead of the title, with what matched marked,
    /// as a search's result is; the detail then says where it is.
    var line: AttributedString? = nil
    /// A second line under the title: what a conversation said that matched.
    var snippet: AttributedString? = nil
    /// The heading over a group of rows, shown above its first.
    var section: String? = nil
    /// An agent's logo, shown instead of `icon`, for a task.
    var agentKind: String? = nil
    /// How it stands, at the row's end: "needs you", "working".
    var status: String? = nil
    var statusTint: Color = Palette.faint

    /// How tall the row is, for the list's height.
    var height: CGFloat { snippet == nil ? 36 : 54 }
}

/// A floating search box with its results under it, in the manner of the
/// command palettes in VS Code, Linear and Raycast: type, move with the
/// arrow keys, Return to choose, Escape or a click outside to close.
struct PaletteView: View {
    let placeholder: String
    /// The rows for what has been typed, best first.
    let results: (String) -> [PaletteItem]
    let choose: (PaletteItem) -> Void
    let dismiss: () -> Void
    /// Told of every change to what is typed, for results that take a
    /// moment to find, as a search's do.
    var typed: ((String) -> Void)? = nil
    /// Return before choosing: true when it was taken, as a search not run
    /// yet takes it.
    var submit: ((String) -> Bool)? = nil
    /// Beside the box: a search's options.
    var accessory: AnyView? = nil
    /// Under the rows, or instead of them: "Searching…", "12 results".
    var status: String? = nil
    /// ⌘Return: what was typed, used another way (a new task with it).
    var commandSubmit: ((String) -> Void)? = nil
    @State var query = ""
    @State private var selection = PaletteSelection()
    @FocusState private var focused: Bool

    var body: some View {
        let items = results(query)
        ZStack(alignment: .top) {
            // The window dimmed behind it, so it reads as in front.
            Color.black.opacity(Look.site ? 0.22 : 0.12)
                .contentShape(Rectangle())
                .onTapGesture(perform: dismiss)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    VectorIcon(glyph: .search, size: 16, weight: .bold)
                        .foregroundStyle(Palette.textSecondary)
                    TextField(placeholder, text: $query)
                        .textFieldStyle(.plain)
                        .font(Fonts.sans(15))
                        .focused($focused)
                        .onSubmit {
                            if submit?(query) == true { return }
                            if items.indices.contains(selection.index) { choose(items[selection.index]) }
                        }
                        .onKeyPress(.downArrow) {
                            selection.index = min(selection.index + 1, max(items.count - 1, 0))
                            selection.scrollTick += 1
                            return .handled
                        }
                        .onKeyPress(.upArrow) {
                            selection.index = max(selection.index - 1, 0)
                            selection.scrollTick += 1
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            dismiss()
                            return .handled
                        }
                        .onKeyPress(.return, phases: .down) { press in
                            guard press.modifiers.contains(.command), let commandSubmit else { return .ignored }
                            commandSubmit(query)
                            return .handled
                        }
                    if let accessory { accessory }
                    KeyCap(text: "esc")
                }
                .padding(.horizontal, 14)
                .frame(height: 46)
                if !items.isEmpty {
                    Divider()
                    // Rows are known by what they show, never by their place
                    // in the list, or a new search would show the old rows.
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                                    if let section = Self.heading(items, at: index) {
                                        Text(section)
                                            .eyebrow(Palette.faint, classic: TextStyle.label)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 10)
                                            .padding(.top, index == 0 ? 4 : 12)
                                            .padding(.bottom, 4)
                                    }
                                    PaletteRowSlot(selection: selection, index: index) { isSelected in
                                        row(item, selected: isSelected)
                                    }
                                    .onTapGesture { choose(item) }
                                    .onHover { if $0, selection.index != index { selection.index = index } }
                                }
                            }
                            .padding(6)
                        }
                        .frame(height: min(Self.height(of: items) + 12, 420))
                        .background(PaletteScrollFollower(selection: selection, items: items, proxy: proxy))
                    }
                    // What it's doing, while it is: the keys need no telling,
                    // with ⏎ on the chosen row and esc in the box.
                    if let status {
                        Divider()
                        Text(status)
                            .font(TextStyle.caption)
                            .foregroundStyle(Palette.faint)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                    }
                } else if !query.isEmpty {
                    Divider()
                    Text(status ?? "No results")
                        .font(TextStyle.caption)
                        .foregroundStyle(Palette.muted)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                }
            }
            .frame(width: 620)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .hardShadowFill(Palette.surface, shadow: .clear, depth: 0)
                    .shadow(color: .black.opacity(0.18), radius: 30, y: 12)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Palette.edge, lineWidth: Look.site ? 1.5 : 1)
            )
            .padding(.top, 70)
        }
        .onAppear {
            focused = true
            typed?(query)
        }
        // The box takes the keyboard once it's in the window; the message
        // box, an AppKit view, can hold it a moment longer, so it asks again.
        .task {
            for _ in 0..<8 {
                try? await Task.sleep(for: .milliseconds(40))
                if Self.holdsKeyboard() { break }
                focused = true
            }
        }
        .onChange(of: query) {
            selection.index = 0
            selection.scrollTick += 1
            typed?(query)
        }
    }


    /// Whether a text field (its field editor) has the keyboard in the
    /// key window.
    @MainActor static func holdsKeyboard() -> Bool {
        guard let editor = NSApp.keyWindow?.firstResponder as? NSTextView else { return false }
        return editor.isFieldEditor
    }

    /// A group's heading, over the first of its rows.
    static func heading(_ items: [PaletteItem], at index: Int) -> String? {
        guard let section = items[index].section else { return nil }
        return index == 0 || items[index - 1].section != section ? section : nil
    }

    static func height(of items: [PaletteItem]) -> CGFloat {
        items.indices.reduce(0) { total, index in
            total + items[index].height + (heading(items, at: index) == nil ? 0 : 34)
        }
    }

    @ViewBuilder private func row(_ item: PaletteItem, selected: Bool) -> some View {
        Group {
            if let snippet = item.snippet {
                // What was said first, quoted; whose and where under it.
                HStack(alignment: .top, spacing: 10) {
                    icon(item).padding(.top, 2)
                    VStack(alignment: .leading, spacing: 3) {
                        (Text("“") + Text(snippet) + Text("”"))
                            .font(Fonts.sans(13.5))
                            .foregroundStyle(Palette.text)
                            .lineLimit(1)
                        Text([item.title, item.detail].compactMap { $0 }.joined(separator: " · "))
                            .font(TextStyle.caption)
                            .foregroundStyle(Palette.faint)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    trailing(item, selected: selected)
                }
                .padding(.horizontal, 10)
                .frame(height: 52)
            } else {
                titleRow(item, selected: selected)
                    .padding(.horizontal, 10)
                    .frame(height: 34)
            }
        }
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Look.site ? Self.chosenFill : Palette.fill)
                    .overlay {
                        if Look.site {
                            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.flood, lineWidth: 1.5)
                        }
                    }
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder private func icon(_ item: PaletteItem) -> some View {
        Group {
            if let kind = item.agentKind {
                AgentMark(kind: kind, size: 14)
            } else if let fileIcon = item.fileIcon {
                Image(fileIcon)
                    .resizable()
                    .frame(width: 15, height: 15)
            } else {
                let accent = VectorGlyph.accent(for: item.icon)
                let color = item.tint == Palette.muted ? (accent ?? Palette.textSecondary) : item.tint
                AppIcon(symbol: item.icon, size: 15.5, weight: accent != nil ? .duotone : .bold)
                    .foregroundStyle(color)
            }
        }
        .frame(width: 18)
    }

    /// The row's end: how it stands, its shortcut, and ⏎ while chosen.
    @ViewBuilder private func trailing(_ item: PaletteItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            if let status = item.status {
                Text(status)
                    .font(TextStyle.caption)
                    .foregroundStyle(item.statusTint)
            }
            if let shortcut = item.shortcut {
                Text(shortcut)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.muted)
            } else if selected {
                VectorIcon(glyph: .returnKey, size: 11.5)
                    .foregroundStyle(Palette.muted)
            }
        }
        .fixedSize()
    }

    private func titleRow(_ item: PaletteItem, selected: Bool) -> some View {
        HStack(spacing: 10) {
            icon(item)
            if let line = item.line {
                Text(line)
                    .font(Fonts.mono(12))
                    .foregroundStyle(Palette.textSecondary)
                    .lineLimit(1)
                    .layoutPriority(1)
            } else {
                Text(item.title)
                    .font(Fonts.sans(13.5, .medium))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
            }
            if let detail = item.detail {
                Text(detail)
                    .font(TextStyle.caption)
                    .foregroundStyle(Palette.faint)
                    .lineLimit(1)
                    .truncationMode(.head)
                    // Where a line is: it keeps its room, the line gives way.
                    .fixedSize(horizontal: item.line != nil, vertical: false)
            }
            Spacer(minLength: 8)
            trailing(item, selected: selected)
        }
    }
}

extension PaletteView {
    /// The chosen row: the site's orange, clearly, with its edge. (Filled
    /// solid it would hide Claude's orange mark.)
    static var chosenFill: Color { Color(light: 0xFFDCC8, dark: 0x4A2210) }
}

/// A key's name in a small box: "esc".
private struct KeyCap: View {
    let text: String

    var body: some View {
        Text(text)
            .font(Fonts.sans(11, .medium))
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 6)
            .frame(height: 20)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(Palette.line)
            }
            .accessibilityHidden(true)
    }
}

/// Kept apart from `PaletteView.body` so pointer hover as rows scroll past a
/// stationary cursor updates row highlights without re-running `results(query)`
/// or triggering `proxy.scrollTo`.
@MainActor @Observable
private final class PaletteSelection {
    var index = 0
    /// Incremented only on keyboard navigation or query changes, never hover.
    var scrollTick = 0
}

private struct PaletteRowSlot<Content: View>: View {
    let selection: PaletteSelection
    let index: Int
    @ViewBuilder let content: (Bool) -> Content

    var body: some View {
        content(selection.index == index)
    }
}

private struct PaletteScrollFollower: View {
    let selection: PaletteSelection
    let items: [PaletteItem]
    let proxy: ScrollViewProxy

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .onChange(of: selection.scrollTick) { _, _ in
                if items.indices.contains(selection.index) {
                    proxy.scrollTo(items[selection.index].id)
                }
            }
    }
}
