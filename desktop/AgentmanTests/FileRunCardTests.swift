import SwiftUI
import WebKit
import XCTest
@testable import Agentman

/// The card under the code and the ▶ in the margin, clicked in the editor's
/// own page, in a window nobody sees.
@MainActor
final class FileRunCardTests: XCTestCase {
    private var root: URL!
    private var editor: EditorStore!
    private var window: NSWindow!
    private let opens = LocalPage.open

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("card-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        LocalPage.open = opens
        window?.orderOut(nil)
        for document in editor?.documents ?? [] { editor.close(document) }
        for session in editor?.terminals ?? [] { editor.closeTerminal(session) }
        try? FileManager.default.removeItem(at: root)
    }

    private func settle(_ seconds: TimeInterval = 0.3) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    private func wait(_ what: String, _ seconds: TimeInterval = 10, line: UInt = #line, _ ready: () -> Bool) {
        let end = Date().addingTimeInterval(seconds)
        // Asked once each time: true now, it may not be a moment later, as
        // when a card in view grows a line.
        var happened = ready()
        while !happened, Date() < end { settle(0.05); happened = ready() }
        XCTAssertTrue(happened, "Never happened: \(what)", line: line)
    }

    /// What some of the page's own code answers.
    @discardableResult
    private func page(_ code: String, line: UInt = #line) -> String {
        var answer: String?
        editor.monaco?.webView.callAsyncJavaScript("return String(await (async () => { \(code) })())", arguments: [:], in: nil, in: .page) { result in
            switch result {
            case .success(let value): answer = value as? String ?? "nothing"
            case .failure(let error): answer = "failed: \(error)"
            }
        }
        let end = Date().addingTimeInterval(5)
        while answer == nil, Date() < end { settle(0.02) }
        XCTAssertFalse(answer?.hasPrefix("failed") ?? true, answer ?? "No answer", line: line)
        return answer ?? ""
    }

    private func text(_ selector: String) -> String { page("return document.querySelector('\(selector)')?.innerText ?? 'none'") }
    private func click(_ selector: String) { page("document.querySelector('\(selector)').click()"); settle(0.1) }

    /// As the mouse does it, where Monaco listens.
    private func press(_ selector: String) {
        page("""
        const at = document.querySelector('\(selector)'), box = at.getBoundingClientRect()
        const where = { bubbles: true, cancelable: true, clientX: box.x + box.width / 2, clientY: box.y + box.height / 2, button: 0, buttons: 1, pointerId: 1, view: window }
        at.dispatchEvent(new PointerEvent('pointerdown', where)); at.dispatchEvent(new MouseEvent('mousedown', where))
        at.dispatchEvent(new PointerEvent('pointerup', where)); at.dispatchEvent(new MouseEvent('mouseup', where)); at.dispatchEvent(new MouseEvent('click', where))
        """)
        settle(0.1)
    }

    private func show(_ name: String, _ text: String, height: CGFloat = 700) throws -> EditorDocument {
        try Data(text.utf8).write(to: root.appendingPathComponent(name))
        editor = EditorRegistry.shared.store(for: root.path)
        editor.showAgentPanel = false
        editor.open(name)
        let agents = AgentsStore()
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: height), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        window.contentView = NSHostingView(rootView: EditorWindow(folder: root.path, client: agents.client).environment(agents))
        window.orderFrontRegardless()
        let document = try XCTUnwrap(editor.active)
        wait("the web view") { self.editor.monaco?.webView.window != nil }
        // A page nobody can see draws nothing, unless told not to look.
        let web = try XCTUnwrap(editor.monaco?.webView), occlusion = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if web.responds(to: occlusion) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(web.method(for: occlusion), to: Setter.self)(web, occlusion, false)
            web.isHidden = true
            settle(0.2)
            web.isHidden = false
        }
        wait("it can be run") { document.runnable != nil }
        wait("the page") { self.page("return document.querySelectorAll('.view-line').length") != "0" }
        return document
    }

    private func bottomIsSeen() -> Bool {
        page("const c = document.querySelector('.run-card'); return !!c && c.getBoundingClientRect().bottom <= innerHeight + 1 && c.getBoundingClientRect().height > 20") == "true"
    }

    func testThePlayMarkRunsAndStops() throws {
        let file = try show("a.py", "import time\n\nif __name__ == '__main__':\n    print('hi', flush=True)\n    time.sleep(60)\n")
        wait("▶ beside main") { self.page("return document.querySelectorAll('.run-play').length") == "1" }
        press(".run-play")
        wait("it runs") { self.editor.run(of: file)?.isRunning == true }
        wait("its output") { self.text(".run-text") == "hi" }
        wait("■ in its place") { self.page("return document.querySelectorAll('.run-stop').length") == "1" }
        XCTAssertEqual(text(".run-stop-button"), "Stop")
        XCTAssertTrue(bottomIsSeen())
        press(".run-stop")
        wait("it stops") { self.editor.run(of: file)?.state == .stopped }
        wait("the card says so") { self.text(".run-state") == "Stopped" }
        XCTAssertEqual(text(".run-again"), "Run Again")
    }

    /// Beside a number of any length, never over it.
    func testThePlayMarkKeepsClearOfTheNumber() throws {
        for lines in [2, 150, 1500] {
            let file = try show("n\(lines).py", String(repeating: "x = 1\n", count: lines) + "if __name__ == '__main__':\n    print('hi')\n")
            page("window.agentman.reveal('\(file.id.uuidString)', \(lines + 1), 1, 0)")
            wait("▶ beside main") { self.page("return document.querySelectorAll('.run-play').length") == "1" }
            settle(0.3)
            let gap = page("""
            const mark = document.querySelector('.run-play'), number = mark.parentElement.querySelector('.line-numbers')
            const range = document.createRange(); range.selectNodeContents(number)
            return number.textContent + ' ' + (range.getBoundingClientRect().left - mark.getBoundingClientRect().left - 16 >= -0.5) + ' ' + range.getBoundingClientRect().left + ' ' + mark.getBoundingClientRect().left
            """)
            XCTAssertTrue(gap.hasPrefix("\(lines + 1) true"), gap)
            window.orderOut(nil)
            editor.close(file)
        }
    }

    func testRunAgainAndClose() throws {
        let file = try show("a.sh", "echo one\n")
        Task { await editor.runFile(file) }
        wait("its output") { self.text(".run-text") == "one" }
        let first = editor.run(of: file)
        wait("the end") { first?.state == .passed }
        press(".run-again")
        wait("another run") { self.editor.run(of: file).map { $0 !== first && !$0.isRunning } ?? false }
        wait("its output") { self.text(".run-text") == "one" }
        press(".run-close")
        wait("it goes") { self.page("return document.querySelectorAll('.run-card').length") == "0" }
        XCTAssertNil(editor.run(of: file))
    }

    func testALongFileShowsTheCardAndGoesBack() throws {
        let file = try show("long.sh", (1...200).map { "# line \($0)\n" }.joined() + "echo done; echo two; echo three; echo four\n")
        let top = "return Math.round(-parseFloat(document.querySelector('.lines-content').style.top || 0))"
        XCTAssertEqual(page(top), "0")
        Task { await editor.runFile(file) }
        wait("its output") { self.text(".run-text").hasPrefix("done") }
        wait("the card in view") { self.bottomIsSeen() }
        settle(0.5)
        XCTAssertTrue(bottomIsSeen())
        XCTAssertGreaterThan(Int(page(top)) ?? 0, 1000)
        press(".run-close")
        wait("back at the top") { self.page(top) == "0" }
    }

    func testTypingUnderItMovesItDown() throws {
        let file = try show("a.sh", "echo one")
        Task { await editor.runFile(file) }
        wait("its output") { self.text(".run-text") == "one" }
        settle(0.5)
        let gap = "const l = [...document.querySelectorAll('.view-line')].map(e => e.getBoundingClientRect().bottom); return Math.round(document.querySelector('.run-card').getBoundingClientRect().top - Math.max(...l))"
        let before = page(gap)
        XCTAssertEqual(before, "9")
        page("const e = window.agentman; e.focus()")
        editor.active?.apply([.init(offset: 8, length: 0, text: "")], expecting: 8)
        page("document.querySelector('.monaco-editor textarea, .monaco-editor .native-edit-context')?.focus(); window.agentman.run('editor.action.insertLineAfter')")
        settle(0.4)
        XCTAssertEqual(page("return document.querySelectorAll('.view-line').length"), "2")
        XCTAssertEqual(page(gap), "9")
    }

    func testLinksOpenThePlaceAndThePage() throws {
        var opened: [URL] = []
        LocalPage.open = { opened.append($0) }
        try Data("one\ntwo\nthree\n".utf8).write(to: root.appendingPathComponent("b.txt"))
        let file = try show("a.sh", "echo 'see http://localhost:4321/x and b.txt:2:1'\n")
        Task { await editor.runFile(file) }
        wait("its links") { self.page("return document.querySelectorAll('.run-link').length") == "2" }
        click(".run-link")
        wait("the page") { opened.map(\.absoluteString) == ["http://localhost:4321/x"] }
        page("document.querySelectorAll('.run-link')[1].click()")
        wait("the place") { self.editor.active?.path == "b.txt" && self.editor.active?.line == 2 }
    }

    func testAPageThatReloadsShowsItAgain() throws {
        let file = try show("a.sh", "echo one\n")
        Task { await editor.runFile(file) }
        wait("its output") { self.text(".run-text") == "one" }
        editor.monaco?.webView.reload()
        settle(1)
        wait("its output again") { self.text(".run-text") == "one" }
    }

    func testCommandRRunsTheFileInFront() throws {
        let file = try show("a.sh", "echo one\n")
        XCTAssertEqual(page("""
        let taken = false
        const e = new KeyboardEvent('keydown', { key: 'r', metaKey: true, bubbles: true, cancelable: true })
        document.querySelector('.monaco-editor').addEventListener('keydown', () => { taken = true }, { once: true })
        document.querySelector('.monaco-editor').dispatchEvent(e)
        return taken || e.defaultPrevented
        """), "false", "The page leaves it to the app")
        XCTAssertTrue(editor.runnableFile === file)
        // One thing in the menus answers to it.
        func items(_ menu: NSMenu?) -> [NSMenuItem] { (menu?.items ?? []).flatMap { [$0] + items($0.submenu) } }
        XCTAssertEqual(items(NSApp.mainMenu).filter { $0.keyEquivalent == "r" && $0.keyEquivalentModifierMask == .command }.map(\.title), ["Run This File"])
    }

    /// Run again, the last output stays until there is something new, and a
    /// quick one never shows a Stop.
    func testAQuickRunDoesNotFlicker() throws {
        // All three at once: a busy Mac could show the first by itself.
        let file = try show("a.sh", "printf 'one\\ntwo\\nthree\\n'\n")
        page("window.seen = []; const look = () => { const c = document.querySelector('.run-card'); if (c) window.seen.push([c.querySelector('.run-text').innerText.length > 9, getComputedStyle(c.querySelector('.run-side')).visibility === 'visible' && !c.querySelector('.run-stop-button').hidden, document.querySelectorAll('.run-stop').length > 0].join()); requestAnimationFrame(look) }; look()")
        for _ in 0..<2 {
            let last = editor.run(of: file)
            Task { await editor.runFile(file) }
            wait("the end") { self.editor.run(of: file).map { $0 !== last && !$0.isRunning } ?? false }
            settle(0.5)
        }
        let seen = page("return [...new Set(window.seen)].join(' ')")
        XCTAssertEqual(seen, "true,false,false", "Its three lines, never Running… or ■")
    }
}
