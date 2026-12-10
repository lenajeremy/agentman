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

    static var side: Color { Look.site ? siteSide : Palette.sidebar }
    static var code: Color { Look.site ? siteCode : Palette.surface }
    static var line: Color { Look.site ? siteLine : Palette.line }
    /// A chosen row, a button that's on.
    static var row: Color { Look.site ? siteRow : Palette.fill }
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

/// A file's kind in a few letters, coloured by its language: "TSX", "TS",
/// "{ }". Folders have none.
struct FileBadge: View {
    let name: String

    var body: some View {
        let badge = Self.badge(for: name)
        Text(badge.text)
            .font(Fonts.sans(8.5, .bold))
            .foregroundStyle(badge.colour)
            .lineLimit(1)
            .fixedSize()
            .frame(width: 22, alignment: .leading)
            .accessibilityHidden(true)
    }

    private static let tsxColor = Color(light: 0x3B82F6, dark: 0x60A5FA)
    private static let tsColor = Color(light: 0x2563EB, dark: 0x60A5FA)
    private static let jsColor = Color(light: 0xCA8A04, dark: 0xFACC15)
    private static let jsonColor = Color(light: 0xD97706, dark: 0xFBBF24)
    private static let mdColor = Color(light: 0x6B7280, dark: 0x9CA3AF)
    private static let swiftColor = Color(light: 0xF05138, dark: 0xFF7A5C)
    private static let goColor = Color(light: 0x00ADD8, dark: 0x38C6EA)
    private static let pyColor = Color(light: 0x3776AB, dark: 0x6BA3D6)
    private static let rsColor = Color(light: 0xB7410E, dark: 0xE0703C)
    private static let cssColor = Color(light: 0x7C3AED, dark: 0xA78BFA)
    private static let htmlColor = Color(light: 0xE34F26, dark: 0xF07A55)
    private static let ymlColor = Color(light: 0xCB171E, dark: 0xF05A5F)
    private static let tomlColor = Color(light: 0x9C4221, dark: 0xD9774A)
    private static let shColor = Color(light: 0x4EAA25, dark: 0x7CCB55)
    private static let sqlColor = Color(light: 0x0E7490, dark: 0x22B8D6)
    private static let imgColor = Color(light: 0x7C5CFF, dark: 0x9A80FF)
    private static let dockerColor = Color(light: 0x2496ED, dark: 0x5AB4F5)
    private static let defaultColor = Color(light: 0x9A9A9A, dark: 0x7A7A7A)

    nonisolated static func badge(for name: String) -> (text: String, colour: Color) {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension
        switch ext {
        case "tsx": return ("TSX", tsxColor)
        case "ts", "mts", "cts": return ("TS", tsColor)
        case "jsx": return ("JSX", jsColor)
        case "js", "mjs", "cjs": return ("JS", jsColor)
        case "json", "jsonc": return ("{ }", jsonColor)
        case "md", "mdx", "markdown": return ("MD", mdColor)
        case "swift": return ("SW", swiftColor)
        case "go": return ("GO", goColor)
        case "py": return ("PY", pyColor)
        case "rs": return ("RS", rsColor)
        case "css", "scss", "sass", "less": return ("CSS", cssColor)
        case "html", "htm": return ("<>", htmlColor)
        case "yml", "yaml": return ("YML", ymlColor)
        case "toml": return ("TML", tomlColor)
        case "sh", "bash", "zsh": return ("SH", shColor)
        case "sql": return ("SQL", sqlColor)
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "ico": return ("IMG", imgColor)
        default:
            if lower.hasPrefix(".env") { return ("ENV", mdColor) }
            if lower == "dockerfile" { return ("DK", dockerColor) }
            return (ext.isEmpty ? "·" : String(ext.prefix(3)).uppercased(), defaultColor)
        }
    }
}
