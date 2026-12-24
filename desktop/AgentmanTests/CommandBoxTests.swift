import SwiftUI
import WebKit
import XCTest
@testable import Agentman

/// The commands box as used: clicked, typed to and given keys, in an editor
/// window nobody sees.
@MainActor
final class CommandBoxTests: XCTestCase {
    private var root: URL!
    private var editor: EditorStore!
    private var window: NSWindow!

    override func setUp() async throws {
        CommandChoices.defaults.removeObject(forKey: CommandChoices.key)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("box-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("one\n".utf8).write(to: root.appendingPathComponent("a.txt"))
        let jobs = (1...12).map { "job\($0):\n\t@echo job\($0)\n" }.joined()
        try Data(("dev:\n\t@sleep 60\ntest:\n\t@false\nbuild:\n\t@true\n" + jobs).utf8).write(to: root.appendingPathComponent("Makefile"))
    }

    override func tearDown() async throws {
        MenuPanelPresenter.shared.dismiss(notify: true)
        window?.orderOut(nil)
        for session in editor?.terminals ?? [] { editor.closeTerminal(session) }
        for document in editor?.documents ?? [] { editor.close(document) }
        CommandChoices.defaults.removePersistentDomain(forName: "agentman-tests-commands-\(getpid())")
        try? FileManager.default.removeItem(at: root)
    }

    private func settle(_ seconds: TimeInterval = 0.4) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func wait(_ what: String, _ ready: () -> Bool, line: UInt = #line) {
        let end = Date().addingTimeInterval(8)
        while !ready(), Date() < end { settle(0.05) }
        XCTAssertTrue(ready(), what, line: line)
    }

    private func show(width: CGFloat = 1200) {
        editor = EditorRegistry.shared.store(for: root.path)
        editor.showAgentPanel = false
        editor.open("a.txt")
        let agents = AgentsStore()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 700), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: EditorWindow(folder: root.path, client: agents.client).environment(agents))
        window.orderFrontRegardless()
        wait("the box") { self.editor.commands.loaded }
        settle(1)
    }

    /// From the window's right edge, where the box is, and from its top.
    private func click(_ fromRight: CGFloat, _ button: NSEvent.EventType = .leftMouseDown, down: CGFloat = 19) {
        // A menu opens clear of the user's own pointer, which lights the row
        // it is on even in a window nobody sees.
        let pointer = NSEvent.mouseLocation.x
        window.setFrameOrigin(NSPoint(x: (500...1300).contains(pointer) ? -700 : 0, y: 0))
        let point = NSPoint(x: window.contentView!.bounds.width - fromRight, y: window.contentView!.bounds.height - down)
        let up: NSEvent.EventType = button == .leftMouseDown ? .leftMouseUp : .rightMouseUp
        for type in [button, up] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            // Through the app's queue: what a right click opens asks the app
            // which event it is.
            NSApp.postEvent(event, atStart: true)
            if let next = NSApp.nextEvent(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp], until: nil, inMode: .default, dequeue: true) {
                window.sendEvent(next)
            }
            settle(0.05)
        }
        settle()
    }

    private func press(_ characters: String, _ flags: NSEvent.ModifierFlags = [], code: UInt16 = 0) {
        NSApp.sendEvent(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: window.windowNumber, context: nil, characters: characters,
                                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
        settle(0.15)
    }

    private func run(_ name: String) -> CommandRun? { editor.tab(of: "Makefile:" + name)?.run }

    // Dev, Test, Build and the arrow, from the right edge.
    private let dev: CGFloat = 262, test: CGFloat = 199, build: CGFloat = 137, arrow: CGFloat = 88

    func testAClickRunsAndAnotherStopsLeavingTheKeyboardInTheCode() throws {
        show()
        let code = try XCTUnwrap(SiteShotsTests.views(WKWebView.self, in: window.contentView!).first)
        window.makeFirstResponder(code)
        let had = window.firstResponder
        click(dev)
        wait("Dev running") { self.run("dev")?.group != nil }
        settle(0.6)
        XCTAssertTrue(editor.showTerminal)
        XCTAssertTrue(window.firstResponder === had, "The keyboard stays in the code, not \(String(describing: window.firstResponder))")
        click(test)
        wait("Test failed") { if case .failed = self.run("test")?.result { true } else { false } }
        XCTAssertEqual(editor.activeTerminal?.run?.command.id, "Makefile:test")
        click(dev)
        wait("Dev stopped") { self.run("dev")?.state == .stopped }
        XCTAssertEqual(editor.terminals.count, 2)

        // Its tab, clicked, is there to be typed in.
        editor.showTab(of: try XCTUnwrap(editor.tab(of: "Makefile:dev")))
        settle(0.6)
        let shell = try XCTUnwrap(editor.tab(of: "Makefile:dev")?.view)
        XCTAssertTrue(window.firstResponder === shell)
        // Back in the code, a click on the same tab takes the keyboard again.
        window.makeFirstResponder(code)
        settle(0.3)
        XCTAssertFalse(window.firstResponder === shell)
        let frame = shell.convert(shell.bounds, to: nil)
        let size = window.contentView!.bounds.size
        click(size.width - frame.minX - 40, down: size.height - frame.maxY - 18)
        settle(0.4)
        XCTAssertEqual(editor.activeTerminal?.run?.command.id, "Makefile:dev")
        XCTAssertTrue(window.firstResponder === shell, "Not \(String(describing: window.firstResponder))")
    }

    func testTheMenuFindsByTypingAndRunsWithReturn() throws {
        show()
        click(arrow)
        XCTAssertTrue(MenuPanelPresenter.shared.isOpen)
        for letter in ["j", "o", "b", "1", "2"] { press(letter) }
        press("\r", code: 36)
        wait("job12 ran") { self.run("job12")?.state == .passed }
        XCTAssertFalse(MenuPanelPresenter.shared.isOpen)
        XCTAssertEqual(editor.active?.text, "one\n", "Nothing went into the file")

        // Escape clears what was typed, then closes.
        click(arrow)
        press("x")
        press("\u{1b}", code: 53)
        XCTAssertTrue(MenuPanelPresenter.shared.isOpen)
        press("\u{1b}", code: 53)
        XCTAssertFalse(MenuPanelPresenter.shared.isOpen)

        // Down goes to the first button.
        click(arrow)
        XCTAssertTrue(MenuPanelPresenter.shared.isOpen, "open a third time")
        press("", code: 125)
        press("\r", code: 36)
        XCTAssertFalse(MenuPanelPresenter.shared.isOpen, "closed by return")
        wait("Dev running, not \(editor.terminals.map { $0.run?.command.id ?? "shell" }) \(String(describing: run("dev")?.state))") { self.run("dev")?.isRunning == true }
    }

    func testACommandsOwnKeys() throws {
        show()
        var draft = editor.commands.draft(of: try XCTUnwrap(editor.commands.command("Makefile:job3")))
        draft.shortcut = CommandShortcut(key: "j", command: true, option: true)
        draft.button = false
        XCTAssertNil(editor.commands.save(draft))
        press("j", [.command, .option], code: 38)
        wait("job3 ran") { self.run("job3")?.state == .passed }
        XCTAssertEqual(editor.commands.buttons.map(\.title), ["Dev", "Test", "Build"])
    }

    func testARightClickOpensTheCommandsOwnMenu() {
        show()
        click(build, .rightMouseDown)
        XCTAssertTrue(MenuPanelPresenter.shared.isOpen)
        press("", code: 125)
        press("\r", code: 36)
        wait("Build ran") { self.run("build")?.state == .passed }
    }

    func testAProjectReadAgainWhenItsFilesChange() throws {
        show()
        try Data("dev:\n\t@true\nship:\n\t@true\n".utf8).write(to: root.appendingPathComponent("Makefile"))
        // As coming back to the window does.
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        wait("read again") { self.editor.commands.buttons.map(\.title) == ["Dev"] }
        XCTAssertNotNil(editor.commands.command("Makefile:ship"))
    }

    func testTheFormAddsWhatIsTyped() throws {
        let commands = ProjectCommands(root: root)
        Task { await commands.refresh() }
        wait("the project read") { commands.loaded }
        var finished = false
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 460), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: CommandForm(commands: commands, draft: .init()) { finished = true })
        window.orderFrontRegardless()
        settle(0.6)
        // SwiftUI gives no field the keyboard in a window nobody sees.
        window.makeFirstResponder(try XCTUnwrap(SiteShotsTests.views(NSTextField.self, in: window.contentView!).first))
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        field.insertText("./scripts/deploy.sh prod", replacementRange: NSRange(location: NSNotFound, length: 0))
        settle()
        window.performKeyEquivalent(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                          context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!)
        settle()
        XCTAssertTrue(finished)
        let added = try XCTUnwrap(commands.buttons.last)
        XCTAssertEqual(added.title, "Deploy")
        XCTAssertEqual(added.icon, .deploy)
        XCTAssertEqual(added.command, "./scripts/deploy.sh prod")
    }

    func testNamesForCommandsNobodyNamed() {
        XCTAssertEqual(CommandForm.name(for: "npm run dev"), "Dev")
        XCTAssertEqual(CommandForm.name(for: "make seed && echo"), "Seed")
        XCTAssertEqual(CommandForm.name(for: "PORT=80 go run ./cmd/am"), "Am")
        XCTAssertEqual(CommandForm.name(for: "docker compose up db"), "Up")
        XCTAssertEqual(CommandForm.name(for: "npm"), "Npm")
        XCTAssertNil(CommandForm.name(for: ""))
    }

    func testFindingGoesByWordsNotScatteredLetters() {
        let preview = ProjectCommand(id: "a", name: "preview", command: "npm run preview", icon: .run)
        let dev = ProjectCommand(id: "b", name: "dev", command: "npm run dev", detail: "vite --port 5175", icon: .run, folder: "pier/web")
        XCTAssertFalse(CommandList.matches(preview, in: "package.json", "pier"))
        XCTAssertTrue(CommandList.matches(dev, in: "pier/web", "pier dev"))
    }
}
