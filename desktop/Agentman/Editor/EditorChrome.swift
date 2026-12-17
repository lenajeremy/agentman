import SwiftUI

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
