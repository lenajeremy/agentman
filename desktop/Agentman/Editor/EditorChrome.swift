import SwiftUI

/// How tall a row is in the sidebar: files, changes and search alike.
enum SideRow {
    static let height: CGFloat = 28
    /// Kept clear above and below a lit row, so two beside each other don't
    /// run together.
    static let gap: CGFloat = 1
}

/// The editor's own colours, as the board draws it: one flat surface split
/// by thin lines; the side columns and bars a warm off-white, the code, the
/// terminal and the agent white (in dark, warm near-blacks). Classic keeps
/// the app's own.
enum EditorInk {
    private static let siteSide = Color(light: 0xFBF6F0, dark: 0x211E1B)
    private static let siteCode = Color(light: 0xFFFFFF, dark: 0x1A1816)
    private static let siteLine = Color(light: 0xEEE7DF, dark: 0x2C2724)
    private static let siteRow = Color(light: 0xF6EADD, dark: 0x2E2924)
    private static let siteSelection = Color(light: 0xFDE7D4, dark: 0x46331F)

    // Classic: the sidebar a step off the code, close enough to read as one
    // surface, the lines between them quiet.
    private static let classicSide = Color(light: 0xF7F7F7, dark: 0x131313)
    private static let classicLine = Color(light: 0xE7E7E7, dark: 0x222222)
    private static let classicRow = Color(light: 0xE6E6E6, dark: 0x262626)
    private static let classicHover = Color(light: 0xEFEFEF, dark: 0x1C1C1C)
    private static let classicEdge = Color(light: 0xDADADA, dark: 0x2E2E2E)
    private static let classicGuideInside = Color(light: 0xBDBDBD, dark: 0x444444)
    private static let siteEdge = Color(light: 0xE4DACE, dark: 0x3A332E)
    private static let siteGuideInside = Color(light: 0xCDBFB0, dark: 0x5A4F47)

    static var side: Color { Look.site ? siteSide : classicSide }
    static var code: Color { Look.site ? siteCode : Palette.surface }
    static var line: Color { Look.site ? siteLine : classicLine }
    /// A chosen row, a button that's on.
    static var row: Color { Look.site ? siteRow : classicRow }
    /// The row under the pointer.
    static var hover: Color { Look.site ? siteRow.opacity(0.6) : classicHover }
    /// Around a field.
    static var edge: Color { Look.site ? siteEdge : classicEdge }
    /// The tree's lines showing what is in a folder, and the line of the
    /// folder being worked in.
    static var guide: Color { Look.site ? siteLine : classicRow }
    static var guideInside: Color { Look.site ? siteGuideInside : classicGuideInside }
    static var accent: Color { Look.site ? Palette.flood : Palette.working }
    /// Lines picked in the code.
    static var selection: Color { Look.site ? siteSelection : Palette.working.opacity(0.25) }
}

/// A button in the editor's bars: its icon, and a soft fill while what it
/// shows is open.
struct EditorBarButton<Label: View>: View {
    let help: String
    var on = false
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .foregroundStyle(on ? Palette.text : Palette.muted)
                .frame(width: 28, height: 26)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(on ? EditorInk.row : hovering ? EditorInk.row.opacity(0.6) : .clear)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A worded button anywhere in the editor. Its icon, its words and the room
/// around them are all the button, and it looks like one.
struct EditorButtonStyle: ButtonStyle {
    enum Kind {
        case plain
        /// The one to press next.
        case main
        /// Throws something away.
        case destructive
    }

    var kind = Kind.plain

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, kind: kind) }

    private struct Face: View {
        let configuration: Configuration
        let kind: Kind
        @Environment(\.isEnabled) private var enabled
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            let over = hovering && enabled
            configuration.label
                .font(Fonts.sans(12, .medium))
                .foregroundStyle(kind == .main ? Palette.onInverse : kind == .destructive ? Palette.errorText
                    : over ? Palette.text : Palette.textSecondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(kind == .main ? Palette.inverse.opacity(over ? 0.9 : 1) : over ? EditorInk.row : EditorInk.side, in: shape)
                .overlay { if kind != .main { shape.strokeBorder(EditorInk.edge) } }
                .opacity(!enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// An icon and words, for a button.
struct EditorButtonLabel: View {
    let title: String
    let icon: String
    /// The icon after the words, for one that points the way on.
    var iconLast = false

    var body: some View {
        HStack(spacing: 5) {
            if !iconLast { image }
            Text(title).lineLimit(1)
            if iconLast { image }
        }
    }

    private var image: some View { Image(systemName: icon).font(.system(size: 10.5, weight: .medium)) }
}

/// A cross that closes or clears what it's beside: small to look at, with
/// enough room around it to hit.
struct CrossButton: View {
    let help: String
    var size: CGFloat = 20
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VectorIcon(glyph: .close, size: 10)
                .foregroundStyle(hovering ? Palette.text : Palette.muted)
                .frame(width: size, height: size)
                .background(hovering ? EditorInk.row : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// A row or a tab that is a button as it's drawn, without the dimming a
/// plain button has while pressed.
struct AsDrawnButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.contentShape(Rectangle()) }
}
