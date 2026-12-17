import AppKit
import SwiftUI
import XCTest
@testable import Agentman

/// The editor's window can't be made smaller than its columns: the tree and
/// room for the code, and the agent's panel when it is open. It used to have
/// no minimum, and its columns ran past the window's right edge, taking the
/// buttons at the end of its top bar with them.
extension SiteShotsTests {
    func testTheEditorIsNeverSmallerThanItsColumns() throws {
        let world = try world(fresh: true)
        let root = try XCTUnwrap(world.folders["storefront"])
        let editor = EditorRegistry.shared.store(for: root.path)
        editors.append(editor)
        editor.open("src/checkout/CheckoutSheet.tsx")
        for panel in [false, true] {
            editor.showAgentPanel = panel
            let hosting = NSHostingView(rootView: EditorWindow(folder: root.path, client: world.store.client).environment(world.store))
            hosting.sizingOptions = [.minSize]
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                                  styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.alphaValue = 0
            window.contentView = hosting
            window.orderFrontRegardless()
            RunLoop.main.run(until: Date().addingTimeInterval(1))
            let least = window.contentMinSize
            let wanted = panel ? EditorWindow.minimumWithPanel : EditorWindow.minimumWidth
            XCTAssertGreaterThanOrEqual(least.width, wanted, "panel \(panel): the window could be \(least.width) wide")
            XCTAssertGreaterThanOrEqual(least.height, EditorWindow.minimumHeight, "panel \(panel): the window could be \(least.height) tall")
            window.orderOut(nil)
        }
    }

    /// The editor's horizontal bottom terminal resizes past 40% up to the
    /// window's ceiling, stays clamped inside the same bounds the divider uses,
    /// and its AppKit drag handle wins hit-testing beside Monaco's WKWebView.
    func testEditorTerminalIsResizable() throws {
        // Bounds stay consistent between short, laptop, and tall windows.
        XCTAssertEqual(EditorWindow.maxTerminalHeight(window: 420), 200)
        XCTAssertEqual(EditorWindow.maxTerminalHeight(window: 800), 580)
        XCTAssertEqual(EditorWindow.maxTerminalHeight(window: 1200), 900)
        XCTAssertEqual(EditorWindow.terminalHeight(dragged: 460, window: 800), 460, "grows past the old 40% cap")
        XCTAssertEqual(EditorWindow.terminalHeight(dragged: 80, window: 800), 120, "clamps at minimum")
        XCTAssertEqual(EditorWindow.terminalHeight(dragged: 900, window: 800), 580, "clamps at maxTerminalHeight")

        let defaults = UserDefaults.standard
        let priorHeight = defaults.object(forKey: "terminalHeight")
        let priorPanelWidth = defaults.object(forKey: "agentPanelWidth")
        defer {
            if let priorHeight { defaults.set(priorHeight, forKey: "terminalHeight") } else { defaults.removeObject(forKey: "terminalHeight") }
            if let priorPanelWidth { defaults.set(priorPanelWidth, forKey: "agentPanelWidth") } else { defaults.removeObject(forKey: "agentPanelWidth") }
        }
        defaults.set(260.0, forKey: "terminalHeight")
        defaults.set(400.0, forKey: "agentPanelWidth")

        let world = try world(fresh: true)
        let root = try XCTUnwrap(world.folders["storefront"])
        let editor = EditorRegistry.shared.store(for: root.path)
        editors.append(editor)
        editor.open("src/checkout/CheckoutSheet.tsx")
        editor.showTerminal = true
        editor.showAgentPanel = true

        let hosting = NSHostingView(rootView: EditorWindow(folder: root.path, client: world.store.client).environment(world.store))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = hosting
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        for _ in 0..<15 { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }

        func findHandles(in view: NSView) -> [ResizeDragNSView] {
            var found: [ResizeDragNSView] = []
            if let handle = view as? ResizeDragNSView { found.append(handle) }
            for sub in view.subviews { found.append(contentsOf: findHandles(in: sub)) }
            return found
        }
        let content = try XCTUnwrap(window.contentView)
        let handles = findHandles(in: content)
        let vertical = try XCTUnwrap(handles.first(where: { $0.axis == .vertical }), "terminal horizontal divider handle missing")
        let columns = handles.filter { $0.axis == .horizontal }.sorted { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX }
        XCTAssertEqual(columns.count, 2, "the sidebar's and the agent column's")
        let horizontal = try XCTUnwrap(columns.last, "agent column divider handle missing")

        XCTAssertEqual(vertical.frame.height, 6, accuracy: 0.5)
        XCTAssertGreaterThan(vertical.frame.width, 200)
        XCTAssertEqual(horizontal.frame.width, 5, accuracy: 0.5)

        // Hit-testing across the full 6pt vertical divider and 5pt column divider
        // lands directly on ResizeDragNSView, not Monaco's WKWebView.
        func hitAt(_ view: NSView, _ pointInView: NSPoint) -> NSView? {
            let inContent = view.convert(pointInView, to: content)
            let inSuper = content.superview.map { content.convert(inContent, to: $0) } ?? inContent
            return content.hitTest(inSuper)
        }
        for y in [CGFloat(1), vertical.bounds.midY, vertical.bounds.maxY - 1] {
            let hit = hitAt(vertical, NSPoint(x: vertical.bounds.midX, y: y))
            XCTAssertTrue(hit === vertical, "expected vertical divider hit at y=\(y) to reach ResizeDragNSView, got \(String(describing: hit))")
        }
        let colHit = hitAt(horizontal, NSPoint(x: horizontal.bounds.midX, y: horizontal.bounds.midY))
        XCTAssertTrue(colHit === horizontal, "expected column divider hit to reach ResizeDragNSView, got \(String(describing: colHit))")

        // Dragging up by 180pt grows the terminal smoothly from 260 to 440 (past the old 320pt cap)
        // and physically moves the divider up by ~180pt in the window.
        let yBefore = vertical.convert(vertical.bounds, to: nil).minY
        vertical.beginDrag(at: NSPoint(x: 400, y: 300))
        vertical.continueDrag(at: NSPoint(x: 400, y: 380))
        vertical.continueDrag(at: NSPoint(x: 400, y: 480))
        vertical.finishDrag()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(defaults.double(forKey: "terminalHeight"), 440, accuracy: 0.5)
        let yAfterGrow = vertical.convert(vertical.bounds, to: nil).minY
        XCTAssertEqual(yAfterGrow - yBefore, 180, accuracy: 2.0, "terminal layout actually grew by 180pt")

        // Dragging back down clamps cleanly at 120pt.
        vertical.beginDrag(at: NSPoint(x: 400, y: 480))
        vertical.continueDrag(at: NSPoint(x: 400, y: 100))
        vertical.finishDrag()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(defaults.double(forKey: "terminalHeight"), 120, accuracy: 0.5)

        // Starting a drag when UserDefaults holds a stale out-of-range height (like 847.5)
        // clamps the drag start to the visible ceiling so dragging down responds immediately.
        defaults.set(847.5, forKey: "terminalHeight")
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        let maxHeight = Double(EditorWindow.maxTerminalHeight(window: content.bounds.height))
        vertical.beginDrag(at: NSPoint(x: 400, y: 500))
        vertical.continueDrag(at: NSPoint(x: 400, y: 450))
        vertical.finishDrag()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(defaults.double(forKey: "terminalHeight"), maxHeight - 50, accuracy: 2.0,
                       "dragging down from a stale stored height responds immediately with no dead zone")

        // Double-click restores default height.
        vertical.onDoubleClick()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(defaults.double(forKey: "terminalHeight"), EditorWindow.defaultTerminalHeight, accuracy: 0.5)

        // Dragging the column divider left widens the agent panel smoothly.
        horizontal.beginDrag(at: NSPoint(x: 800, y: 400))
        horizontal.continueDrag(at: NSPoint(x: 720, y: 400))
        horizontal.finishDrag()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(defaults.double(forKey: "agentPanelWidth"), 480, accuracy: 0.5)
    }
}
