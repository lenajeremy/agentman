import AppKit
import SwiftUI

extension EnvironmentValues {
    /// Closes the drop-down a row is in.
    @Entry var closeDropMenu: () -> Void = {}
}

/// A menu drawn as the board draws it, in place of the Mac's own: a card
/// under its button, with icons, a quiet heading, notes and keys. Esc, a
/// click elsewhere, or picking a row closes it.
struct DropMenu<Label: View, Content: View>: View {
    @Binding var open: Bool
    /// Which edge of the button the card lines up with.
    var edge: HorizontalEdge = .leading
    var width: CGFloat = 280
    /// Moves the card along, to line it up with something beside the
    /// button: a heading the button sits in, say.
    var shift: CGFloat = 0
    @ViewBuilder let label: () -> Label
    @ViewBuilder let content: () -> Content
    @State private var monitor: Any?
    @State private var cardFrame: CGRect = .zero
    @State private var buttonFrame: CGRect = .zero

    var body: some View {
        Button { open.toggle() } label: { label() }
            .buttonStyle(.plain)
            .background { GeometryReader { proxy in Color.clear.onAppear { buttonFrame = proxy.frame(in: .global) }
                .onChange(of: proxy.frame(in: .global)) { _, frame in buttonFrame = frame } } }
            .overlay(alignment: edge == .leading ? .topLeading : .topTrailing) {
                if open {
                    card
                        .offset(x: shift, y: buttonFrame.height + 6)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: open)
            .onChange(of: open) { _, now in now ? watch() : stopWatching() }
            .onDisappear { stopWatching() }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(6)
            .frame(width: width, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Palette.surface)
                    .shadow(color: .black.opacity(0.14), radius: 14, y: 8)
            }
            .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(AskInk.wellEdge) }
            .environment(\.closeDropMenu, { open = false })
            .background { GeometryReader { proxy in Color.clear.onAppear { cardFrame = proxy.frame(in: .global) }
                .onChange(of: proxy.frame(in: .global)) { _, frame in cardFrame = frame } } }
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A click outside the card and its button, or Esc, closes it.
    private func watch() {
        stopWatching()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { event in
            if event.type == .keyDown {
                if event.keyCode == 53 { open = false; return nil }
                return event
            }
            guard let view = event.window?.contentView else { open = false; return event }
            let point = CGPoint(x: event.locationInWindow.x, y: view.bounds.height - event.locationInWindow.y)
            if !cardFrame.contains(point), !buttonFrame.contains(point) { open = false }
            return event
        }
    }

    private func stopWatching() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

/// The quiet line at the top of a drop-down.
struct DropMenuHeading: View {
    let text: String
    var mono = false

    var body: some View {
        Text(text)
            .font(mono ? Fonts.mono(11.5) : Fonts.sans(11.5))
            .foregroundStyle(Palette.faint)
            // A path on one line, its middle given up first.
            .lineLimit(mono ? 1 : nil)
            .truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: !mono)
            .padding(.horizontal, 10)
            .padding(.top, 6)
            .padding(.bottom, 6)
    }
}

struct DropMenuDivider: View {
    var body: some View {
        Rectangle().fill(AskInk.hairline).frame(height: 1).padding(.horizontal, 8).padding(.vertical, 5)
    }
}

/// A row: its icon, what it does, a note when it can't ("nothing to
/// push"), and a key or a hint at the end.
struct DropMenuRow<Icon: View>: View {
    @Environment(\.closeDropMenu) private var close
    let title: String
    var note: String?
    var trailing: String?
    var enabled = true
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            close()
            action()
        } label: {
            HStack(spacing: 10) {
                if Icon.self != EmptyView.self {
                    icon().font(.system(size: 12.5, weight: .medium)).frame(width: 16, height: 16).foregroundStyle(Palette.muted)
                }
                Text(title)
                    .font(Fonts.sans(13.5))
                    .foregroundStyle(enabled ? Palette.text : Palette.faint)
                    .lineLimit(1)
                if let note {
                    Text(note).font(Fonts.sans(12)).foregroundStyle(Palette.faint).lineLimit(1)
                }
                Spacer(minLength: 8)
                if let trailing {
                    Text(trailing).font(Fonts.sans(12)).foregroundStyle(Palette.faint).lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering && enabled ? AskInk.chip : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .onHover { hovering = $0 }
    }
}

extension DropMenuRow where Icon == EmptyView {
    init(_ title: String, note: String? = nil, trailing: String? = nil, enabled: Bool = true, action: @escaping () -> Void) {
        self.init(title: title, note: note, trailing: trailing, enabled: enabled, icon: { EmptyView() }, action: action)
    }
}

extension DropMenuRow where Icon == AnyView {
    init(_ title: String, symbol: String, trailing: String? = nil, enabled: Bool = true, action: @escaping () -> Void) {
        let accent = VectorGlyph.accent(for: symbol)
        self.init(title: title, note: nil, trailing: trailing, enabled: enabled,
                  icon: {
                      AnyView(
                          AppIcon(symbol: symbol, size: 15, weight: accent != nil ? .duotone : .bold)
                              .foregroundStyle(accent ?? Palette.textSecondary)
                      )
                  }, action: action)
    }
}
