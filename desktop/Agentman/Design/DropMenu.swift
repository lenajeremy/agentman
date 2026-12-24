import AppKit
import SwiftUI

// MARK: - Environment & Shared State

extension EnvironmentValues {
    /// Closes the active menu tree (root + any open submenu).
    @Entry var closeDropMenu: () -> Void = {}
    @Entry var menuNav: MenuNavigationModel? = nil
    @Entry var menuHighlightNS: Namespace.ID? = nil
    @Entry var menuInlineMode: Bool = false
    @Entry var menuDepth: Int = 0
}

/// Visual role of a menu row.
enum DropMenuRole: Sendable, Equatable {
    case normal
    case destructive
}

/// Preferred opening side for a button-anchored `DropMenu`.
enum DropMenuVerticalEdge: Sendable, Equatable {
    case bottom
    case top
}

/// A row registered with its enclosing menu card for unified hover + keyboard
/// navigation (`↑`, `↓`, `→`, `Return`).
@MainActor
struct MenuRegisteredItem {
    let id: UUID
    var minY: CGFloat
    var enabled: Bool
    var isSubmenu: Bool
    var trigger: () -> Void
    var openSubmenu: (() -> Void)?
}

/// Per-card interaction state: active hovered/focused row, press feedback,
/// visual-order keyboard traversal, and active submenu coordination.
@MainActor @Observable
final class MenuNavigationModel {
    var activeID: UUID? = nil
    var pressedID: UUID? = nil
    var openSubmenuID: UUID? = nil
    var initialHighlightIndex: Int? = nil
    /// What was typed with the menu open, for one that finds by typing; nil
    /// in one that doesn't, and there keys go on to the window.
    var typed: String? = nil
    /// Counts moves made with the arrows, for a list that scrolls to follow
    /// them, and not the pointer.
    private(set) var keyMoves = 0
    private var appliedInitialHighlight = false
    private var items: [UUID: MenuRegisteredItem] = [:]

    init(initialHighlightIndex: Int? = nil) {
        self.initialHighlightIndex = initialHighlightIndex
    }

    var orderedEnabledItems: [MenuRegisteredItem] {
        items.values
            .filter(\.enabled)
            .sorted { $0.minY < $1.minY }
    }

    func register(_ item: MenuRegisteredItem) {
        var next = item
        if let existing = items[item.id], next.minY == 0, existing.minY != 0 {
            next.minY = existing.minY
        }
        items[item.id] = next
        applyInitialHighlightIfNeeded()
    }

    func updateY(_ id: UUID, minY: CGFloat) {
        guard var existing = items[id] else { return }
        if abs(existing.minY - minY) > 0.5 {
            existing.minY = minY
            items[id] = existing
            applyInitialHighlightIfNeeded()
        }
    }

    func unregister(_ id: UUID) {
        items.removeValue(forKey: id)
        if activeID == id { activeID = nil }
        if pressedID == id { pressedID = nil }
        if openSubmenuID == id { openSubmenuID = nil }
    }

    private func applyInitialHighlightIfNeeded() {
        guard !appliedInitialHighlight, let target = initialHighlightIndex else { return }
        let ordered = orderedEnabledItems
        guard ordered.indices.contains(target) else { return }
        // Wait until rows have reported distinct vertical positions when multiple items exist.
        if ordered.count > 1 && ordered.allSatisfy({ $0.minY == 0 }) { return }
        activeID = ordered[target].id
        appliedInitialHighlight = true
    }

    /// The first row lit, once the rows left after typing are in place.
    func selectFirst() { activeID = orderedEnabledItems.first?.id }

    func moveSelection(delta: Int) {
        let ordered = orderedEnabledItems
        guard !ordered.isEmpty else { return }
        defer { keyMoves += 1 }
        if let activeID, let idx = ordered.firstIndex(where: { $0.id == activeID }) {
            let next = (idx + delta + ordered.count) % ordered.count
            self.activeID = ordered[next].id
        } else {
            self.activeID = delta >= 0 ? ordered.first?.id : ordered.last?.id
        }
    }

    func activateSelected() -> Bool {
        guard let activeID, let item = items[activeID], item.enabled else { return false }
        if item.isSubmenu, let openSubmenu = item.openSubmenu {
            openSubmenu()
            return true
        }
        item.trigger()
        return true
    }

    func openSelectedSubmenu() -> Bool {
        guard let activeID, let item = items[activeID], item.enabled, item.isSubmenu,
              let openSubmenu = item.openSubmenu else { return false }
        openSubmenu()
        return true
    }
}

// MARK: - Floating NSPanel Menu Engine

/// Borderless, non-activating floating panel that renders Agentman's custom
/// menus cleanly above split views, scroll views, and window bounds without
/// stealing focus from the active window.
@MainActor
private final class FloatingMenuPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
private final class MenuHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
}

/// Manages the single active floating menu tree (root menu + optional submenu),
/// screen clamping, auto-flipping, keyboard navigation, and outside-click
/// dismissal.
@MainActor
final class MenuPanelPresenter {
    static let shared = MenuPanelPresenter()

    nonisolated static let shadowInsetX: CGFloat = 22
    nonisolated static let shadowInsetTop: CGFloat = 14
    nonisolated static let shadowInsetBottom: CGFloat = 26

    @MainActor
    private final class PanelEntry {
        let id: UUID
        let panel: FloatingMenuPanel
        let hostingView: NSHostingView<AnyView>
        let nav: MenuNavigationModel
        weak var parentWindow: NSWindow?
        var cardWidth: CGFloat
        var cardHeight: CGFloat
        var anchorRect: CGRect
        var preferredVerticalEdge: DropMenuVerticalEdge
        var edge: HorizontalEdge
        var shift: CGFloat
        var isContextMenu: Bool
        var isSubmenu: Bool

        init(
            id: UUID,
            panel: FloatingMenuPanel,
            hostingView: NSHostingView<AnyView>,
            nav: MenuNavigationModel,
            parentWindow: NSWindow?,
            cardWidth: CGFloat,
            cardHeight: CGFloat,
            anchorRect: CGRect,
            preferredVerticalEdge: DropMenuVerticalEdge,
            edge: HorizontalEdge,
            shift: CGFloat,
            isContextMenu: Bool,
            isSubmenu: Bool
        ) {
            self.id = id
            self.panel = panel
            self.hostingView = hostingView
            self.nav = nav
            self.parentWindow = parentWindow
            self.cardWidth = cardWidth
            self.cardHeight = cardHeight
            self.anchorRect = anchorRect
            self.preferredVerticalEdge = preferredVerticalEdge
            self.edge = edge
            self.shift = shift
            self.isContextMenu = isContextMenu
            self.isSubmenu = isSubmenu
        }

        var visibleCardFrame: CGRect {
            let f = panel.frame
            return CGRect(
                x: f.minX + MenuPanelPresenter.shadowInsetX,
                y: f.minY + MenuPanelPresenter.shadowInsetBottom,
                width: max(0, f.width - MenuPanelPresenter.shadowInsetX * 2),
                height: max(0, f.height - MenuPanelPresenter.shadowInsetTop - MenuPanelPresenter.shadowInsetBottom)
            )
        }
    }

    private var root: PanelEntry?
    private var submenu: PanelEntry?
    private var onRootClose: (() -> Void)?
    private var rootAnchorRect: CGRect = .zero
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var observers: [NSObjectProtocol] = []
    private var submenuCloseWork: DispatchWorkItem?
    private var submenuOpenWork: DispatchWorkItem?

    var isOpen: Bool { root != nil }

    /// The menu's identity, for `close(_:)`; nil when it couldn't be shown.
    func showDropdown<Header: View, Content: View>(
        from anchorView: NSView,
        edge: HorizontalEdge = .leading,
        preferredVerticalEdge: DropMenuVerticalEdge = .bottom,
        width: CGFloat = 280,
        shift: CGFloat = 0,
        onClose: @escaping () -> Void,
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder content: @escaping () -> Content
    ) -> UUID? {
        guard let window = anchorView.window else {
            onClose()
            return nil
        }
        let rectInWindow = anchorView.convert(anchorView.bounds, to: nil)
        let anchorScreen = window.convertToScreen(rectInWindow)
        return presentRoot(
            anchorScreen: anchorScreen,
            in: window,
            edge: edge,
            preferredVerticalEdge: preferredVerticalEdge,
            width: width,
            shift: shift,
            isContextMenu: false,
            onClose: onClose,
            header: header,
            content: content
        )
    }

    func showContextMenu<Header: View, Content: View>(
        at screenPoint: NSPoint,
        in window: NSWindow,
        width: CGFloat = 264,
        onClose: @escaping () -> Void = {},
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder content: @escaping () -> Content
    ) {
        let anchorScreen = CGRect(x: screenPoint.x, y: screenPoint.y, width: 1, height: 1)
        presentRoot(
            anchorScreen: anchorScreen,
            in: window,
            edge: .leading,
            preferredVerticalEdge: .bottom,
            width: width,
            shift: 0,
            isContextMenu: true,
            onClose: onClose,
            header: header,
            content: content
        )
    }

    @discardableResult
    private func presentRoot<Header: View, Content: View>(
        anchorScreen: CGRect,
        in window: NSWindow,
        edge: HorizontalEdge,
        preferredVerticalEdge: DropMenuVerticalEdge,
        width: CGFloat,
        shift: CGFloat,
        isContextMenu: Bool,
        onClose: @escaping () -> Void,
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder content: @escaping () -> Content
    ) -> UUID {
        dismiss(notify: true)

        let id = UUID()
        let nav = MenuNavigationModel()
        let screen = Self.screen(containing: anchorScreen) ?? window.screen ?? NSScreen.main
        let visibleScreen = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let maxHeight = max(220, visibleScreen.height - 28)

        let (initialAnchor, initialFromBottom) = Self.estimateOrigin(
            anchorRect: anchorScreen,
            visibleScreen: visibleScreen,
            preferredVerticalEdge: preferredVerticalEdge,
            edge: edge,
            isContextMenu: isContextMenu,
            estimatedHeight: 260
        )

        let bodyView = AnyView(
            FloatingMenuHostView(
                width: width,
                maxHeight: maxHeight,
                nav: nav,
                scaleAnchor: initialAnchor,
                fromBottom: initialFromBottom,
                depth: 0,
                close: { [weak self] in self?.dismiss(notify: true) },
                onHeightChange: { [weak self] newHeight in
                    self?.resize(entryID: id, cardHeight: newHeight)
                },
                header: header,
                content: content
            )
        )

        let hosting = MenuHostingView(rootView: bodyView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        let measured = hosting.fittingSize
        let cardHeight = min(max(measured.height - Self.shadowInsetTop - Self.shadowInsetBottom, 44), maxHeight)

        let frame = Self.computePanelFrame(
            anchorRect: anchorScreen,
            cardWidth: width,
            cardHeight: cardHeight,
            visibleScreen: visibleScreen,
            edge: edge,
            preferredVerticalEdge: preferredVerticalEdge,
            shift: shift,
            isContextMenu: isContextMenu
        )

        let panel = makePanel(over: window, frame: frame, appearance: window.effectiveAppearance, hosting: hosting)
        window.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)

        let entry = PanelEntry(
            id: id,
            panel: panel,
            hostingView: hosting,
            nav: nav,
            parentWindow: window,
            cardWidth: width,
            cardHeight: cardHeight,
            anchorRect: anchorScreen,
            preferredVerticalEdge: preferredVerticalEdge,
            edge: edge,
            shift: shift,
            isContextMenu: isContextMenu,
            isSubmenu: false
        )
        root = entry
        rootAnchorRect = isContextMenu ? .zero : anchorScreen
        onRootClose = onClose
        installMonitors(for: window)
        return id
    }

    func scheduleOpenSubmenu<Content: View>(
        rowID: UUID,
        anchorScreen: CGRect,
        width: CGFloat = 228,
        immediate: Bool = false,
        @ViewBuilder content: @escaping () -> Content
    ) {
        cancelSubmenuTimers()
        if submenu?.id == rowID { return }

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.openSubmenuNow(rowID: rowID, anchorScreen: anchorScreen, width: width, content: content)
            }
        }
        submenuOpenWork = work
        if immediate {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.085, execute: work)
        }
    }

    func scheduleCloseSubmenu(delay: TimeInterval = 0.14) {
        submenuOpenWork?.cancel()
        submenuOpenWork = nil
        submenuCloseWork?.cancel()

        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let sub = self.submenu else { return }
                let mouse = NSEvent.mouseLocation
                // Keep submenu alive while pointer is inside it or moving across the narrow seam.
                if sub.visibleCardFrame.insetBy(dx: -12, dy: -8).contains(mouse) { return }
                self.closeSubmenu()
            }
        }
        submenuCloseWork = work
        if delay <= 0 {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    func cancelSubmenuClose() {
        submenuCloseWork?.cancel()
        submenuCloseWork = nil
    }

    private func cancelSubmenuTimers() {
        submenuOpenWork?.cancel()
        submenuOpenWork = nil
        submenuCloseWork?.cancel()
        submenuCloseWork = nil
    }

    private func openSubmenuNow<Content: View>(
        rowID: UUID,
        anchorScreen: CGRect,
        width: CGFloat,
        @ViewBuilder content: @escaping () -> Content
    ) {
        guard let root, let window = root.parentWindow else { return }
        closeSubmenu()

        let nav = MenuNavigationModel()
        let screen = Self.screen(containing: anchorScreen) ?? window.screen ?? NSScreen.main
        let visibleScreen = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let maxHeight = max(200, visibleScreen.height - 28)

        let opensLeft = (anchorScreen.maxX + 6 + width) > (visibleScreen.maxX - 8)
        let scaleAnchor: UnitPoint = opensLeft ? .topTrailing : .topLeading

        let bodyView = AnyView(
            FloatingMenuHostView(
                width: width,
                maxHeight: maxHeight,
                nav: nav,
                scaleAnchor: scaleAnchor,
                fromBottom: false,
                depth: 1,
                close: { [weak self] in self?.dismiss(notify: true) },
                onHeightChange: { [weak self] newHeight in
                    self?.resizeSubmenu(rowID: rowID, cardHeight: newHeight)
                },
                header: { EmptyView() },
                content: content
            )
        )

        let hosting = MenuHostingView(rootView: bodyView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        let measured = hosting.fittingSize
        let cardHeight = min(max(measured.height - Self.shadowInsetTop - Self.shadowInsetBottom, 44), maxHeight)

        let frame = Self.computeSubmenuFrame(
            rowScreenRect: anchorScreen,
            parentCardRect: root.visibleCardFrame,
            cardWidth: width,
            cardHeight: cardHeight,
            visibleScreen: visibleScreen
        )

        let panel = makePanel(over: window, frame: frame, appearance: root.panel.appearance ?? window.effectiveAppearance, hosting: hosting)
        root.panel.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)

        root.nav.openSubmenuID = rowID
        submenu = PanelEntry(
            id: rowID,
            panel: panel,
            hostingView: hosting,
            nav: nav,
            parentWindow: window,
            cardWidth: width,
            cardHeight: cardHeight,
            anchorRect: anchorScreen,
            preferredVerticalEdge: .bottom,
            edge: opensLeft ? .trailing : .leading,
            shift: 0,
            isContextMenu: false,
            isSubmenu: true
        )
    }

    func closeSubmenu() {
        cancelSubmenuTimers()
        guard let sub = submenu else { return }
        root?.panel.removeChildWindow(sub.panel)
        sub.panel.orderOut(nil)
        submenu = nil
        root?.nav.openSubmenuID = nil
    }

    /// Closes one menu, if it is still the one showing: another may have
    /// taken its place before its button heard that it closed.
    func close(_ id: UUID?) {
        guard let id, root?.id == id else { return }
        dismiss(notify: false)
    }

    func dismiss(notify: Bool = true) {
        cancelSubmenuTimers()
        closeSubmenu()
        removeMonitors()
        if let root {
            root.parentWindow?.removeChildWindow(root.panel)
            root.panel.orderOut(nil)
        }
        let callback = onRootClose
        root = nil
        onRootClose = nil
        rootAnchorRect = .zero
        if notify { callback?() }
    }

    private func resize(entryID: UUID, cardHeight: CGFloat) {
        guard let root, root.id == entryID, abs(root.cardHeight - cardHeight) > 1 else { return }
        let screen = Self.screen(containing: root.anchorRect) ?? root.parentWindow?.screen ?? NSScreen.main
        let visibleScreen = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        root.cardHeight = min(cardHeight, max(220, visibleScreen.height - 28))
        let newFrame = Self.computePanelFrame(
            anchorRect: root.anchorRect,
            cardWidth: root.cardWidth,
            cardHeight: root.cardHeight,
            visibleScreen: visibleScreen,
            edge: root.edge,
            preferredVerticalEdge: root.preferredVerticalEdge,
            shift: root.shift,
            isContextMenu: root.isContextMenu
        )
        root.panel.setFrame(newFrame, display: true)
    }

    private func resizeSubmenu(rowID: UUID, cardHeight: CGFloat) {
        guard let root, let sub = submenu, sub.id == rowID, abs(sub.cardHeight - cardHeight) > 1 else { return }
        let screen = Self.screen(containing: sub.anchorRect) ?? root.parentWindow?.screen ?? NSScreen.main
        let visibleScreen = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        sub.cardHeight = min(cardHeight, max(200, visibleScreen.height - 28))
        let newFrame = Self.computeSubmenuFrame(
            rowScreenRect: sub.anchorRect,
            parentCardRect: root.visibleCardFrame,
            cardWidth: sub.cardWidth,
            cardHeight: sub.cardHeight,
            visibleScreen: visibleScreen
        )
        sub.panel.setFrame(newFrame, display: true)
    }

    /// As opaque as the window it is over: a test's is never seen.
    private func makePanel(over window: NSWindow, frame: CGRect, appearance: NSAppearance?, hosting: NSHostingView<AnyView>) -> FloatingMenuPanel {
        let panel = FloatingMenuPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        panel.isMovable = false
        panel.hidesOnDeactivate = true
        panel.acceptsMouseMovedEvents = true
        panel.appearance = appearance
        panel.contentView = hosting
        panel.alphaValue = window.alphaValue
        return panel
    }

    private func installMonitors(for window: NSWindow) {
        removeMonitors()

        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]
        ) { [weak self] event in
            guard let self, let root = self.root else { return event }

            if event.type == .keyDown {
                return self.handleKeyDown(event)
            }

            let screenPoint: NSPoint
            if let eventWindow = event.window {
                screenPoint = eventWindow.convertPoint(toScreen: event.locationInWindow)
            } else {
                screenPoint = NSEvent.mouseLocation
            }

            // Inside either the root menu card or active submenu card: let SwiftUI handle it.
            if root.visibleCardFrame.contains(screenPoint) {
                return event
            }
            if let sub = self.submenu, sub.visibleCardFrame.contains(screenPoint) {
                return event
            }

            // Clicking the trigger button while open toggles cleanly closed without re-opening.
            if !root.isContextMenu && self.rootAnchorRect.contains(screenPoint) {
                self.dismiss(notify: true)
                return nil
            }

            self.dismiss(notify: true)
            return event
        }

        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.dismiss(notify: true) }
        }

        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.dismiss(notify: true) }
            },
            center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.dismiss(notify: true) }
            },
            center.addObserver(forName: NSWindow.didResizeNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.dismiss(notify: true) }
            },
            center.addObserver(forName: NSWindow.didMoveNotification, object: window, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.dismiss(notify: true) }
            },
        ]
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let root else { return event }
        let targetNav = submenu?.nav ?? root.nav

        switch event.keyCode {
        case 53: // Escape
            if submenu == nil, root.nav.typed?.isEmpty == false {
                root.nav.typed = ""
            } else if submenu != nil {
                closeSubmenu()
            } else {
                dismiss(notify: true)
            }
            return nil
        case 125: // Down arrow
            targetNav.moveSelection(delta: 1)
            return nil
        case 126: // Up arrow
            targetNav.moveSelection(delta: -1)
            return nil
        case 124: // Right arrow
            if submenu == nil && root.nav.openSelectedSubmenu() {
                DispatchQueue.main.async { [weak self] in
                    self?.submenu?.nav.moveSelection(delta: 1)
                }
                return nil
            }
            return nil
        case 123: // Left arrow
            if submenu != nil {
                closeSubmenu()
                return nil
            }
            return nil
        case 36, 76: // Return / Enter
            if targetNav.activateSelected() {
                return nil
            }
            return nil
        default:
            guard submenu == nil, let typed = root.nav.typed else { return event }
            let flags = event.modifierFlags.intersection([.command, .control, .option])
            if event.keyCode == 51 { // Delete, and with ⌘ or ⌥ all of it
                root.nav.typed = flags.isEmpty ? String(typed.dropLast()) : ""
                return nil
            }
            guard !flags.contains(.command), !flags.contains(.control), let characters = event.characters,
                  !characters.isEmpty, characters.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F && !(0xF700...0xF8FF).contains($0.value) })
            else { return event }
            root.nav.typed = typed + characters
            return nil
        }
    }

    private func removeMonitors() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        for token in observers { NotificationCenter.default.removeObserver(token) }
        observers.removeAll()
    }

    // MARK: Geometry & Screen Clamping

    static func screen(containing rect: CGRect) -> NSScreen? {
        let mid = CGPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first { $0.frame.contains(mid) }
            ?? NSScreen.screens.first { $0.frame.intersects(rect) }
    }

    static func estimateOrigin(
        anchorRect: CGRect,
        visibleScreen: CGRect,
        preferredVerticalEdge: DropMenuVerticalEdge,
        edge: HorizontalEdge,
        isContextMenu: Bool,
        estimatedHeight: CGFloat
    ) -> (UnitPoint, Bool) {
        let gap: CGFloat = isContextMenu ? 2 : 6
        let roomBelow = anchorRect.minY - visibleScreen.minY - gap - 8
        let roomAbove = visibleScreen.maxY - anchorRect.maxY - gap - 8
        let opensAbove: Bool
        if preferredVerticalEdge == .top {
            opensAbove = roomAbove >= min(estimatedHeight, 180) || roomAbove >= roomBelow
        } else {
            opensAbove = roomBelow < min(estimatedHeight, 180) && roomAbove > roomBelow
        }
        let anchor: UnitPoint = switch (opensAbove, edge) {
        case (false, .leading): .topLeading
        case (false, .trailing): .topTrailing
        case (true, .leading): .bottomLeading
        case (true, .trailing): .bottomTrailing
        }
        return (anchor, opensAbove)
    }

    static func computePanelFrame(
        anchorRect: CGRect,
        cardWidth: CGFloat,
        cardHeight: CGFloat,
        visibleScreen: CGRect,
        edge: HorizontalEdge,
        preferredVerticalEdge: DropMenuVerticalEdge,
        shift: CGFloat,
        isContextMenu: Bool
    ) -> CGRect {
        let margin: CGFloat = 8
        let gap: CGFloat = isContextMenu ? 2 : 6

        var cardX: CGFloat
        if isContextMenu {
            cardX = anchorRect.minX + 2
            if cardX + cardWidth > visibleScreen.maxX - margin {
                cardX = anchorRect.minX - cardWidth - 2
            }
        } else if edge == .leading {
            cardX = anchorRect.minX + shift
        } else {
            cardX = anchorRect.maxX - cardWidth + shift
        }
        cardX = min(max(cardX, visibleScreen.minX + margin), max(visibleScreen.minX + margin, visibleScreen.maxX - margin - cardWidth))

        let belowY = anchorRect.minY - gap - cardHeight
        let aboveY = anchorRect.maxY + gap
        let cardY: CGFloat
        if preferredVerticalEdge == .top {
            if aboveY + cardHeight <= visibleScreen.maxY - margin {
                cardY = aboveY
            } else if belowY >= visibleScreen.minY + margin {
                cardY = belowY
            } else {
                cardY = min(max(aboveY, visibleScreen.minY + margin), visibleScreen.maxY - margin - cardHeight)
            }
        } else {
            if belowY >= visibleScreen.minY + margin {
                cardY = belowY
            } else if aboveY + cardHeight <= visibleScreen.maxY - margin {
                cardY = aboveY
            } else {
                cardY = min(max(belowY, visibleScreen.minY + margin), visibleScreen.maxY - margin - cardHeight)
            }
        }

        return CGRect(
            x: (cardX - shadowInsetX).rounded(),
            y: (cardY - shadowInsetBottom).rounded(),
            width: (cardWidth + shadowInsetX * 2).rounded(),
            height: (cardHeight + shadowInsetTop + shadowInsetBottom).rounded()
        )
    }

    static func computeSubmenuFrame(
        rowScreenRect: CGRect,
        parentCardRect: CGRect,
        cardWidth: CGFloat,
        cardHeight: CGFloat,
        visibleScreen: CGRect
    ) -> CGRect {
        let margin: CGFloat = 8
        let gap: CGFloat = 6

        let rightX = parentCardRect.maxX + gap
        let leftX = parentCardRect.minX - gap - cardWidth
        var cardX = (rightX + cardWidth <= visibleScreen.maxX - margin) ? rightX : leftX
        cardX = min(max(cardX, visibleScreen.minX + margin), max(visibleScreen.minX + margin, visibleScreen.maxX - margin - cardWidth))

        // Align first row with the parent row (accounting for 6pt card top padding).
        var cardY = rowScreenRect.maxY + 6 - cardHeight
        cardY = min(max(cardY, visibleScreen.minY + margin), max(visibleScreen.minY + margin, visibleScreen.maxY - margin - cardHeight))

        return CGRect(
            x: (cardX - shadowInsetX).rounded(),
            y: (cardY - shadowInsetBottom).rounded(),
            width: (cardWidth + shadowInsetX * 2).rounded(),
            height: (cardHeight + shadowInsetTop + shadowInsetBottom).rounded()
        )
    }
}

/// Host wrapper rendered inside the transparent floating `NSPanel`.
private struct FloatingMenuHostView<Header: View, Content: View>: View {
    let width: CGFloat
    let maxHeight: CGFloat
    let nav: MenuNavigationModel
    let scaleAnchor: UnitPoint
    let fromBottom: Bool
    let depth: Int
    let close: () -> Void
    let onHeightChange: (CGFloat) -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        DropMenuCard(
            width: width,
            maxHeight: maxHeight,
            nav: nav,
            depth: depth,
            close: close,
            header: header,
            content: content
        )
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            if newHeight > 10 { onHeightChange(newHeight) }
        }
        .scaleEffect(appeared || reduceMotion ? 1.0 : 0.95, anchor: scaleAnchor)
        .offset(y: appeared || reduceMotion ? 0 : (fromBottom ? 5 : -5))
        .opacity(appeared ? 1.0 : 0.0)
        .padding(.horizontal, MenuPanelPresenter.shadowInsetX)
        .padding(.top, MenuPanelPresenter.shadowInsetTop)
        .padding(.bottom, MenuPanelPresenter.shadowInsetBottom)
        .onAppear {
            if reduceMotion {
                withAnimation(.easeOut(duration: 0.1)) { appeared = true }
            } else {
                withAnimation(.spring(response: 0.17, dampingFraction: 0.92)) { appeared = true }
            }
        }
    }
}

// MARK: - Anchor & Right-Click AppKit Bridges

/// Captures the live `NSView` behind a `DropMenu` trigger so the floating
/// panel aligns to its exact screen coordinates.
private struct MenuAnchorBridge: NSViewRepresentable {
    let capture: (NSView) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { capture(view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { capture(nsView) }
    }
}

/// Transparent overlay that intercepts ONLY right-click and Control-click,
/// passing 100% of left-clicks, hover, scroll, and drag events straight through
/// to underlying SwiftUI controls and `List` rows.
private struct RightClickInterceptor: NSViewRepresentable {
    let onTrigger: (NSPoint, NSWindow) -> Void

    func makeNSView(context: Context) -> RightClickCatcherView {
        let view = RightClickCatcherView()
        view.onTrigger = onTrigger
        return view
    }

    func updateNSView(_ nsView: RightClickCatcherView, context: Context) {
        nsView.onTrigger = onTrigger
    }
}

private final class RightClickCatcherView: NSView {
    var onTrigger: ((NSPoint, NSWindow) -> Void)?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let event = NSApp.currentEvent else { return nil }
        let isContextTrigger = event.type == .rightMouseDown
            || (event.type == .leftMouseDown && event.modifierFlags.contains(.control))
        guard isContextTrigger else { return nil }
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func rightMouseDown(with event: NSEvent) {
        trigger(from: event)
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            trigger(from: event)
        } else {
            super.mouseDown(with: event)
        }
    }

    private func trigger(from event: NSEvent) {
        guard let window else { return }
        let screenPoint = window.convertPoint(toScreen: event.locationInWindow)
        onTrigger?(screenPoint, window)
    }
}

// MARK: - Public DropMenu & Context Menu API

/// Agentman's crafted dropdown menu: a floating tactile card anchored to its
/// trigger button, with rich context headers, section eyebrows, gliding spring
/// selection pills, sculpted keycaps, cascading submenus, and keyboard
/// navigation. Falls back to an inline overlay for headless snapshot tests.
struct DropMenu<Label: View, Header: View, Content: View>: View {
    @Binding var open: Bool
    var edge: HorizontalEdge = .leading
    var preferredVerticalEdge: DropMenuVerticalEdge = .bottom
    var width: CGFloat = 280
    var shift: CGFloat = 0
    @ViewBuilder let label: () -> Label
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    @State private var anchorView: NSView?
    @State private var buttonHeight: CGFloat = 28
    @State private var inlineNav = MenuNavigationModel()
    /// The menu this button opened.
    @State private var shown: UUID?

    private var usesInlineOverlay: Bool {
        #if DEBUG
        if AgentThreadView.pictureMenu != nil || SidebarRail.pictureSpacesMenu { return true }
        #endif
        return anchorView?.window?.isVisible != true
    }

    var body: some View {
        Button {
            open.toggle()
        } label: {
            label()
        }
        .buttonStyle(.plain)
        .background {
            MenuAnchorBridge { anchorView = $0 }
                .allowsHitTesting(false)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { buttonHeight = $0 }
        .overlay(alignment: overlayAlignment) {
            if open && usesInlineOverlay {
                DropMenuCard(
                    width: width,
                    maxHeight: 520,
                    nav: inlineNav,
                    depth: 0,
                    inlineMode: true,
                    close: { open = false },
                    header: header,
                    content: content
                )
                .offset(
                    x: shift,
                    y: preferredVerticalEdge == .bottom ? (buttonHeight + 6) : -(buttonHeight + 6)
                )
                .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: edge == .leading ? .topLeading : .topTrailing)))
            }
        }
        .animation(.spring(response: 0.17, dampingFraction: 0.92), value: open)
        .onChange(of: open) { _, isNowOpen in
            if isNowOpen {
                guard !usesInlineOverlay, let anchorView else { return }
                shown = MenuPanelPresenter.shared.showDropdown(
                    from: anchorView,
                    edge: edge,
                    preferredVerticalEdge: preferredVerticalEdge,
                    width: width,
                    shift: shift,
                    onClose: { if open { open = false } },
                    header: header,
                    content: content
                )
            } else {
                MenuPanelPresenter.shared.close(shown)
                shown = nil
            }
        }
        .onDisappear {
            if open && !usesInlineOverlay {
                MenuPanelPresenter.shared.close(shown)
                open = false
            }
        }
    }

    private var overlayAlignment: Alignment {
        switch (preferredVerticalEdge, edge) {
        case (.bottom, .leading): .topLeading
        case (.bottom, .trailing): .topTrailing
        case (.top, .leading): .bottomLeading
        case (.top, .trailing): .bottomTrailing
        }
    }
}

extension DropMenu where Header == EmptyView {
    init(
        open: Binding<Bool>,
        edge: HorizontalEdge = .leading,
        preferredVerticalEdge: DropMenuVerticalEdge = .bottom,
        width: CGFloat = 280,
        shift: CGFloat = 0,
        @ViewBuilder label: @escaping () -> Label,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(
            open: open,
            edge: edge,
            preferredVerticalEdge: preferredVerticalEdge,
            width: width,
            shift: shift,
            label: label,
            header: { EmptyView() },
            content: content
        )
    }
}

extension View {
    /// Replaces stock macOS right-click `.contextMenu` with Agentman's crafted
    /// floating menu card, preserving native left-click, scroll, and hover.
    ///
    /// `onOpen` runs once the menu shows and `onClose` once it is gone, so
    /// what it opened over (the rail's list of a project's agents) can stay
    /// while it is open.
    func agentContextMenu<Header: View, Content: View>(
        width: CGFloat = 264,
        onOpen: @escaping () -> Void = {},
        onClose: @escaping () -> Void = {},
        @ViewBuilder header: @escaping () -> Header,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        overlay {
            RightClickInterceptor { screenPoint, window in
                // After, not before: showing it closes the menu open
                // before, whose onClose may be this one's.
                MenuPanelPresenter.shared.showContextMenu(
                    at: screenPoint,
                    in: window,
                    width: width,
                    onClose: onClose,
                    header: header,
                    content: content
                )
                onOpen()
            }
        }
    }

    func agentContextMenu<Content: View>(
        width: CGFloat = 264,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        agentContextMenu(width: width, header: { EmptyView() }, content: content)
    }
}

// MARK: - Surface Card

/// The visual card of every Agentman menu. Exposed directly so tests and
/// visual snapshots can render menus in isolation across themes and states.
struct DropMenuCard<Header: View, Content: View>: View {
    var width: CGFloat = 280
    var maxHeight: CGFloat = 560
    var nav: MenuNavigationModel = MenuNavigationModel()
    var depth: Int = 0
    var inlineMode: Bool = false
    var close: () -> Void = {}
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    @Namespace private var highlightNS

    private var cornerRadius: CGFloat { Look.site ? 13 : 12 }
    private var hasHeader: Bool { Header.self != EmptyView.self }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 0) {
            if hasHeader {
                header()
            }
            VStack(alignment: .leading, spacing: 2) {
                content()
            }
            .padding(.horizontal, 6)
            .padding(.top, hasHeader ? 5 : 6)
            .padding(.bottom, 6)
        }
        .frame(width: width, alignment: .leading)
        .clipShape(shape)
        .background { cardBackground(shape: shape) }
        .overlay { cardBorder(shape: shape) }
        .coordinateSpace(name: "menu-card")
        .environment(\.closeDropMenu, close)
        .environment(\.menuNav, nav)
        .environment(\.menuHighlightNS, highlightNS)
        .environment(\.menuInlineMode, inlineMode)
        .environment(\.menuDepth, depth)
        .fixedSize(horizontal: false, vertical: true)
        .onHover { inside in
            if depth > 0 && inside {
                MenuPanelPresenter.shared.cancelSubmenuClose()
            }
        }
    }

    @ViewBuilder
    private func cardBackground(shape: RoundedRectangle) -> some View {
        if Look.site {
            ZStack {
                shape
                    .fill(Color(light: 0x4A423C, dark: 0x3D342D))
                    .offset(y: 3)
                shape
                    .fill(Palette.surface)
            }
            .shadow(color: .black.opacity(0.16), radius: 16, y: 10)
        } else {
            shape
                .fill(Palette.surface)
                .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
                .shadow(color: .black.opacity(0.18), radius: 18, y: 10)
        }
    }

    @ViewBuilder
    private func cardBorder(shape: RoundedRectangle) -> some View {
        if Look.site {
            shape.strokeBorder(Palette.edge, lineWidth: 1.5)
        } else {
            shape
                .strokeBorder(Palette.line, lineWidth: 1)
                .overlay {
                    shape
                        .inset(by: 1)
                        .strokeBorder(Color.white.opacity(0.06), lineWidth: 0.75)
                }
        }
    }
}

// MARK: - Header, Section & Divider

/// Warm cream (New) or tinted (Classic) context strip sitting flush at the top
/// of a menu card: answers what the menu acts on before you scan a single row.
struct DropMenuHeader<Leading: View, Trailing: View>: View {
    var eyebrow: String? = nil
    let title: String
    var subtitle: String? = nil
    var mono: Bool = false
    @ViewBuilder let leading: () -> Leading
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 9) {
            if Leading.self != EmptyView.self {
                leading()
            }
            VStack(alignment: .leading, spacing: 2) {
                if let eyebrow {
                    Text(eyebrow)
                        .font(Fonts.mono(9.5, .semibold))
                        .tracking(1.1)
                        .textCase(.uppercase)
                        .foregroundStyle(Look.site ? Palette.prompt : Palette.muted)
                        .lineLimit(1)
                }
                Text(title)
                    .font(mono ? Fonts.mono(12, .medium) : Fonts.sans(13, .semibold))
                    .foregroundStyle(Palette.text)
                    .lineLimit(1)
                    .truncationMode(mono ? .middle : .tail)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(Fonts.sans(11))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if Trailing.self != EmptyView.self {
                trailing()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background {
            ZStack {
                Look.site ? Palette.cream : Palette.fill.opacity(0.5)
                if Look.site {
                    MenuDotGrid()
                }
            }
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Look.site ? Palette.edge.opacity(0.22) : Palette.line)
                .frame(height: 1)
        }
    }
}

extension DropMenuHeader where Leading == EmptyView, Trailing == EmptyView {
    init(eyebrow: String? = nil, title: String, subtitle: String? = nil, mono: Bool = false) {
        self.init(eyebrow: eyebrow, title: title, subtitle: subtitle, mono: mono, leading: { EmptyView() }, trailing: { EmptyView() })
    }
}

extension DropMenuHeader where Trailing == EmptyView {
    init(eyebrow: String? = nil, title: String, subtitle: String? = nil, mono: Bool = false, @ViewBuilder leading: @escaping () -> Leading) {
        self.init(eyebrow: eyebrow, title: title, subtitle: subtitle, mono: mono, leading: leading, trailing: { EmptyView() })
    }
}

/// Subtle micro-dot texture over cream menu headers in the New theme.
private struct MenuDotGrid: View {
    var body: some View {
        Canvas { ctx, size in
            let step: CGFloat = 8
            let dotSize: CGFloat = 1.25
            let color = Palette.creamDots
            var y: CGFloat = 4
            while y < size.height {
                var x: CGFloat = 4
                while x < size.width {
                    let rect = CGRect(x: x, y: y, width: dotSize, height: dotSize)
                    ctx.fill(Path(ellipseIn: rect), with: .color(color))
                    x += step
                }
                y += step
            }
        }
        .allowsHitTesting(false)
    }
}

/// Compact pill badge used inside menu headers (live status, diff stats, port).
struct MenuHeaderPill: View {
    let text: String
    var dot: Color? = nil
    var tint: Color = Palette.textSecondary
    var fill: Color = Palette.surface

    var body: some View {
        HStack(spacing: 4) {
            if let dot {
                Circle()
                    .fill(dot)
                    .frame(width: 6, height: 6)
            }
            Text(text)
                .font(Fonts.mono(10, .medium))
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 6.5)
        .frame(height: 19)
        .background(fill, in: Capsule())
        .overlay {
            Capsule().strokeBorder(Look.site ? Palette.edge.opacity(0.28) : Palette.line, lineWidth: 1)
        }
        .fixedSize()
    }

    static func status(_ state: SessionState) -> MenuHeaderPill {
        switch state {
        case .busy:
            MenuHeaderPill(text: "working", dot: Palette.working, tint: Palette.workingText, fill: Palette.workingWash)
        case .waitingInput:
            MenuHeaderPill(text: "needs you", dot: Palette.needsYou, tint: Palette.needsYouText, fill: Palette.needsYouWash)
        case .idle:
            MenuHeaderPill(text: "idle", dot: Palette.faint, tint: Palette.muted, fill: Palette.surface)
        case .ended:
            MenuHeaderPill(text: "ended", dot: Palette.faint, tint: Palette.faint, fill: Palette.surface)
        case .unknown:
            MenuHeaderPill(text: "ready", dot: Palette.faint, tint: Palette.muted, fill: Palette.surface)
        }
    }
}

/// Editorial mono section label inside a menu card.
struct DropMenuSection: View {
    let title: String

    init(_ title: String) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(Fonts.mono(9.5, .semibold))
            .tracking(1.1)
            .textCase(.uppercase)
            .foregroundStyle(Palette.faint)
            .padding(.horizontal, 10)
            .padding(.top, 7)
            .padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Backward-compatible inline heading for menus without a top header band.
struct DropMenuHeading: View {
    let text: String
    var mono = false

    var body: some View {
        Text(text)
            .font(mono ? Fonts.mono(11.5, .medium) : Fonts.mono(10, .semibold))
            .tracking(mono ? 0 : 0.9)
            .textCase(mono ? nil : .uppercase)
            .foregroundStyle(Palette.faint)
            .lineLimit(mono ? 1 : nil)
            .truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: !mono)
            .padding(.horizontal, 10)
            .padding(.top, 5)
            .padding(.bottom, 5)
    }
}

struct DropMenuDivider: View {
    var body: some View {
        Rectangle()
            .fill(Look.site ? Palette.edge.opacity(0.14) : Palette.line)
            .frame(height: 1)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
    }
}

// MARK: - Sculpted KeyCaps & Highlight Pill

/// Renders keyboard shortcuts (`⌃\``, `⌥⌘C`, `/btw`) as miniature tactile
/// keycaps instead of bare faint text.
struct MenuKeyCaps: View {
    let text: String
    var active: Bool = false

    static func looksLikeShortcut(_ value: String) -> Bool {
        if value.hasPrefix("/") && !value.contains(" ") { return true }
        return value.contains(where: { "⌘⌃⌥⇧⏎⎋".contains($0) })
    }

    private var tokens: [String] {
        if text.hasPrefix("/") || text.lowercased() == "esc" {
            return [text]
        }
        if text.contains(where: { "⌘⌃⌥⇧".contains($0) }) {
            return text.map(String.init)
        }
        return [text]
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                Text(token)
                    .font(Fonts.mono(10.5, .medium))
                    .foregroundStyle(active ? Palette.text : Palette.textSecondary.opacity(0.82))
                    .padding(.horizontal, token.count == 1 ? 4 : 5.5)
                    .frame(minWidth: 19, minHeight: 19)
                    .background {
                        let cap = RoundedRectangle(cornerRadius: 5, style: .continuous)
                        ZStack {
                            if Look.site {
                                cap.fill(Color(light: 0x4A423C, dark: 0x3D342D).opacity(active ? 0.42 : 0.3)).offset(y: 1)
                            }
                            cap.fill(active ? Palette.surface : AskInk.well)
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(
                                Look.site ? Palette.edge.opacity(active ? 0.5 : 0.36) : Palette.line,
                                lineWidth: 1
                            )
                    }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Shared gliding selection pill background used by rows, toggles, and submenus.
private struct MenuActivePill: View {
    let role: DropMenuRole

    private var fill: Color {
        if role == .destructive { return Palette.errorWash }
        return Look.site ? Color(light: 0xFFF0E2, dark: 0x2B1C13) : Palette.fill
    }

    private var border: Color {
        if role == .destructive { return Palette.error.opacity(0.45) }
        return Look.site ? Palette.edge.opacity(0.52) : Palette.line
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        shape
            .fill(fill)
            .overlay {
                shape.strokeBorder(border, lineWidth: Look.site ? 1.25 : 1)
            }
    }
}

/// Uniform `22×22` icon slot with a subtle elevated tile when the row is active.
/// Keeps every glyph aligned and strictly monotone (never mixing duotone).
private struct MenuIconSlot<Content: View>: View {
    let active: Bool
    let role: DropMenuRole
    let enabled: Bool
    @ViewBuilder let content: () -> Content

    private var glyphColor: Color {
        if !enabled { return Palette.faint }
        if role == .destructive { return active ? Palette.error : Palette.errorText }
        if active { return Look.site ? Palette.prompt : Palette.working }
        return Palette.textSecondary
    }

    var body: some View {
        content()
            .foregroundStyle(glyphColor)
            .scaleEffect(active && enabled ? 1.06 : 1.0)
            .frame(width: 22, height: 22)
            .background {
                if active && enabled {
                    let tile = RoundedRectangle(cornerRadius: 6, style: .continuous)
                    tile
                        .fill(role == .destructive ? Palette.error.opacity(0.13) : Palette.surface)
                        .overlay {
                            tile.strokeBorder(
                                role == .destructive
                                    ? Palette.error.opacity(0.32)
                                    : (Look.site ? Palette.edge.opacity(0.28) : Palette.line),
                                lineWidth: 1
                            )
                        }
                }
            }
            .animation(.spring(response: 0.16, dampingFraction: 0.88), value: active)
    }
}

/// Custom button style delivering instant pointer-down scale feedback without
/// interfering with ScrollViews inside tall menus.
private struct MenuRowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.985 : 1.0)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

/// A crafted menu row with uniform monochrome bold icons, gliding spring
/// selection pill, tactile press feedback, optional subtitle, active checkmark,
/// and sculpted shortcut keycaps.
struct DropMenuRow<Icon: View>: View {
    @Environment(\.closeDropMenu) private var close
    @Environment(\.menuNav) private var nav
    @Environment(\.menuHighlightNS) private var highlightNS
    @Environment(\.menuDepth) private var depth

    let title: String
    var subtitle: String? = nil
    var subtitleMono: Bool = false
    var note: String? = nil
    var trailing: String? = nil
    var shortcut: String? = nil
    var checked: Bool = false
    var role: DropMenuRole = .normal
    var enabled: Bool = true
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void

    @State private var itemID = UUID()
    @State private var localHover = false

    private var isActive: Bool {
        guard enabled else { return false }
        if let nav { return nav.activeID == itemID }
        return localHover
    }

    private var resolvedShortcut: String? {
        if let shortcut { return shortcut }
        if let trailing, MenuKeyCaps.looksLikeShortcut(trailing) { return trailing }
        return nil
    }

    private var resolvedHint: String? {
        if shortcut != nil { return trailing }
        if let trailing, !MenuKeyCaps.looksLikeShortcut(trailing) { return trailing }
        return nil
    }

    private var titleColor: Color {
        if !enabled { return Palette.faint }
        if role == .destructive { return isActive ? Palette.error : Palette.errorText }
        return Palette.text
    }

    var body: some View {
        Button {
            if enabled { fire() }
        } label: {
            HStack(spacing: 9) {
                if Icon.self != EmptyView.self {
                    MenuIconSlot(active: isActive, role: role, enabled: enabled) {
                        icon()
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(Fonts.sans(13, checked || isActive ? .medium : .regular))
                            .foregroundStyle(titleColor)
                            .lineLimit(1)
                        if let note {
                            Text(note)
                                .font(Fonts.sans(11.5))
                                .foregroundStyle(Palette.faint)
                                .lineLimit(1)
                        }
                    }
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(subtitleMono ? Fonts.mono(10.5) : Fonts.sans(11))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                Spacer(minLength: 8)
                if let resolvedHint {
                    Text(resolvedHint)
                        .font(Fonts.mono(10.5))
                        .foregroundStyle(isActive ? Palette.textSecondary : Palette.faint)
                        .lineLimit(1)
                }
                if let resolvedShortcut {
                    MenuKeyCaps(text: resolvedShortcut, active: isActive)
                }
                if checked {
                    Circle()
                        .fill(Look.site ? Palette.flood : Palette.working)
                        .frame(width: 17, height: 17)
                        .overlay {
                            VectorIcon(glyph: .check, size: 10, weight: .bold)
                                .foregroundStyle(.white)
                        }
                }
            }
            .padding(.horizontal, 9)
            .frame(minHeight: subtitle == nil ? 33 : 42)
            .padding(.vertical, subtitle == nil ? 0 : 3)
            .background {
                if isActive {
                    if let highlightNS {
                        MenuActivePill(role: role)
                            .matchedGeometryEffect(id: "menu-pill", in: highlightNS)
                    } else {
                        MenuActivePill(role: role)
                    }
                }
            }
            .animation(.spring(response: 0.16, dampingFraction: 0.92), value: nav?.activeID)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowButtonStyle())
        .disabled(!enabled)
        .onHover { hovering in
            localHover = hovering
            guard enabled else { return }
            if hovering {
                nav?.activeID = itemID
                if depth == 0 && nav?.openSubmenuID != nil {
                    MenuPanelPresenter.shared.scheduleCloseSubmenu(delay: 0.1)
                }
            } else if nav?.activeID == itemID {
                nav?.activeID = nil
            }
        }
        .accessibilityAddTraits(checked ? .isSelected : [])
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named("menu-card")).minY
        } action: { minY in
            register(minY: minY)
        }
        .onAppear { register(minY: 0) }
        .onDisappear { nav?.unregister(itemID) }
    }

    private func register(minY: CGFloat) {
        nav?.register(MenuRegisteredItem(
            id: itemID,
            minY: minY,
            enabled: enabled,
            isSubmenu: false,
            trigger: { fire() },
            openSubmenu: nil
        ))
    }

    private func fire() {
        close()
        action()
    }
}

extension DropMenuRow where Icon == EmptyView {
    init(
        _ title: String,
        subtitle: String? = nil,
        subtitleMono: Bool = false,
        note: String? = nil,
        trailing: String? = nil,
        shortcut: String? = nil,
        checked: Bool = false,
        role: DropMenuRole = .normal,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            subtitleMono: subtitleMono,
            note: note,
            trailing: trailing,
            shortcut: shortcut,
            checked: checked,
            role: role,
            enabled: enabled,
            icon: { EmptyView() },
            action: action
        )
    }
}

extension DropMenuRow where Icon == AnyView {
    /// Consistently uses `.bold` monochrome Phosphor icons across every menu
    /// row — never mixing duotone and monotone inside the same menu.
    init(
        _ title: String,
        glyph: VectorGlyph,
        subtitle: String? = nil,
        subtitleMono: Bool = false,
        note: String? = nil,
        trailing: String? = nil,
        shortcut: String? = nil,
        checked: Bool = false,
        role: DropMenuRole = .normal,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            subtitleMono: subtitleMono,
            note: note,
            trailing: trailing,
            shortcut: shortcut,
            checked: checked,
            role: role,
            enabled: enabled,
            icon: { AnyView(VectorIcon(glyph: glyph, size: 14.5, weight: .bold)) },
            action: action
        )
    }

    /// Consistently uses `.bold` monochrome icons across every menu row —
    /// never mixing duotone and monotone inside the same menu.
    init(
        _ title: String,
        symbol: String,
        subtitle: String? = nil,
        subtitleMono: Bool = false,
        note: String? = nil,
        trailing: String? = nil,
        shortcut: String? = nil,
        checked: Bool = false,
        role: DropMenuRole = .normal,
        enabled: Bool = true,
        action: @escaping () -> Void
    ) {
        self.init(
            title: title,
            subtitle: subtitle,
            subtitleMono: subtitleMono,
            note: note,
            trailing: trailing,
            shortcut: shortcut,
            checked: checked,
            role: role,
            enabled: enabled,
            icon: { AnyView(AppIcon(symbol: symbol, size: 14.5, weight: .bold)) },
            action: action
        )
    }
}

// MARK: - Inline Toggle Row

/// Boolean toggle rendered right inside a menu card with an animated pill switch.
struct DropMenuToggle: View {
    @Environment(\.menuNav) private var nav
    @Environment(\.menuHighlightNS) private var highlightNS
    @Environment(\.menuDepth) private var depth

    let title: String
    var glyph: VectorGlyph? = nil
    var subtitle: String? = nil
    var subtitleMono: Bool = false
    @Binding var isOn: Bool

    @State private var itemID = UUID()
    @State private var localHover = false

    private var isActive: Bool {
        if let nav { return nav.activeID == itemID }
        return localHover
    }

    var body: some View {
        Button {
            toggleValue()
        } label: {
            HStack(spacing: 9) {
                if let glyph {
                    MenuIconSlot(active: isActive, role: .normal, enabled: true) {
                        VectorIcon(glyph: glyph, size: 14.5, weight: .bold)
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(Fonts.sans(13, isActive ? .medium : .regular))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(Fonts.sans(11))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                compactSwitch
            }
            .padding(.horizontal, 9)
            .frame(minHeight: subtitle == nil ? 33 : 42)
            .background {
                if isActive {
                    if let highlightNS {
                        MenuActivePill(role: .normal)
                            .matchedGeometryEffect(id: "menu-pill", in: highlightNS)
                    } else {
                        MenuActivePill(role: .normal)
                    }
                }
            }
            .animation(.spring(response: 0.16, dampingFraction: 0.92), value: nav?.activeID)
            .contentShape(Rectangle())
        }
        .buttonStyle(MenuRowButtonStyle())
        .onHover { hovering in
            localHover = hovering
            if hovering {
                nav?.activeID = itemID
                if depth == 0 && nav?.openSubmenuID != nil {
                    MenuPanelPresenter.shared.scheduleCloseSubmenu(delay: 0.1)
                }
            } else if nav?.activeID == itemID {
                nav?.activeID = nil
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named("menu-card")).minY
        } action: { minY in
            register(minY: minY)
        }
        .onAppear { register(minY: 0) }
        .onDisappear { nav?.unregister(itemID) }
    }

    private var compactSwitch: some View {
        let onColor = Look.site ? Palette.switchOn : Palette.working
        return Capsule()
            .fill(isOn ? onColor : Palette.fillStrong)
            .frame(width: 28, height: 16)
            .overlay {
                if Look.site {
                    Capsule().strokeBorder(Palette.edge.opacity(isOn ? 0.6 : 0.35), lineWidth: 1)
                }
            }
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(Palette.surface)
                    .frame(width: 12, height: 12)
                    .padding(2)
                    .shadow(color: .black.opacity(0.16), radius: 1, y: 0.5)
            }
            .animation(.spring(response: 0.2, dampingFraction: 0.85), value: isOn)
    }

    private func toggleValue() {
        withAnimation(.spring(response: 0.2, dampingFraction: 0.85)) {
            isOn.toggle()
        }
    }

    private func register(minY: CGFloat) {
        nav?.register(MenuRegisteredItem(
            id: itemID,
            minY: minY,
            enabled: true,
            isSubmenu: false,
            trigger: { toggleValue() },
            openSubmenu: nil
        ))
    }
}

// MARK: - Cascading Submenu Row

/// Menu row that cascades a child floating `NSPanel` beside itself on hover,
/// click, or `→` arrow key — and expands cleanly inline in snapshot mode.
struct DropMenuSubmenu<Content: View>: View {
    @Environment(\.menuNav) private var nav
    @Environment(\.menuHighlightNS) private var highlightNS
    @Environment(\.menuInlineMode) private var inlineMode

    let title: String
    var glyph: VectorGlyph? = nil
    var detail: String? = nil
    var width: CGFloat = 224
    var initiallyExpandedInline: Bool = false
    @ViewBuilder let content: () -> Content

    @State private var itemID = UUID()
    @State private var rowView: NSView?
    @State private var localHover = false
    @State private var inlineExpanded = false

    private var isSubmenuOpen: Bool {
        if inlineMode { return inlineExpanded }
        return nav?.openSubmenuID == itemID
    }

    private var isActive: Bool {
        if !inlineMode && isSubmenuOpen { return true }
        if let nav { return nav.activeID == itemID }
        return localHover
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                if inlineMode {
                    withAnimation(.spring(response: 0.2, dampingFraction: 0.9)) {
                        inlineExpanded.toggle()
                    }
                } else {
                    openFloatingSubmenu(immediate: true)
                }
            } label: {
                HStack(spacing: 9) {
                    if let glyph {
                        MenuIconSlot(active: isActive, role: .normal, enabled: true) {
                            VectorIcon(glyph: glyph, size: 14.5, weight: .bold)
                        }
                    }
                    Text(title)
                        .font(Fonts.sans(13, isActive ? .medium : .regular))
                        .foregroundStyle(Palette.text)
                        .lineLimit(1)
                        .layoutPriority(1)
                    Spacer(minLength: 8)
                    if let detail, !detail.isEmpty {
                        Text(detail)
                            .font(Fonts.mono(10.5))
                            .foregroundStyle(Palette.muted)
                            .lineLimit(1)
                    }
                    VectorIcon(glyph: inlineMode && inlineExpanded ? .chevronDown : .forward, size: 11, weight: .bold)
                        .foregroundStyle(isActive ? (Look.site ? Palette.prompt : Palette.working) : Palette.faint)
                        .offset(x: isActive && !inlineMode ? 1.5 : 0)
                }
                .padding(.horizontal, 9)
                .frame(minHeight: 33)
                .background {
                    if isActive {
                        if let highlightNS {
                            MenuActivePill(role: .normal)
                                .matchedGeometryEffect(id: "menu-pill", in: highlightNS)
                        } else {
                            MenuActivePill(role: .normal)
                        }
                    }
                }
                .background {
                    MenuAnchorBridge { rowView = $0 }
                        .allowsHitTesting(false)
                }
                .animation(.spring(response: 0.16, dampingFraction: 0.92), value: nav?.activeID)
                .contentShape(Rectangle())
            }
            .buttonStyle(MenuRowButtonStyle())
            .onHover { hovering in
                localHover = hovering
                if hovering {
                    nav?.activeID = itemID
                    if !inlineMode {
                        openFloatingSubmenu(immediate: false)
                    }
                } else if !inlineMode {
                    if nav?.openSubmenuID == itemID {
                        MenuPanelPresenter.shared.scheduleCloseSubmenu(delay: 0.16)
                    } else if nav?.activeID == itemID {
                        nav?.activeID = nil
                    }
                }
            }

            if inlineMode && inlineExpanded {
                VStack(alignment: .leading, spacing: 2) {
                    content()
                }
                .padding(5)
                .background(
                    Look.site ? Palette.cream.opacity(0.65) : Palette.fill.opacity(0.45),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Look.site ? Palette.edge.opacity(0.22) : Palette.line, lineWidth: 1)
                }
                .padding(.horizontal, 4)
                .padding(.top, 2)
                .padding(.bottom, 3)
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named("menu-card")).minY
        } action: { minY in
            register(minY: minY)
        }
        .onAppear {
            if initiallyExpandedInline { inlineExpanded = true }
            register(minY: 0)
        }
        .onDisappear { nav?.unregister(itemID) }
    }

    private func openFloatingSubmenu(immediate: Bool) {
        guard let rowView, let window = rowView.window else { return }
        let rectInWindow = rowView.convert(rowView.bounds, to: nil)
        let screenRect = window.convertToScreen(rectInWindow)
        MenuPanelPresenter.shared.scheduleOpenSubmenu(
            rowID: itemID,
            anchorScreen: screenRect,
            width: width,
            immediate: immediate,
            content: content
        )
    }

    private func register(minY: CGFloat) {
        nav?.register(MenuRegisteredItem(
            id: itemID,
            minY: minY,
            enabled: true,
            isSubmenu: true,
            trigger: {
                if inlineMode {
                    inlineExpanded.toggle()
                } else {
                    openFloatingSubmenu(immediate: true)
                }
            },
            openSubmenu: {
                if inlineMode {
                    inlineExpanded = true
                } else {
                    openFloatingSubmenu(immediate: true)
                }
            }
        ))
    }
}
