import SwiftUI

/// The bar above a file, the same over its code and over its changes: where
/// the file is, and what can be done with it.
struct EditorFileBar<Trailing: View>: View {
    let store: EditorStore
    let path: String
    /// The folder shown before the name, for a file from outside this one.
    var outside: String?
    /// What's at the end, given whether there's little room: beside the
    /// agent in a small window, the code can be 320 wide.
    @ViewBuilder let trailing: (_ tight: Bool) -> Trailing
    @State private var width: CGFloat = 1000

    var body: some View {
        HStack(spacing: 6) {
            FileCrumbs(store: store, path: path, outside: outside)
            Spacer(minLength: 8)
            HStack(spacing: 6) { trailing(width < 520) }.fixedSize()
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: 34)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(EditorInk.code)
        .overlay(alignment: .bottom) { Rectangle().fill(EditorInk.line).frame(height: 1) }
    }
}

/// A button in the bar above a file. Its icon, its words and the room around
/// them are all the button.
struct FileBarButtonStyle: ButtonStyle {
    /// The one to press: Save, while there are edits.
    var main = false

    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, main: main) }

    private struct Face: View {
        let configuration: Configuration
        let main: Bool
        @State private var hovering = false

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
            configuration.label
                .font(Fonts.sans(12, .medium))
                .foregroundStyle(main ? Palette.onInverse : hovering ? Palette.text : Palette.textSecondary)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(main ? Palette.inverse.opacity(hovering ? 0.9 : 1) : hovering ? EditorInk.row : EditorInk.side, in: shape)
                .overlay { if !main { shape.strokeBorder(EditorInk.edge) } }
                .opacity(configuration.isPressed ? 0.7 : 1)
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
        }
    }
}

/// An icon and a word, for a button in the bar above a file.
struct FileBarLabel: View {
    let title: String
    let icon: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: icon).font(.system(size: 10.5, weight: .medium))
            Text(title)
        }
    }
}

/// The folders a file is in, then the file. A folder shows itself in the
/// sidebar when clicked; with little room the folders fold into a "…".
private struct FileCrumbs: View {
    let store: EditorStore
    let path: String
    let outside: String?

    private var parts: [String] { path.split(separator: "/").map(String.init) }

    var body: some View {
        let folders = parts.dropLast().indices.map { parts[...$0].joined(separator: "/") }
        ViewThatFits(in: .horizontal) {
            row(folders)
            if folders.count > 1 { row(Array(folders.suffix(1)), folded: folders.dropLast().last) }
            if !folders.isEmpty { row([], folded: folders.last) }
            file
        }
    }

    private func row(_ folders: [String], folded: String? = nil) -> some View {
        HStack(spacing: 0) {
            if let outside {
                Text(outside)
                    .font(Fonts.sans(12))
                    .foregroundStyle(Palette.muted)
                    .padding(.horizontal, 4)
                chevron
            }
            if let folded {
                Crumb(help: "Show \(folded) in the sidebar", action: { store.showInTree(folded) }) { Text("…") }
                chevron
            }
            ForEach(folders, id: \.self) { folder in
                Crumb(help: "Show \(folder) in the sidebar", action: { store.showInTree(folder) }) {
                    Text((folder as NSString).lastPathComponent)
                }
                .contextMenu { PathButtons(store: store, path: folder) }
                chevron
            }
            file
        }
        .lineLimit(1)
        .fixedSize()
    }

    @ViewBuilder
    private var file: some View {
        let name = HStack(spacing: 5) {
            FileTypeIcon(name: parts.last ?? path, size: 14)
            Text(parts.last ?? path).foregroundStyle(Palette.text).lineLimit(1).truncationMode(.middle)
        }
        if outside == nil {
            Crumb(help: "Show \(path) in the sidebar", action: { store.showInTree(path) }) { name }
                .contextMenu { PathButtons(store: store, path: path) }
        } else {
            name.font(Fonts.sans(12)).padding(.horizontal, 4)
        }
    }

    private var chevron: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 7.5, weight: .semibold))
            .foregroundStyle(Palette.faint)
            .accessibilityHidden(true)
    }
}

private struct Crumb<Label: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .font(Fonts.sans(12))
                .foregroundStyle(hovering ? Palette.text : Palette.muted)
                .padding(.horizontal, 4)
                .frame(height: 20)
                .background(hovering ? EditorInk.row : .clear, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}
