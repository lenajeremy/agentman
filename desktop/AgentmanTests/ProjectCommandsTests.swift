import XCTest
@testable import Agentman

final class ProjectCommandsTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("commands-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func write(_ path: String, _ text: String) throws {
        let file = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func commands(_ title: String) -> [ProjectCommand] {
        CommandFinder.find(in: root).first { $0.title == title }?.commands ?? []
    }

    func testPackageScriptsInTheirOrderWithoutNpmsOwn() throws {
        try write("package.json", """
        {"name": "a", "scripts": {"dev": "vite", "pretest": "tsc", "test": "vitest run", "build": "vite build",
         "test:unit": "vitest unit", "prepare": "husky", "lint": "eslint ."}}
        """)
        let found = commands("package.json")
        XCTAssertEqual(found.map(\.name), ["dev", "test", "build", "test:unit", "lint"])
        XCTAssertEqual(found.map(\.command), ["npm run dev", "npm test", "npm run build", "npm run test:unit", "npm run lint"])
        XCTAssertEqual(found.map(\.title), ["Dev", "Test", "Build", "Test Unit", "Lint"])
        XCTAssertEqual(found.map(\.icon), [.run, .test, .build, .test, .check])
        XCTAssertEqual(found[0].detail, "vite")
    }

    func testTheScriptsRunWithTheProjectsOwnTool() throws {
        let scripts = #"{"scripts": {"dev": "vite"}}"#
        try write("package.json", scripts)
        try write("apps/web/package.json", scripts)
        for (lock, command) in [("package-lock.json", "npm run dev"), ("bun.lock", "bun run dev"), ("yarn.lock", "yarn run dev"), ("pnpm-lock.yaml", "pnpm run dev")] {
            try write(lock, "")
            XCTAssertEqual(commands("package.json").first?.command, command)
            XCTAssertEqual(commands("apps/web").first?.command, command, "A package in a repository uses the repository's")
        }
        try write("package.json", #"{"packageManager": "bun@1.2.0", "scripts": {"dev": "vite"}}"#)
        XCTAssertEqual(commands("package.json").first?.command, "bun run dev", "What package.json names wins")
    }

    func testNpmsPlaceholderTestIsNoTest() throws {
        try write("package.json", #"{"scripts": {"test": "echo \"Error: no test specified\" && exit 1", "a b": "x"}}"#)
        XCTAssertEqual(commands("package.json").map(\.command), ["npm run 'a b'"])
    }

    func testAKrakenProjectsCommands() throws {
        try write("kraken.toml", "[package]\nname = \"shop\"\nversion = \"0.1.0\"\n")
        let found = commands("kraken.toml")
        XCTAssertEqual(found.map(\.title), ["Run", "Test", "Build", "Check", "Lint", "Format"])
        XCTAssertEqual(found.map(\.command), ["kraken run", "kraken test", "kraken build", "kraken check", "kraken lint", "kraken fmt"])
        XCTAssertEqual(found.map(\.icon), [.run, .test, .build, .check, .check, .check])
        XCTAssertEqual(CommandFinder.suggested(CommandFinder.find(in: root)), ["kraken.toml:run", "kraken.toml:test", "kraken.toml:build"])
        XCTAssertTrue(CommandFinder.reads("tools/kraken.toml"))
        try write("tools/kraken.toml", "")
        XCTAssertEqual(commands("tools").first?.folder, "tools")
    }

    func testMakefileTargets() throws {
        try write("Makefile", """
        VERSION := 1.2
        FLAGS = -v
        .PHONY: build test
        build: deps ## Build the program
        \tgo build ./...
        test unit:
        \tgo test ./...
        %.o: %.c
        \tcc $<
        bin/app: main.go
        \tgo build
        release::
        \t./release.sh
        build: more
        """)
        let found = commands("Makefile")
        XCTAssertEqual(found.map(\.command), ["make build", "make test", "make unit", "make release"])
        XCTAssertEqual(found[0].detail, "Build the program")
    }

    func testJustRecipes() throws {
        try write("justfile", """
        version := "1"
        # Run the app
        run port="80":
          ./run {{port}}
        [private]
        hidden:
          x
        _own:
          y
        deploy where:
          z
        # Every test
        @test *args: build
          go test {{args}}
        build:
          go build
        """)
        let found = commands("justfile")
        XCTAssertEqual(found.map(\.command), ["just run", "just test", "just build"], "None that must be told something")
        XCTAssertEqual(found[0].detail, "Run the app")
        XCTAssertNil(found[2].detail)
    }

    func testGoCargoSwiftPythonAndCompose() throws {
        try write("go.mod", "module a")
        XCTAssertEqual(commands("go.mod").map(\.command), ["go test ./...", "go build ./..."], "A library has nothing to run")
        try write("cmd/am/main.go", "// am\npackage main\n")
        XCTAssertEqual(commands("go.mod").first?.command, "go run ./cmd/am")
        XCTAssertEqual(commands("go.mod").first?.title, "Run")
        try write("cmd/relay/main.go", "package main\n")
        XCTAssertEqual(commands("go.mod").prefix(2).map(\.title), ["Run Am", "Run Relay"])

        try write("Cargo.toml", "[package]\nname = \"a\"")
        XCTAssertEqual(commands("Cargo.toml").map(\.command), ["cargo test", "cargo build"])
        try write("src/main.rs", "fn main() {}")
        XCTAssertEqual(commands("Cargo.toml").first?.command, "cargo run")
        try write("crates/a/Cargo.toml", "[package]")
        XCTAssertTrue(commands("crates/a").isEmpty, "A workspace's crate runs from the workspace")

        try write("Package.swift", "let package = Package(targets: [.executableTarget(name: \"a\"), .testTarget(name: \"b\")])")
        XCTAssertEqual(commands("Package.swift").map(\.command), ["swift run", "swift test", "swift build"])

        try write("pyproject.toml", "[tool.pytest.ini_options]")
        XCTAssertEqual(commands("pyproject.toml").map(\.command), ["python3 -m pytest"])
        try write(".venv/bin/python", "")
        XCTAssertEqual(commands("pyproject.toml").map(\.command), [".venv/bin/python -m pytest"])

        try write("compose.yml", "services: {}")
        XCTAssertEqual(commands("compose.yml").map(\.command), ["docker compose up", "docker compose down"])
    }

    func testVSCodeTasks() throws {
        try write(".vscode/tasks.json", """
        {
          // Comments and a trailing comma, as VS Code writes them.
          "version": "2.0.0",
          "tasks": [
            {"label": "Build site", "type": "shell", "command": "make", "args": ["site", "with space"], "options": {"cwd": "${workspaceFolder}/web"}},
            {"type": "npm", "script": "watch", "label": "npm: watch"},
            {"label": "This file", "command": "node ${file}"},
            {"label": "Outside", "command": "ls", "options": {"cwd": "../other"}},
          ],
        }
        """)
        let found = commands(".vscode/tasks.json")
        XCTAssertEqual(found.map(\.title), ["Build site", "npm: watch"], "None that needs the file in front, or runs outside the project")
        XCTAssertEqual(found.map(\.command), ["make site 'with space'", "npm run watch"])
        XCTAssertEqual(found.map(\.folder), ["web", ""])
    }

    func testFoldersToolsFillAreSkipped() throws {
        for folder in ["node_modules/x", "vendor/y", ".hidden/z", "a/b/c"] { try write(folder + "/package.json", #"{"scripts": {"dev": "x"}}"#) }
        XCTAssertEqual(CommandFinder.find(in: root), [], "Nor deeper than two")
    }

    func testTheButtonsAProjectStartsWith() throws {
        XCTAssertEqual(CommandFinder.suggested([]), [])
        try write("web/package.json", #"{"scripts": {"start": "x", "build": "y", "lint": "z"}}"#)
        XCTAssertEqual(CommandFinder.suggested(CommandFinder.find(in: root)), ["web/package.json:start", "web/package.json:build"],
                       "A folder's, when the project's own has none")
        try write("Makefile", "test:\n\tx\nrelease:\n\ty\n")
        try write("go.mod", "module a")
        XCTAssertEqual(CommandFinder.suggested(CommandFinder.find(in: root)), ["Makefile:test", "go.mod:build"])
        try write("agentman.json", #"{"commands": [{"name": "Seed", "command": "./seed"}, {"name": "Go", "command": "./go", "button": true}]}"#)
        XCTAssertEqual(CommandFinder.suggested(CommandFinder.find(in: root)), ["agentman.json:Go"], "The project's own choice wins")
    }

    func testSharedCommandsKeepTheRestOfTheFile() throws {
        var command = ProjectCommand(id: "agentman.json:Seed", name: "Seed", command: "make seed && echo \"done\"", icon: .database, folder: "db")
        command.opensPage = true
        command.asksForButton = true
        let written = try XCTUnwrap(SharedCommands.write([command], over: #"{"theme": {"a": 1}, "commands": [{"name": "Old", "command": "x"}]}"#))
        XCTAssertTrue(written.contains("\"theme\""))
        let read = SharedCommands.read(written)
        XCTAssertEqual(read.count, 1)
        XCTAssertEqual(read[0].command, command.command)
        XCTAssertEqual(read[0].icon, .database)
        XCTAssertEqual(read[0].folder, "db")
        XCTAssertTrue(read[0].opensPage && read[0].asksForButton)
        XCTAssertNil(SharedCommands.write([command], over: "{ not json"), "A file that can't be read isn't written over")
        XCTAssertNotNil(SharedCommands.write([command], over: nil))
        XCTAssertEqual(SharedCommands.read(#"{"commands": [{"name": "Out", "command": "x", "folder": "../../etc"}]}"#), [])
    }

    func testCommentsAreOnlyOutsideText() {
        XCTAssertEqual(JSONComments.object(#"{"a": "http://x/*y*/", /* b */ "c": [1, 2, ], }"#)?["a"] as? String, "http://x/*y*/")
    }

    /// What the finder makes of a real project, for looking at:
    /// TEST_RUNNER_AGENTMAN_COMMANDS_IN=<folder>[:<folder>].
    func testPrintARealProjects() throws {
        guard let folders = ProcessInfo.processInfo.environment["AGENTMAN_COMMANDS_IN"] else { throw XCTSkip("for looking at") }
        for folder in folders.split(separator: ":") {
            let started = Date()
            let groups = CommandFinder.find(in: URL(fileURLWithPath: String(folder)))
            print("== \(folder) (\(Int(Date().timeIntervalSince(started) * 1000)) ms) buttons: \(CommandFinder.suggested(groups))")
            for group in groups {
                print("  [\(group.title)]")
                for command in group.commands.prefix(12) { print("    \(command.title) — \(command.command)  <\(command.icon)> \(command.detail ?? "")") }
            }
        }
    }
}
