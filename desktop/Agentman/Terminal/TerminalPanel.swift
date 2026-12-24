import AppKit
import SwiftUI

/// The terminal under the editor, in the manner of VS Code's and Bolt's
/// panels: a row of shells, each a tab, with new, clear, stop and hide at
/// its end, over the shell in front.
struct TerminalPanel: View {
    let store: EditorStore
    /// Hides it: under the editor, and under the conversation. In the main
    /// window's side panel it closes like the panel's other tabs instead.
    var hide: (() -> Void)?
    /// Moves it, in the main window, between under the conversation and the
    /// side panel.
    var move: TerminalMove?
    /// Draws a hairline along the top edge (under the editor or conversation);
    /// omitted inside the side panel, whose own header already draws one.
    var topLine = true
    /// Under an editor's code: its row of shells is flat on the code's own
    /// colour, a line above it and no boxes.
    var inEditor = false

    var body: some View {
        // Flat, joined to what's above it by a line, as the editor's tabs are.
        panel
            .background(TerminalColors.surface(inEditor: inEditor))
    }

    private var panel: some View {
        VStack(spacing: 0) {
            if topLine { Rectangle().fill(TerminalColors.line).frame(height: 1) }
            HStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 0) {
                            ForEach(store.terminals.filter { !store.isSplitHalf($0.id) }) { session in
                                TerminalTab(store: store, session: session, active: session.id == store.activeTerminalID,
                                            split: store.splitPartner(of: session.id) != nil, flat: inEditor)
                                    .id(session.id)
                            }
                            EditorBarButton(help: "New terminal (⌃⇧`)") { store.newTerminal() } label: {
                                VectorIcon(glyph: .plus, size: 13.5)
                            }
                            .padding(.horizontal, 4)
                        }
                    }
                    // The open tab in view, a new one past the edge included.
                    .task(id: store.activeTerminalID) {
                        try? await Task.sleep(for: .milliseconds(50))
                        if let id = store.activeTerminalID { proxy.scrollTo(id) }
                    }
                }
                Spacer(minLength: 4)
                HStack(spacing: 2) {
                    if let session = focused, let run = session.run {
                        CommandControls(store: store, run: run)
                    } else if let session = focused, session.exited {
                        Button { session.restart() } label: { EditorButtonLabel(title: "Restart", icon: "arrow.clockwise") }
                            .buttonStyle(EditorButtonStyle())
                            .fixedSize()
                            .help("Start this shell again")
                    }
                    if store.splitPartner(of: store.activeTerminalID) == nil {
                        EditorBarButton(help: "Split terminal right") { store.splitTerminal() } label: {
                            VectorIcon(glyph: .columns, size: 13.5)
                        }
                        .disabled(store.activeTerminal == nil)
                    } else {
                        EditorBarButton(help: "Close right split", on: true) { store.unsplitTerminal() } label: {
                            VectorIcon(glyph: .columns, size: 13.5, lineWidth: 1.8)
                        }
                    }
                    if let move {
                        EditorBarButton(help: move.help, action: move.action) {
                            AppIcon(symbol: move.symbol, size: 13.5)
                        }
                    }
                    if let hide {
                        EditorBarButton(help: "Hide terminal (⌃`)", action: hide) {
                            VectorIcon(glyph: .close, size: 12.5)
                        }
                    }
                }
                .padding(.trailing, 6)
            }
            .frame(height: 32)
            .background {
                if !inEditor {
                    ZStack(alignment: .bottom) {
                        TerminalColors.bar
                        Rectangle().fill(TerminalColors.line).frame(height: 1)
                    }
                }
            }

            // Every shell keeps its place here, shown or not, so none is
            // made again when tabs change; a split tab shows two side by side.
            GeometryReader { geometry in
                let right = store.splitPartner(of: store.activeTerminalID)?.id
                let half = right == nil ? geometry.size.width : (geometry.size.width - 1) / 2
                ZStack(alignment: .topLeading) {
                    TerminalColors.surface(inEditor: inEditor)
                    ForEach(store.terminals) { session in
                        let isRight = session.id == right
                        TerminalHost(session: session, visible: session.id == store.activeTerminalID || isRight, inEditor: inEditor)
                            .padding(.leading, inEditor ? 16 : 10)
                            .padding(.top, 6)
                            .frame(width: half, height: geometry.size.height)
                            .offset(x: isRight ? half + 1 : 0)
                    }
                    if right != nil {
                        Rectangle().fill(EditorInk.line).frame(width: 1, height: geometry.size.height).offset(x: half)
                    }
                }
            }
        }
    }

    /// The shell with the keyboard, of the one or two showing; else the
    /// one in front.
    private var focused: TerminalSession? {
        let showing = [store.activeTerminal, store.splitPartner(of: store.activeTerminalID)].compactMap { $0 }
        return showing.first { $0.view.window?.firstResponder === $0.view } ?? store.activeTerminal
    }
}

/// The ground behind a shell, matching `AgentmanTerminalView.nativeBackgroundColor`
/// in both New and Classic themes so the active tab joins seamlessly into it.
private enum TerminalColors {
    static let classic = Color(light: 0xFFFFFF, dark: 0x000000)
    /// The row of shells in the main window, in the main window's colours.
    static var bar: Color { Look.site ? EditorInk.side : Palette.sidebar }
    static var line: Color { Look.site ? EditorInk.line : Palette.line }
    static func surface(inEditor: Bool) -> Color { Look.site || inEditor ? EditorInk.code : classic }
}

/// Where a terminal in the main window can go instead, and how.
struct TerminalMove {
    let symbol: String
    let help: String
    let action: () -> Void

    @MainActor static let toBottom = TerminalMove(symbol: "rectangle.bottomhalf.inset.filled", help: "Dock terminal at bottom") {
        RightPanel.dockTerminal(.bottom)
    }
    @MainActor static let toSide = TerminalMove(symbol: "rectangle.righthalf.inset.filled", help: "Dock terminal on side") {
        RightPanel.dockTerminal(.side)
    }
}

/// Beside a command's tab: the page it serves, running it again, stopping it.
private struct CommandControls: View {
    let store: EditorStore
    let run: CommandRun

    var body: some View {
        if let page = run.page {
            PageLink(page: page)
            Rectangle().fill(EditorInk.edge).frame(width: 1, height: 12).padding(.horizontal, 5)
        }
        EditorBarButton(help: run.isRunning ? "Stop and run again" : "Run again") {
            store.run(store.commands.command(run.command.id) ?? run.command)
        } label: {
            VectorIcon(glyph: .reload, size: 13.5)
        }
        .disabled(store.startingAgain.contains(run.command.id))
        if run.isRunning {
            EditorBarButton(help: "Stop") { store.stop(run.command) } label: {
                StopSquare(size: 10).opacity(run.stopping ? 0.45 : 1)
            }
            .disabled(run.stopping)
        }
    }

    private struct PageLink: View {
        let page: URL
        @State private var hovering = false

        var body: some View {
            Button { LocalPage.open(page) } label: {
                HStack(spacing: 5) {
                    Text("Open \(LocalPage.label(page))").font(Fonts.sans(12, .medium)).lineLimit(1)
                    VectorIcon(glyph: .arrowUpRight, size: 10).foregroundStyle(Palette.muted)
                }
                .foregroundStyle(hovering ? Palette.text : Palette.textSecondary)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(hovering ? EditorInk.row.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .onHover { hovering = $0 }
            .help(page.absoluteString)
        }
    }
}

private struct TerminalTab: View {
    let store: EditorStore
    let session: TerminalSession
    let active: Bool
    /// Split in two, a shell beside it.
    var split = false
    /// In an editor: a name and no box, the open one in full colour.
    var flat = false
    @State private var hovering = false

    var body: some View {
        Button {
            session.staysOutOfTheWay = false
            store.activeTerminalID = session.id
            // In front already, showing it changes nothing.
            if active { session.takeKeyboard() }
        } label: {
            HStack(spacing: 6) {
                if let run = session.run, !split {
                    CommandMark(icon: run.command.icon, run: run, startingAgain: store.startingAgain.contains(run.command.id), size: 12)
                } else {
                    VectorIcon(glyph: split ? .columns : .terminal, size: 12)
                        .foregroundStyle(active ? Palette.muted : Palette.faint)
                }
                Text(session.title)
                    .font(Fonts.sans(12, active ? .medium : .regular))
                    .foregroundStyle(active || hovering ? Palette.text : Palette.muted)
                    .lineLimit(1)
            }
            .padding(.leading, 11)
            // Room for the cross.
            .padding(.trailing, 6 + 18 + 6)
            .frame(height: 32)
            .modifier(TerminalTabBox(active: active, hovering: hovering, shown: !flat))
        }
        .buttonStyle(AsDrawnButtonStyle())
        .focusable(false)
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityValue(CommandMark.words(session.run) ?? "")
        .help(session.run.map(\.command.command) ?? "")
        .overlay(alignment: .trailing) {
            if hovering || active {
                CrossButton(help: split ? "Stop and close both" : "Stop and close", size: 18, action: close)
                    .padding(.trailing, 6)
            }
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Clear") { session.clear() }
            Button("Stop and Close", action: close)
        }
    }

    /// A split tab closes whole, both its shells.
    private func close() {
        if let right = store.splitPartner(of: session.id) { store.closeTerminal(right) }
        store.closeTerminal(session)
    }
}

/// The main window's box around a shell's tab: the open one in the shell's
/// own colour with an accent top edge, joined into it.
private struct TerminalTabBox: ViewModifier {
    let active: Bool
    let hovering: Bool
    let shown: Bool

    func body(content: Content) -> some View {
        content
            .background(!shown ? .clear : active ? TerminalColors.surface(inEditor: false) : hovering ? EditorInk.row.opacity(0.5) : .clear)
            .overlay(alignment: .top) {
                if shown, active { Rectangle().fill(EditorInk.accent).frame(height: 2) }
            }
            .overlay(alignment: .bottom) {
                if shown, !active { Rectangle().fill(TerminalColors.line).frame(height: 1) }
            }
            .overlay(alignment: .trailing) {
                if shown { Rectangle().fill(TerminalColors.line).frame(width: 1) }
            }
    }
}

/// Holds a shell's view, which outlives any one window: closing the editor
/// and opening it again moves the same view, screen and scrollback into the
/// new window.
private struct TerminalHost: NSViewRepresentable {
    let session: TerminalSession
    let visible: Bool
    let inEditor: Bool

    func makeNSView(context: Context) -> TerminalContainer {
        let host = TerminalContainer(session: session, inEditor: inEditor)
        host.arrive()
        return host
    }

    func updateNSView(_ host: TerminalContainer, context: Context) {
        host.adoptIfNobodyHas()
        let wasHidden = host.isHidden
        host.isHidden = !visible
        if visible && (wasHidden || context.coordinator.first) {
            context.coordinator.first = false
            // The keyboard goes to the shell once it is in a window. A shell
            // started by the same click that shows the terminal isn't in one
            // yet a moment later, and the keyboard used to stay where it was
            // until the terminal was hidden and shown again.
            if session.staysOutOfTheWay { return }
            host.wantsKeyboard = true
            DispatchQueue.main.async { host.takeKeyboardIfWanted() }
        }
    }

    static func dismantleNSView(_ host: TerminalContainer, coordinator: Coordinator) {
        host.release()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var first = true
    }
}

/// A place showing a shell, without keeping that place alive.
struct TerminalHostReference {
    weak var container: TerminalContainer?
}

/// Sizes the shell's view to itself, and only once it has a size of its
/// own.
///
/// A shell's view can only be in one place, and the main window and the
/// editor can both have the same shell open. It goes with you: the window you
/// switch to takes every shell it has open, and the keyboard too if that's
/// where you left it. Each used to take a shell back whenever it redrew, so a
/// terminal opened in the editor could be empty until it was hidden and shown
/// again. A window you aren't in says where the shell went; when the place
/// holding it goes, the one before it gets it.
final class TerminalContainer: NSView {
    let session: TerminalSession
    /// In an editor, whose colour the shell takes while it is here.
    let inEditor: Bool
    /// The shell takes the keyboard as soon as it is in a window and shown.
    var wantsKeyboard = false

    private lazy var elsewhere: NSTextField = {
        let label = NSTextField(labelWithString: "Open in another window. Click to move here.")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.isHidden = true
        addSubview(label)
        return label
    }()

    init(session: TerminalSession, inEditor: Bool) {
        self.session = session
        self.inEditor = inEditor
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// Whether the shell is here.
    var owns: Bool { session.view.superview === self }

    /// New here. Takes the shell, unless it is in the window being used:
    /// a shell started there also appears in the other window, and stays.
    func arrive() {
        guard session.view.window?.isKeyWindow == true else { return claim() }
        session.hosts.removeAll { $0.container == nil || $0.container === self }
        session.hosts.insert(TerminalHostReference(container: self), at: max(session.hosts.count - 1, 0))
        showWhereTheShellIs()
    }

    /// Takes the shell.
    func claim() {
        session.hosts.removeAll { $0.container == nil || $0.container === self }
        session.hosts.append(TerminalHostReference(container: self))
        adopt()
    }

    /// This place is going: the one before it gets the shell.
    func release() {
        let held = owns
        session.hosts.removeAll { $0.container == nil || $0.container === self }
        stopWatchingWindow()
        if held { session.view.removeFromSuperview() }
        let open = session.hosts.compactMap(\.container)
        if held { (open.last { $0.window != nil } ?? open.last)?.adopt() }
    }

    func adoptIfNobodyHas() {
        if session.view.superview == nil { adopt() }
    }

    private func adopt() {
        if !owns { addSubview(session.view) }
        session.view.inEditor = inEditor
        if bounds.width > 0 && bounds.height > 0 { session.view.frame = bounds }
        for host in session.hosts.compactMap(\.container) { host.showWhereTheShellIs() }
        showWhereTheShellIs()
    }

    private func showWhereTheShellIs() {
        elsewhere.isHidden = owns
        placeNote()
    }

    private func placeNote() {
        elsewhere.frame = NSRect(x: 12, y: (bounds.height - 18) / 2, width: max(bounds.width - 24, 0), height: 18)
    }

    /// Showing the note, a click brings the shell here.
    func bringHere() {
        claim()
        wantsKeyboard = true
        takeKeyboardIfWanted()
    }

    override func mouseDown(with event: NSEvent) {
        if owns { super.mouseDown(with: event) } else { bringHere() }
    }

    func takeKeyboardIfWanted() {
        guard wantsKeyboard, !isHidden, owns, let window else { return }
        wantsKeyboard = false
        window.makeFirstResponder(session.view)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        watchWindow()
        guard let window else { return }
        if window.isKeyWindow && !owns { claim() }
        takeKeyboardIfWanted()
        // Opened here, but the shell is in the window being used.
        if !owns { wantsKeyboard = false }
    }

    private var windowWatchers: [NSObjectProtocol] = []
    /// The shell had the keyboard when this window was left.
    private var hadKeyboard = false

    private func stopWatchingWindow() {
        windowWatchers.forEach(NotificationCenter.default.removeObserver)
        windowWatchers = []
    }

    private func watchWindow() {
        stopWatchingWindow()
        guard let window else { return }
        let center = NotificationCenter.default
        windowWatchers = [
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowBecameKey() }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.windowLostKey() }
            },
        ]
    }

    private func windowBecameKey() {
        if !owns { claim() }
        if hadKeyboard {
            hadKeyboard = false
            wantsKeyboard = true
            takeKeyboardIfWanted()
        }
    }

    private func windowLostKey() {
        hadKeyboard = owns && window?.firstResponder === session.view
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        guard bounds.width > 0 && bounds.height > 0 else { return }
        if owns { session.view.frame = bounds }
        placeNote()
    }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        if subview === session.view, bounds.width > 0 && bounds.height > 0 { subview.frame = bounds }
    }
}

/// The horizontal seam over the terminal, dragged vertically to resize it and
/// double-clicked to restore its default height. Backed by an AppKit NSView
/// in its own 6pt layout strip (no negative padding) so adjacent NSViews such
/// as Monaco's WKWebView and SwiftTerm never swallow hover or drag events, and
/// tracked in screen coordinates so moving the divider never fights itself.
struct PanelDivider: View {
    @Binding var height: Double
    let maximum: Double
    var minimum: Double = 120
    var defaultHeight: Double = 260
    /// The colour of what is under it.
    var under = Look.site ? EditorInk.side : Palette.sidebar
    @State private var start: Double?
    @State private var hovering = false
    @State private var dragging = false

    static func clamped(_ value: Double, minimum: Double = 120, maximum: Double) -> Double {
        min(max(value, minimum), max(maximum, minimum))
    }

    static func dragged(from start: Double, delta: CGFloat, minimum: Double = 120, maximum: Double) -> Double {
        clamped(start + Double(delta), minimum: minimum, maximum: maximum)
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                Color.clear
                under
            }
            Rectangle()
                .fill(dragging ? EditorInk.accent.opacity(0.6) : hovering ? Palette.muted.opacity(0.45) : EditorInk.line)
                .frame(height: dragging || hovering ? 2 : 1)
            ResizeDragHandle(
                axis: .vertical,
                onStart: {
                    start = Self.clamped(height, minimum: minimum, maximum: maximum)
                },
                onDelta: { delta in
                    let from = start ?? Self.clamped(height, minimum: minimum, maximum: maximum)
                    start = from
                    height = Self.dragged(from: from, delta: delta, minimum: minimum, maximum: maximum)
                },
                onEnd: { start = nil },
                onDoubleClick: {
                    height = Self.clamped(defaultHeight, minimum: minimum, maximum: maximum)
                },
                onHover: { hovering = $0 },
                onDragging: { dragging = $0 }
            )
        }
        .frame(height: 6)
        .accessibilityHidden(true)
    }
}

/// AppKit drag handle used by PanelDivider and ColumnDivider so mouse tracking
/// uses global screen coordinates (`NSEvent.mouseLocation`) and stays reliable
/// beside WKWebView (Monaco) and SwiftTerm views inside HSplitView.
enum ResizeDragAxis {
    case vertical
    case horizontal

    var cursor: NSCursor {
        switch self {
        case .vertical: .resizeUpDown
        case .horizontal: .resizeLeftRight
        }
    }
}

struct ResizeDragHandle: NSViewRepresentable {
    let axis: ResizeDragAxis
    let onStart: () -> Void
    let onDelta: (CGFloat) -> Void
    let onEnd: () -> Void
    let onDoubleClick: () -> Void
    let onHover: (Bool) -> Void
    let onDragging: (Bool) -> Void

    func makeNSView(context: Context) -> ResizeDragNSView {
        let view = ResizeDragNSView(axis: axis)
        sync(view)
        return view
    }

    func updateNSView(_ view: ResizeDragNSView, context: Context) {
        sync(view)
    }

    private func sync(_ view: ResizeDragNSView) {
        view.axis = axis
        view.onStart = onStart
        view.onDelta = onDelta
        view.onEnd = onEnd
        view.onDoubleClick = onDoubleClick
        view.onHover = onHover
        view.onDragging = onDragging
    }
}

final class ResizeDragNSView: NSView {
    var axis: ResizeDragAxis {
        didSet {
            if axis != oldValue { window?.invalidateCursorRects(for: self) }
        }
    }
    var onStart: () -> Void = {}
    var onDelta: (CGFloat) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var onDoubleClick: () -> Void = {}
    var onHover: (Bool) -> Void = { _ in }
    var onDragging: (Bool) -> Void = { _ in }

    private var dragOrigin: NSPoint?
    private var dragging = false
    private var tracking: NSTrackingArea?

    init(axis: ResizeDragAxis) {
        self.axis = axis
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        super.resetCursorRects()
        addCursorRect(bounds, cursor: axis.cursor)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        onHover(true)
    }

    override func mouseExited(with event: NSEvent) {
        onHover(false)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onDoubleClick()
            return
        }
        beginDrag(at: NSEvent.mouseLocation)
    }

    override func mouseDragged(with event: NSEvent) {
        continueDrag(at: NSEvent.mouseLocation)
    }

    override func mouseUp(with event: NSEvent) {
        finishDrag()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil, dragging {
            finishDrag()
        }
    }

    /// Exposed for unit tests to simulate screen-coordinate drags directly.
    func beginDrag(at screenPoint: NSPoint) {
        dragOrigin = screenPoint
        dragging = true
        onDragging(true)
        onStart()
        axis.cursor.set()
    }

    func continueDrag(at screenPoint: NSPoint) {
        guard dragging, let origin = dragOrigin else { return }
        let delta: CGFloat = switch axis {
        case .vertical: screenPoint.y - origin.y
        case .horizontal: origin.x - screenPoint.x
        }
        axis.cursor.set()
        onDelta(delta)
    }

    func finishDrag() {
        guard dragging else { return }
        dragging = false
        dragOrigin = nil
        onDragging(false)
        onEnd()
        window?.invalidateCursorRects(for: self)
    }
}
