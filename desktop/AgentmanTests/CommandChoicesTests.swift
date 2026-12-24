import XCTest
@testable import Agentman

@MainActor
final class CommandChoicesTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("choices-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try write("package.json", #"{"scripts": {"dev": "vite", "test": "vitest", "build": "vite build", "lint": "eslint"}}"#)
        CommandChoices.defaults.removeObject(forKey: CommandChoices.key)
    }

    override func tearDown() async throws {
        CommandChoices.defaults.removeObject(forKey: CommandChoices.key)
        try? FileManager.default.removeItem(at: root)
    }

    private func write(_ name: String, _ text: String) throws { try Data(text.utf8).write(to: root.appendingPathComponent(name)) }
    private func read(_ name: String) -> String? { try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) }

    private func load() async -> ProjectCommands {
        let commands = ProjectCommands(root: root)
        await commands.refresh()
        return commands
    }

    func testTheTestsKeepOutOfTheAppsOwnSettings() {
        XCTAssertFalse(CommandChoices.defaults === UserDefaults.standard)
    }

    func testButtonsAreSuggestedThenTheUsers() async throws {
        let commands = await load()
        XCTAssertEqual(commands.buttons.map(\.title), ["Dev", "Test", "Build"])
        XCTAssertNil(commands.choices.buttons, "Nothing is kept until something is chosen")
        commands.setButton("package.json:lint", true)
        commands.setButton("package.json:build", false)
        XCTAssertEqual(commands.buttons.map(\.title), ["Dev", "Test", "Lint"])
        let again = await load()
        XCTAssertEqual(again.buttons.map(\.title), ["Dev", "Test", "Lint"])
        // One that leaves the project leaves the buttons, and comes back with it.
        try write("package.json", #"{"scripts": {"dev": "vite", "lint": "eslint"}}"#)
        await again.refresh()
        XCTAssertEqual(again.buttons.map(\.title), ["Dev", "Lint"])
        for id in ["package.json:dev", "package.json:lint"] { again.setButton(id, false) }
        XCTAssertEqual(again.buttons, [], "None is a choice too")
    }

    func testAnOwnCommandIsAddedChangedAndRemoved() async throws {
        let commands = await load()
        let keys = CommandShortcut(key: "d", command: true, option: true)
        XCTAssertNil(commands.save(.init(name: " Database ", command: "docker compose up db\n", icon: .database, shortcut: keys)))
        let added = try XCTUnwrap(commands.buttons.last)
        XCTAssertEqual([added.title, added.command], ["Database", "docker compose up db"])
        XCTAssertEqual(commands.sources.first?.title, "Yours")
        XCTAssertEqual(commands.command(for: keys)?.id, added.id)
        XCTAssertNil(read("agentman.json"), "Not shared: no file")

        var draft = commands.draft(of: added)
        draft.name = "DB"
        draft.button = false
        XCTAssertNil(commands.save(draft))
        XCTAssertEqual(commands.command(added.id)?.title, "DB")
        XCTAssertFalse(commands.isButton(added.id))

        let again = await load()
        XCTAssertEqual(again.command(for: keys)?.title, "DB")
        XCTAssertNil(again.remove(added.id))
        XCTAssertNil(again.command(added.id))
        XCTAssertNil(again.command(for: keys))
    }

    func testSharingGoesThroughTheProjectsFile() async throws {
        try write("agentman.json", #"{"theme": "x"}"#)
        let commands = await load()
        XCTAssertNil(commands.save(.init(name: "Seed", command: "./seed", icon: .database, shared: true)))
        XCTAssertTrue(read("agentman.json")?.contains("\"theme\"") == true)
        let id = "agentman.json:Seed"
        XCTAssertEqual(commands.kind(of: id), .shared)
        XCTAssertEqual(commands.buttons.last?.id, id)
        XCTAssertEqual(commands.save(.init(name: "Seed", command: "./other", shared: true)), "agentman.json already has a command called Seed.")

        // Someone else opens the project: its choice of button comes with it.
        CommandChoices.defaults.removeObject(forKey: CommandChoices.key)
        let theirs = await load()
        XCTAssertEqual(theirs.buttons.map(\.title), ["Seed"])

        // Renamed, then kept to oneself.
        var draft = theirs.draft(of: try XCTUnwrap(theirs.command(id)))
        draft.name = "Fill"
        XCTAssertNil(theirs.save(draft))
        XCTAssertEqual(theirs.buttons.map(\.id), ["agentman.json:Fill"])
        XCTAssertNil(theirs.command(id))
        draft = theirs.draft(of: theirs.buttons[0])
        draft.shared = false
        XCTAssertNil(theirs.save(draft))
        XCTAssertEqual(SharedCommands.read(try XCTUnwrap(read("agentman.json"))), [])
        XCTAssertEqual(theirs.buttons.map(\.title), ["Fill"])
        XCTAssertEqual(theirs.kind(of: theirs.buttons[0].id), .own)
    }

    func testANewCommandLeavesTheOtherButtons() async throws {
        // Named as one the project would suggest, and not wanted as a button.
        let commands = await load()
        XCTAssertNil(commands.save(.init(name: "dev", command: "./dev", button: false, shared: true)))
        XCTAssertFalse(commands.isButton("agentman.json:dev"))
        XCTAssertEqual(commands.buttons.map(\.id), ["package.json:dev", "package.json:test", "package.json:build"])
        let again = await load()
        XCTAssertFalse(again.isButton("agentman.json:dev"))
        // Wanted: beside the ones that were there.
        XCTAssertNil(again.save(.init(name: "Seed", command: "./seed", shared: true)))
        XCTAssertEqual(again.buttons.map(\.id), ["package.json:dev", "package.json:test", "package.json:build", "agentman.json:Seed"])
    }

    func testASharedButtonJoinsTheSuggestedOnes() async throws {
        let commands = await load()
        XCTAssertNil(commands.save(.init(name: "Seed", command: "./seed", shared: true)))
        XCTAssertEqual(commands.buttons.map(\.title), ["Dev", "Test", "Build", "Seed"])
        // Off, with nothing it changes, is no choice.
        CommandChoices.defaults.removeObject(forKey: CommandChoices.key)
        try write("agentman.json", "{}")
        let fresh = await load()
        XCTAssertNil(fresh.save(.init(name: "Clean", command: "./clean", button: false, shared: true)))
        XCTAssertNil(fresh.choices.buttons)
        XCTAssertEqual(fresh.buttons.map(\.title), ["Dev", "Test", "Build"])
    }

    func testAFileWithAMistakeIsLeftAlone() async throws {
        try write("agentman.json", "{ oops")
        let commands = await load()
        XCTAssertNotNil(commands.save(.init(name: "Seed", command: "./seed", shared: true)))
        XCTAssertEqual(read("agentman.json"), "{ oops")
        XCTAssertFalse(commands.all.contains { $0.title == "Seed" })
    }

    func testChangingOneOfTheProjectsLeavesItsFile() async throws {
        let before = read("package.json")
        let commands = await load()
        var draft = commands.draft(of: try XCTUnwrap(commands.command("package.json:dev")))
        draft.name = "Site"
        draft.command = "npm run dev -- --host"
        draft.opensPage = true
        XCTAssertNil(commands.save(draft))
        XCTAssertEqual(commands.buttons.map(\.title), ["Site", "Test", "Build"], "In its place")
        XCTAssertTrue(commands.isChanged("package.json:dev"))
        XCTAssertEqual(read("package.json"), before)
        XCTAssertNil(commands.remove("package.json:dev"))
        XCTAssertEqual(commands.buttons.map(\.title), ["Dev", "Test", "Build"])
    }

    func testWorktreesShareTheirChoices() throws {
        let copy = root.appendingPathComponent("copy"), repo = root.appendingPathComponent("repo")
        try FileManager.default.createDirectory(at: repo.appendingPathComponent(".git/worktrees/copy"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: repo.appendingPathComponent("web"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: copy.appendingPathComponent("web"), withIntermediateDirectories: true)
        try write("copy/.git", "gitdir: \(repo.path)/.git/worktrees/copy\n")
        XCTAssertEqual(CommandChoices.project(of: copy), CommandChoices.project(of: repo))
        XCTAssertEqual(CommandChoices.project(of: copy.appendingPathComponent("web")), CommandChoices.project(of: repo.appendingPathComponent("web")))
        XCTAssertNotEqual(CommandChoices.project(of: copy.appendingPathComponent("web")), CommandChoices.project(of: repo))
    }

    func testShortcuts() throws {
        func event(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags) -> NSEvent {
            NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                             characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
        }
        XCTAssertNil(CommandShortcut(event("d", 2, [])), "That types a d")
        XCTAssertNil(CommandShortcut(event("D", 2, .shift)))
        XCTAssertEqual(CommandShortcut(event("d", 2, [.command, .option]))?.label, "⌥⌘D")
        XCTAssertEqual(CommandShortcut(event("\r", 36, [.command, .shift]))?.label, "⇧⌘↩")
        XCTAssertEqual(CommandShortcut(event("", 96, []))?.label, "F5")

        let menu = NSMenu(), file = NSMenu(), top = NSMenuItem()
        top.submenu = file
        menu.addItem(top)
        file.addItem(NSMenuItem(title: "Open…", action: nil, keyEquivalent: "O"))
        XCTAssertEqual(CommandShortcut(key: "o", command: true, shift: true).taken(in: menu), "Open")
        XCTAssertNil(CommandShortcut(key: "o", command: true).taken(in: menu))
        XCTAssertEqual(CommandShortcut(key: "f", command: true).taken(in: menu), "Find")
    }
}
