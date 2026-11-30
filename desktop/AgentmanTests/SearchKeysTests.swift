import SwiftUI
import XCTest
@testable import Agentman

/// ⌘K over a box that has the keyboard: the search takes it, and ↓ and ↩
/// pick a row, with real key presses.
extension SiteShotsTests {
    func testSearchTakesTheKeyboardAndTheArrowsMove() throws {
        func settle(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
        func press(_ window: NSWindow, _ characters: String, code: UInt16) {
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, characters: characters,
                                             charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
                window.sendEvent(event)
            }
            settle(0.2)
        }
        let down = String(UnicodeScalar(UInt16(NSDownArrowFunctionKey))!)

        func choose(downs: Int) throws -> String {
            let world = try world(fresh: true)
            world.store.selection = .manager
            let window = normalWindow(ContentView(), size: CGSize(width: 1280, height: 800), store: world.store)
            defer { window.orderOut(nil) }
            let content = try XCTUnwrap(window.contentView)
            // The box on Today has the keyboard, as it does after typing there.
            if let box = Self.views(MessageTextView.self, in: content).first { window.makeFirstResponder(box) }
            world.store.showPalette = true
            settle(0.8)
            let editor = window.firstResponder as? NSTextView
            XCTAssertEqual(editor?.isFieldEditor, true, "The search box has the keyboard, not \(String(describing: window.firstResponder))")
            for _ in 0..<downs { press(window, down, code: 125) }
            press(window, "\r", code: 36)
            XCTAssertFalse(world.store.showPalette, "↩ chose a row")
            return String(describing: world.store.selection)
        }

        let first = try choose(downs: 0)
        let second = try choose(downs: 1)
        XCTAssertTrue(first.contains("agent"), first)
        XCTAssertTrue(second.contains("agent"), second)
        XCTAssertNotEqual(first, second, "↓ moved to the next row")
    }

    func testRenderSearch2() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        defer { ThemeChoice.shared.theme = theme }
        for (look, dark) in [(AppTheme.site, false), (.site, true), (.classic, false)] {
            ThemeChoice.shared.theme = look
            let world = try world()
            world.store.selection = .agent("a")
            world.store.showPalette = true
            try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: dark, store: world.store, wait: 1.5,
                      to: shots.appendingPathComponent("search-\(look == .site ? "new" : "classic")-\(dark ? "dark" : "light").png"))
        }
    }
}
