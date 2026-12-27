import SwiftUI
import XCTest
@testable import Agentman

/// Files that save themselves, and the ones that must not.
final class AutosaveTests: EditorPageCase {
    private var kept: Any?

    override func setUp() async throws {
        try await super.setUp()
        kept = UserDefaults.standard.object(forKey: Autosave.key)
        UserDefaults.standard.set(true, forKey: Autosave.key)
        editor = EditorStore(root: root)
    }

    override func tearDown() async throws {
        UserDefaults.standard.set(kept, forKey: Autosave.key)
        try await super.tearDown()
    }

    private func file(_ name: String, _ text: String = "one\n") throws -> EditorDocument {
        try Data(text.utf8).write(to: root.appendingPathComponent(name))
        editor.open(name)
        return try XCTUnwrap(editor.active)
    }

    private func onDisk(_ document: EditorDocument) -> String? { try? String(contentsOf: document.url, encoding: .utf8) }
    private func type(_ text: String, in document: EditorDocument) {
        document.apply([.init(offset: 0, length: 0, text: text)], expecting: document.text.utf16.count + text.utf16.count)
    }

    func testAFileIsSavedOnceTheTypingStops() throws {
        let document = try file("a.txt")
        type("a", in: document)
        settle(0.6)
        type("b", in: document)
        settle(0.7)
        XCTAssertEqual(onDisk(document), "one\n", "still being typed in")
        XCTAssertTrue(document.isDirty)
        wait("it is saved", 2) { !document.isDirty }
        XCTAssertEqual(onDisk(document), "baone\n")
        let saves = document.saves
        settle(1.3)
        XCTAssertEqual(document.saves, saves, "once")
    }

    func testAnEditToAFileBehindIsSavedToo() throws {
        let behind = try file("a.txt")
        _ = try file("b.txt")
        behind.apply([.init(startLine: 0, startCharacter: 0, endLine: 0, endCharacter: 3, text: "renamed")])
        wait("it is saved", 2) { self.onDisk(behind) == "renamed\n" }
    }

    func testLeavingOrClosingAFileSavesItAtOnce() throws {
        let first = try file("a.txt"), second = try file("b.txt")
        editor.activate(first)
        type("x", in: first)
        editor.activate(second)
        XCTAssertEqual(onDisk(first), "xone\n")
        type("y", in: second)
        editor.requestClose(second)
        XCTAssertNil(editor.closing, "nothing to ask")
        XCTAssertFalse(editor.documents.contains { $0.id == second.id })
        XCTAssertEqual(onDisk(second), "yone\n")
        type("z", in: first)
        editor.closeAll()
        XCTAssertTrue(editor.documents.isEmpty)
        XCTAssertEqual(onDisk(first), "zxone\n")
    }

    func testWhatAnAgentWroteIsNotWrittenOver() throws {
        let document = try file("a.txt")
        type("mine ", in: document)
        settle(0.3)
        try Data("the agent's\n".utf8).write(to: document.url)
        settle(1.5)
        XCTAssertEqual(onDisk(document), "the agent's\n")
        XCTAssertTrue(document.changedOnDisk, "it is asked about")
        XCTAssertEqual(document.text, "mine one\n")
        type("more ", in: document)
        settle(1.3)
        XCTAssertEqual(onDisk(document), "the agent's\n")
        editor.requestClose(document)
        XCTAssertEqual(editor.closing?.id, document.id)
        // Don't Save.
        editor.close(document)
        settle(1.3)
        XCTAssertEqual(onDisk(document), "the agent's\n")
    }

    func testKeepingMineSavesItAgain() throws {
        let document = try file("a.txt")
        type("mine ", in: document)
        try Data("the agent's\n".utf8).write(to: document.url)
        settle(1.3)
        XCTAssertTrue(document.changedOnDisk)
        document.keepMine()
        type("and ", in: document)
        wait("it is saved", 2) { self.onDisk(document) == "and mine one\n" }
    }

    func testADeletedFileIsNotPutBack() throws {
        let document = try file("a.txt")
        type("x", in: document)
        try FileManager.default.removeItem(at: document.url)
        settle(1.3)
        XCTAssertNil(onDisk(document))
        XCTAssertTrue(document.deletedOnDisk)
        XCTAssertTrue(document.isDirty)
    }

    func testOneThatCannotBeSavedSaysSoOnce() throws {
        let document = try file("a.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        type("x", in: document)
        wait("it says why", 2) { document.problem != nil }
        XCTAssertTrue(document.couldNotSave)
        document.problem = nil
        type("y", in: document)
        settle(1.3)
        XCTAssertNil(document.problem, "not at every key")
        editor.requestClose(document)
        XCTAssertEqual(editor.closing?.id, document.id, "asked, as its edits would be lost")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        XCTAssertTrue(document.save())
        type("z", in: document)
        wait("it saves itself again", 2) { self.onDisk(document) == "zyxone\n" }
    }

    func testTurnedOffNothingIsSavedUnasked() throws {
        UserDefaults.standard.set(false, forKey: Autosave.key)
        let first = try file("a.txt"), second = try file("b.txt")
        editor.activate(first)
        type("x", in: first)
        editor.activate(second)
        editor.saveThemselves()
        settle(1.3)
        XCTAssertEqual(onDisk(first), "one\n")
        editor.requestClose(first)
        XCTAssertEqual(editor.closing?.id, first.id)
    }

    func testTypingInTheEditorSavesAndSoDoesLeavingTheWindow() throws {
        let document = try show("a.txt", "one\n", runs: false)
        page("agentman.front().trigger('keyboard', 'type', { text: 'x' })")
        wait("it is saved", 4) { self.onDisk(document) == "xone\n" }
        page("agentman.front().trigger('keyboard', 'type', { text: 'y' })")
        wait("the edit") { document.isDirty }
        XCTAssertNotNil(editor.window)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: editor.window)
        XCTAssertEqual(onDisk(document), "xyone\n", "at once")
        page("agentman.front().trigger('t', 'undo')")
        wait("undo still works") { document.text == "one\n" || document.text == "xone\n" }
    }
}
