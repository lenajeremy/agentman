import AppKit
import SwiftUI
import XCTest
@testable import Agentman

/// `@` never seems to do nothing: in a clean folder it offers what the last
/// commits changed and the folder's files; while the files are being listed
/// it says so; when nothing matches it says that.
@MainActor
final class MentionListTests: XCTestCase {
    private var made: [URL] = []

    override func tearDown() {
        for folder in made { try? FileManager.default.removeItem(at: folder) }
        super.tearDown()
    }

    /// A repository with these files committed and nothing changed since.
    private func cleanRepository(_ files: [String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mentions-" + UUID().uuidString)
        made.append(root)
        for file in files {
            let url = root.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("x\n".utf8).write(to: url)
        }
        for arguments in [["init", "-q"], ["add", "-A"], ["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "first"]] {
            let git = Process()
            git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            git.arguments = ["-C", root.path] + arguments
            try git.run()
            git.waitUntilExit()
            XCTAssertEqual(git.terminationStatus, 0, arguments.joined(separator: " "))
        }
        return root
    }

    private func settled(_ mentions: FileMentions) async throws {
        for _ in 0..<100 where mentions.loading { try await Task.sleep(for: .milliseconds(50)) }
    }

    func testAtInACleanFolderOffersItsFiles() async throws {
        let files = ["README.md", "src/app.ts", "src/lib/util.ts"]
        let mentions = FileMentions.folder(try cleanRepository(files).path)
        mentions.update(text: "@", caret: 1)
        XCTAssertTrue(mentions.isShown, "Shown at once, saying it's looking")
        try await settled(mentions)
        XCTAssertTrue(mentions.isOpen, "Nothing changed, and still files to pick")
        XCTAssertEqual(Set(mentions.results), Set(files))
    }

    func testFilesAreListedBeforeTheFirstAt() async throws {
        let mentions = FileMentions.folder(try cleanRepository(["README.md", "src/app.ts"]).path)
        mentions.prepare()
        XCTAssertTrue(mentions.loading)
        try await settled(mentions)
        mentions.update(text: "fix @ap", caret: 7)
        XCTAssertEqual(mentions.results.first, "src/app.ts", "Ready, with no wait")
    }

    func testNothingMatchingSaysSo() async throws {
        let mentions = FileMentions.folder(try cleanRepository(["README.md"]).path)
        mentions.prepare()
        try await settled(mentions)
        mentions.update(text: "@zzz", caret: 4)
        XCTAssertTrue(mentions.isShown, "The list says nothing matches")
        XCTAssertFalse(mentions.isOpen, "and leaves Return to send")
        mentions.update(text: "me@zzz", caret: 6)
        XCTAssertFalse(mentions.isShown, "Not inside a word")
    }

    func testSuggestionsLeaveOutFilesThatAreGone() async throws {
        let root = try cleanRepository(["README.md", "old.ts"])
        try FileManager.default.removeItem(at: root.appendingPathComponent("old.ts"))
        let mentions = FileMentions.folder(root.path)
        mentions.update(text: "@", caret: 1)
        try await settled(mentions)
        XCTAssertFalse(mentions.results.contains("old.ts"))
        XCTAssertTrue(mentions.results.contains("README.md"))
    }
}

extension SiteShotsTests {
    /// `@` and letters in a task's box, and in New task's.
    func testRenderMentionsInATask() throws {
        let shots = try out
        let theme = ThemeChoice.shared.theme
        let folder = UserDefaults.standard.string(forKey: "newAgentFolder")
        defer {
            ThemeChoice.shared.theme = theme
            UserDefaults.standard.set(folder, forKey: "newAgentFolder")
        }
        ThemeChoice.shared.theme = .site
        let world = try world(fresh: true)
        func type(_ letters: [String]) -> @MainActor (NSWindow) -> Void {
            { window in
                guard let box = Self.views(MessageTextView.self, in: window.contentView!).last else { return XCTFail("no message box") }
                window.makeFirstResponder(box)
                for letter in letters {
                    box.insertText(letter, replacementRange: box.selectedRange())
                    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                }
                XCTAssertTrue(box.mentions?.isShown ?? false, "The files show for @")
            }
        }
        world.store.selection = .agent("a")
        try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: false, store: world.store, wait: 2.5,
                  prepare: type(["@", "c", "h", "e"]), to: shots.appendingPathComponent("mentions-task.png"))
        UserDefaults.standard.set(world.folders["storefront"]!.path, forKey: "newAgentFolder")
        world.store.selection = .newAgent
        try shoot(ContentView(), size: CGSize(width: 1440, height: 900), dark: false, store: world.store, wait: 2.5,
                  prepare: type(["Tidy ", "@", "c", "a", "r", "d"]), to: shots.appendingPathComponent("mentions-new-task.png"))
    }
}
