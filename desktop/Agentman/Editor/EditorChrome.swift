import SwiftUI

/// The editor's own colours, as the board draws it: one flat surface split
/// by thin lines; the side columns and bars a warm off-white, the code, the
/// terminal and the agent white (in dark, warm near-blacks). Classic keeps
/// the app's own.
enum EditorInk {
    static var side: Color { Look.site ? Color(light: 0xFBF6F0, dark: 0x211E1B) : Palette.sidebar }
    static var code: Color { Look.site ? Color(light: 0xFFFFFF, dark: 0x1A1816) : Palette.surface }
    static var line: Color { Look.site ? Color(light: 0xEEE7DF, dark: 0x2C2724) : Palette.line }
    /// A chosen row, a button that's on.
    static var row: Color { Look.site ? Color(light: 0xF6EADD, dark: 0x2E2924) : Palette.fill }
    static var accent: Color { Look.site ? Palette.flood : Palette.working }
    /// Lines picked in the code.
    static var selection: Color { Look.site ? Color(light: 0xFDE7D4, dark: 0x46331F) : Palette.working.opacity(0.25) }
}

/// A window with one of its parts drawn in: the files at the left, the
/// terminal at the foot, the agent at the right.
struct PanelIcon: View {
    enum Part { case left, bottom, right, split }
    let part: Part

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(x: 1, y: 2, width: size.width - 2, height: size.height - 4)
            context.stroke(Path(roundedRect: rect, cornerRadius: 2.5), with: .foreground, lineWidth: 1.3)
            var line = Path()
            switch part {
            case .left:
                line.move(to: CGPoint(x: rect.minX + rect.width * 0.33, y: rect.minY))
                line.addLine(to: CGPoint(x: rect.minX + rect.width * 0.33, y: rect.maxY))
            case .right:
                line.move(to: CGPoint(x: rect.minX + rect.width * 0.67, y: rect.minY))
                line.addLine(to: CGPoint(x: rect.minX + rect.width * 0.67, y: rect.maxY))
            case .split:
                line.move(to: CGPoint(x: rect.midX, y: rect.minY))
                line.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            case .bottom:
                line.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.62))
                line.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + rect.height * 0.62))
            }
            context.stroke(line, with: .foreground, lineWidth: 1.3)
        }
        .frame(width: 15, height: 15)
    }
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

    nonisolated static func badge(for name: String) -> (text: String, colour: Color) {
        let lower = name.lowercased()
        let ext = (lower as NSString).pathExtension
        switch ext {
        case "tsx": return ("TSX", Color(light: 0x3B82F6, dark: 0x60A5FA))
        case "ts", "mts", "cts": return ("TS", Color(light: 0x2563EB, dark: 0x60A5FA))
        case "jsx": return ("JSX", Color(light: 0xCA8A04, dark: 0xFACC15))
        case "js", "mjs", "cjs": return ("JS", Color(light: 0xCA8A04, dark: 0xFACC15))
        case "json", "jsonc": return ("{ }", Color(light: 0xD97706, dark: 0xFBBF24))
        case "md", "mdx", "markdown": return ("MD", Color(light: 0x6B7280, dark: 0x9CA3AF))
        case "swift": return ("SW", Color(light: 0xF05138, dark: 0xFF7A5C))
        case "go": return ("GO", Color(light: 0x00ADD8, dark: 0x38C6EA))
        case "py": return ("PY", Color(light: 0x3776AB, dark: 0x6BA3D6))
        case "rs": return ("RS", Color(light: 0xB7410E, dark: 0xE0703C))
        case "css", "scss", "sass", "less": return ("CSS", Color(light: 0x7C3AED, dark: 0xA78BFA))
        case "html", "htm": return ("<>", Color(light: 0xE34F26, dark: 0xF07A55))
        case "yml", "yaml": return ("YML", Color(light: 0xCB171E, dark: 0xF05A5F))
        case "toml": return ("TML", Color(light: 0x9C4221, dark: 0xD9774A))
        case "sh", "bash", "zsh": return ("SH", Color(light: 0x4EAA25, dark: 0x7CCB55))
        case "sql": return ("SQL", Color(light: 0x0E7490, dark: 0x22B8D6))
        case "png", "jpg", "jpeg", "gif", "webp", "svg", "ico": return ("IMG", Color(light: 0x7C5CFF, dark: 0x9A80FF))
        default:
            if lower.hasPrefix(".env") { return ("ENV", Color(light: 0x6B7280, dark: 0x9CA3AF)) }
            if lower == "dockerfile" { return ("DK", Color(light: 0x2496ED, dark: 0x5AB4F5)) }
            return (ext.isEmpty ? "·" : String(ext.prefix(3)).uppercased(), Color(light: 0x9A9A9A, dark: 0x7A7A7A))
        }
    }
}
