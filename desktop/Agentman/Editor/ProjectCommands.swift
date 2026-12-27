import Foundation

/// The picture on a command.
enum CommandIcon: String, Codable, CaseIterable, Sendable {
    case run, test, build, web, database, package, deploy, clean, check, terminal

    var glyph: VectorGlyph {
        switch self {
        case .run: .play
        case .test: .flask
        case .build: .hammer
        case .web: .globe
        case .database: .database
        case .package: .package
        case .deploy: .rocket
        case .clean: .broom
        case .check: .listChecks
        case .terminal: .terminal
        }
    }

    /// Said by VoiceOver, and in a tooltip.
    var word: String {
        switch self {
        case .run: "Play"
        case .test: "Flask"
        case .build: "Hammer"
        case .web: "Globe"
        case .database: "Database"
        case .package: "Package"
        case .deploy: "Rocket"
        case .clean: "Broom"
        case .check: "Checklist"
        case .terminal: "Terminal"
        }
    }

    /// The one for a command from its name, or else from what it runs.
    static func guess(name: String, command: String) -> CommandIcon {
        let name = Set(words(name))
        if let icon = guess(name) { return icon }
        return guess(Set(words(command))) ?? .run
    }

    private static func guess(_ words: Set<String>) -> CommandIcon? {
        func has(_ any: String...) -> Bool { !words.isDisjoint(with: any) }
        if has("test", "tests", "e2e", "spec", "pytest", "vitest", "jest") { return .test }
        if has("lint", "check", "typecheck", "format", "fmt", "vet", "clippy", "eslint", "tsc") { return .check }
        if has("clean", "clear", "reset", "prune") { return .clean }
        if has("deploy", "release", "publish", "ship") { return .deploy }
        if has("db", "database", "migrate", "migration", "migrations", "seed", "postgres", "mysql", "redis", "prisma") { return .database }
        if has("build", "compile", "bundle") { return .build }
        if has("install", "package", "pack", "docker", "compose") { return .package }
        if has("dev", "start", "serve", "run", "develop", "preview", "watch") { return .run }
        return nil
    }

    /// "test:unit" and "docker compose up" as their words.
    static func words(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// A command the project can run: one found in its files, or the user's own.
struct ProjectCommand: Identifiable, Equatable, Sendable {
    /// Where it's from and its name there ("package.json:dev"), the same each
    /// time the project is read, so a choice made about it is kept.
    let id: String
    /// As its file has it: "dev", "test:unit".
    var name: String
    /// What the shell is given.
    var command: String
    /// What it comes to, where the command itself doesn't say: a package.json
    /// script's own text.
    var detail: String?
    var icon: CommandIcon
    /// The folder it runs in, inside the project; "" is the project's own.
    var folder = ""
    /// The name the user gave it.
    var given: String?
    /// Opens the page it serves as soon as it says where that is.
    var opensPage = false
    /// Shown as a button until the user chooses others, as its file asks.
    var asksForButton = false

    /// The file in front, run by itself (FileRunner), and not one of the
    /// project's own.
    var isFile: Bool { id.hasPrefix("file:") }

    /// Its name on a button: "Test Unit" for "test:unit".
    var title: String { given ?? Self.title(name) }

    static func title(_ name: String) -> String {
        name.split { "-_:./ ".contains($0) }
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
            .joined(separator: " ")
    }
}

/// The commands from one place, under its name in the menu.
struct CommandSource: Identifiable, Equatable, Sendable {
    /// "package.json", or a folder inside the project: "apps/web".
    let title: String
    var commands: [ProjectCommand]
    var id: String { title }
}

/// Finds the commands a project's files name. Reading is all it does:
/// nothing in a project runs until the user picks it.
enum CommandFinder {
    /// Every command in the project, the ones in its own folder first, each
    /// file's under that file's name; then each folder's inside it, two deep.
    static func find(in root: URL) -> [CommandSource] {
        var groups: [CommandSource] = []
        for source in sources {
            let commands = source.read(Place(root: root, folder: ""))
            if let file = commands.file, !commands.list.isEmpty {
                groups.append(CommandSource(title: file, commands: commands.list))
            }
        }
        for folder in folders(in: root) {
            let place = Place(root: root, folder: folder)
            let commands = sources.flatMap { $0.read(place).list }
            if !commands.isEmpty { groups.append(CommandSource(title: folder, commands: commands)) }
        }
        return groups
    }

    /// The buttons a project starts with, until the user chooses: what its
    /// agentman.json asks for, or else how it's started, tested and built.
    static func suggested(_ groups: [CommandSource]) -> [String] {
        let all = groups.flatMap(\.commands)
        let asked = all.filter(\.asksForButton)
        if !asked.isEmpty { return asked.prefix(maxSuggested).map(\.id) }
        // The project's own folder first; one inside it only when that has
        // nothing to say.
        let own = all.filter { $0.folder.isEmpty }
        let from = own.isEmpty ? groups.first?.commands ?? [] : own
        return kinds.compactMap { names in
            names.lazy.compactMap { name in from.first { $0.name.lowercased() == name } }.first?.id
        }
    }

    private static let maxSuggested = 4
    private static let kinds = [["dev", "start", "serve", "develop", "run"], ["test"], ["build"]]

    // MARK: - Folders

    /// Folders a command's file may be in, sorted, two deep; not the ones
    /// tools fill.
    static func folders(in root: URL) -> [String] {
        var found: [String] = []
        for first in children(of: root) {
            found.append(first)
            for second in children(of: root.appendingPathComponent(first)) { found.append(first + "/" + second) }
            if found.count > maxFolders { break }
        }
        return found
    }

    private static let maxFolders = 400
    private static let skipped: Set<String> = [
        "node_modules", "vendor", "dist", "build", "out", "target", "Pods", "DerivedData", "venv", "env",
        "__pycache__", "coverage", "bower_components", "third_party", "testdata", "fixtures",
    ]

    private static func children(of folder: URL) -> [String] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                                                                    options: .skipsHiddenFiles)) ?? []
        return entries.filter {
            let values = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            return values?.isDirectory == true && values?.isSymbolicLink != true && !skipped.contains($0.lastPathComponent)
        }
        .map(\.lastPathComponent)
        .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - Files

    /// A folder being looked in.
    struct Place {
        let root: URL
        let folder: String
        var url: URL { folder.isEmpty ? root : root.appendingPathComponent(folder) }

        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url.appendingPathComponent(name).path) }

        /// A file's text; nil for one that isn't there or is far too long to
        /// be a list of commands.
        func text(_ name: String) -> String? {
            let file = url.appendingPathComponent(name)
            guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber,
                  size.intValue < 2 << 20 else { return nil }
            return try? String(contentsOf: file, encoding: .utf8)
        }

        /// The first of these names that is here, spelled as it is on disk:
        /// the disk doesn't tell "Makefile" from "makefile".
        func first(_ names: [String]) -> String? {
            let here = Set((try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? [])
            return names.first(where: here.contains)
        }

        func id(_ file: String, _ name: String) -> String { (folder.isEmpty ? "" : folder + "/") + file + ":" + name }

        func command(_ file: String, _ name: String, _ command: String, detail: String? = nil, icon: CommandIcon? = nil) -> ProjectCommand {
            ProjectCommand(id: id(file, name), name: name, command: command, detail: detail,
                           icon: icon ?? .guess(name: name, command: detail ?? command), folder: folder)
        }
    }

    struct Found {
        var file: String?
        var list: [ProjectCommand] = []
    }

    struct Source: Sendable {
        let read: @Sendable (Place) -> Found
    }

    /// Whether a file is one commands are read from, or decides how they run.
    static func reads(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return names.contains(name) || path.hasSuffix(".vscode/tasks.json")
    }

    private static let names: Set<String> = [
        sharedFile, "package.json", "GNUmakefile", "Makefile", "makefile", "justfile", "Justfile", ".justfile", "Cargo.toml", "go.mod",
        "Package.swift", "pyproject.toml", "pytest.ini", "compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml",
        Kraken.projectFile, "t3.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb", "package-lock.json", "main.go", "main.rs",
    ]

    static let sources: [Source] = [
        Source(read: shared), Source(read: package), Source(read: make), Source(read: just), Source(read: cargo), Source(read: kraken),
        Source(read: go), Source(read: swift), Source(read: python), Source(read: compose), Source(read: tasks), Source(read: t3),
    ]

    // MARK: agentman.json

    static let sharedFile = "agentman.json"

    /// Commands shared with everyone who opens the project.
    @Sendable private static func shared(_ place: Place) -> Found {
        guard place.folder.isEmpty, let text = place.text(sharedFile) else { return Found() }
        return Found(file: sharedFile, list: SharedCommands.read(text))
    }

    // MARK: kraken.toml

    /// What `kraken` does with a whole project, with no file named.
    @Sendable private static func kraken(_ place: Place) -> Found {
        guard place.text(Kraken.projectFile) != nil else { return Found() }
        let compiler = Kraken.command(in: place.root, from: place.folder)
        return Found(file: Kraken.projectFile, list: [("run", "run"), ("test", "test"), ("build", "build"), ("check", "check"), ("lint", "lint"), ("format", "fmt")].map {
            place.command(Kraken.projectFile, $0.0, compiler + " " + $0.1)
        })
    }

    // MARK: package.json

    @Sendable private static func package(_ place: Place) -> Found {
        let file = "package.json"
        guard let text = place.text(file), let data = text.data(using: .utf8),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let scripts = json["scripts"] as? [String: Any] else { return Found() }
        let runner = runner(place, json)
        let commands = inOrder(Array(scripts.keys), of: text).compactMap { name -> ProjectCommand? in
            guard let body = scripts[name] as? String, !hooks.contains(name),
                  // One npm runs itself, before or after another.
                  !["pre", "post"].contains(where: { name.hasPrefix($0) && scripts[String(name.dropFirst($0.count))] != nil }),
                  !(name == "test" && body.contains("no test specified")) else { return nil }
            // As people type it.
            let command = runner == "npm run" && name == "test" ? "npm test" : runner + " " + word(name)
            return place.command(file, name, command, detail: body)
        }
        return Found(file: file, list: commands)
    }

    /// Scripts npm runs by itself around an install or a publish.
    private static let hooks: Set<String> = ["preinstall", "install", "postinstall", "prepare", "prepublish", "prepublishOnly", "prepack", "postpack"]

    /// How the project runs its scripts: what package.json names, or else
    /// whose lock file is there, in the folder or one above it, as in a
    /// repository of several packages.
    private static func runner(_ place: Place, _ json: [String: Any]) -> String {
        let named = (json["packageManager"] as? String)?.split(separator: "@").first.map(String.init)
        if let named, ["npm", "pnpm", "yarn", "bun"].contains(named) { return named + " run" }
        var folder = place.folder
        while true {
            let here = Place(root: place.root, folder: folder)
            if here.exists("pnpm-lock.yaml") { return "pnpm run" }
            if here.exists("yarn.lock") { return "yarn run" }
            if here.exists("bun.lock") || here.exists("bun.lockb") { return "bun run" }
            if here.exists("package-lock.json") || folder.isEmpty { return "npm run" }
            folder = (folder as NSString).deletingLastPathComponent
        }
    }

    /// Names in the order the file has them, which a JSON reader loses.
    static func inOrder(_ names: [String], of text: String) -> [String] {
        let after = text.range(of: "\"scripts\"")?.upperBound ?? text.startIndex
        let places = names.map { name -> (String, String.Index) in
            let key = NSRegularExpression.escapedPattern(for: name)
            let found = text.range(of: "\"\(key)\"\\s*:", options: .regularExpression, range: after..<text.endIndex)
            return (name, found?.lowerBound ?? text.endIndex)
        }
        return places.sorted { $0.1 != $1.1 ? $0.1 < $1.1 : $0.0 < $1.0 }.map(\.0)
    }

    // MARK: Makefile, justfile

    @Sendable private static func make(_ place: Place) -> Found {
        guard let file = place.first(["GNUmakefile", "Makefile", "makefile"]), let text = place.text(file) else { return Found() }
        return Found(file: file, list: makeTargets(text).map { place.command(file, $0.name, "make " + $0.name, detail: $0.about) })
    }

    /// A Makefile's targets that are commands: not the files it makes, its
    /// patterns or its variables. What `## says` after one goes with it.
    static func makeTargets(_ text: String) -> [(name: String, about: String?)] {
        var seen = Set<String>()
        var found: [(name: String, about: String?)] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let first = line.first, first.isLetter || first.isNumber || first == "_",
                  let match = line.firstMatch(of: /^([A-Za-z0-9_][A-Za-z0-9_\- ]*?)\s*::?(?![:=])(.*)$/) else { continue }
            let about = match.2.firstRange(of: "##").map { match.2[$0.upperBound...].trimmingCharacters(in: .whitespaces) }
            for name in match.1.split(separator: " ").map(String.init) where seen.insert(name).inserted {
                found.append((name, about.flatMap { $0.isEmpty ? nil : $0 }))
            }
        }
        return found
    }

    @Sendable private static func just(_ place: Place) -> Found {
        guard let file = place.first(["justfile", "Justfile", ".justfile"]), let text = place.text(file) else { return Found() }
        return Found(file: file, list: justRecipes(text).map { place.command(file, $0.name, "just " + $0.name, detail: $0.about) })
    }

    /// A justfile's recipes that run as they are: not private ones, nor any
    /// that must be told something. The comment above one says what it does.
    static func justRecipes(_ text: String) -> [(name: String, about: String?)] {
        var found: [(name: String, about: String?)] = []
        var about: String?
        var hidden = false
        for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            if line.hasPrefix("#") {
                about = line.hasPrefix("#!") ? nil : line.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)
                continue
            }
            if line.hasPrefix("[") {
                if line.contains("private") { hidden = true }
                continue
            }
            if let match = line.firstMatch(of: /^@?([A-Za-z][A-Za-z0-9_\-]*)((?:\s+[^:]*)?):(?!=)/) {
                let needs = match.2.split(separator: " ").contains { !$0.contains("=") && !$0.hasPrefix("*") }
                if !needs && !hidden { found.append((String(match.1), about.flatMap { $0.isEmpty ? nil : $0 })) }
            }
            about = nil
            hidden = false
        }
        return found
    }

    // MARK: Languages' own

    @Sendable private static func cargo(_ place: Place) -> Found {
        let file = "Cargo.toml"
        guard let text = place.text(file) else { return Found() }
        // A crate of a workspace is run and tested from the workspace.
        if !place.folder.isEmpty, place.exists("../Cargo.toml") || place.exists("../../Cargo.toml") { return Found() }
        var list: [ProjectCommand] = []
        if place.exists("src/main.rs") || text.contains("[[bin]]") || text.contains("default-run") {
            list.append(place.command(file, "run", "cargo run"))
        }
        list.append(place.command(file, "test", "cargo test"))
        list.append(place.command(file, "build", "cargo build"))
        return Found(file: file, list: list)
    }

    @Sendable private static func go(_ place: Place) -> Found {
        let file = "go.mod"
        guard place.exists(file) else { return Found() }
        var list: [ProjectCommand] = []
        if hasMain(place.url) { list.append(place.command(file, "run", "go run .")) }
        let programs = children(of: place.url.appendingPathComponent("cmd")).filter { hasMain(place.url.appendingPathComponent("cmd/" + $0)) }
        for program in programs {
            // The only program there is is what the project runs.
            let name = programs.count == 1 && list.isEmpty ? "run" : "run " + program
            list.append(place.command(file, name, "go run ./cmd/" + word(program)))
        }
        list.append(place.command(file, "test", "go test ./..."))
        list.append(place.command(file, "build", "go build ./..."))
        return Found(file: file, list: list)
    }

    /// Whether a folder's Go files are a program.
    private static func hasMain(_ folder: URL) -> Bool {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".go") && !$0.hasSuffix("_test.go") }
        return names.sorted().prefix(40).contains { name in
            guard let text = try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8) else { return false }
            return text.range(of: "(?m)^package main\\b", options: .regularExpression) != nil
        }
    }

    @Sendable private static func swift(_ place: Place) -> Found {
        let file = "Package.swift"
        guard let text = place.text(file) else { return Found() }
        var list: [ProjectCommand] = []
        if text.contains(".executableTarget") || text.contains(".executable(") { list.append(place.command(file, "run", "swift run")) }
        if text.contains(".testTarget") { list.append(place.command(file, "test", "swift test")) }
        list.append(place.command(file, "build", "swift build"))
        return Found(file: file, list: list)
    }

    @Sendable private static func python(_ place: Place) -> Found {
        let project = place.text("pyproject.toml")
        let file: String
        if project?.contains("[tool.pytest") == true { file = "pyproject.toml" }
        else if place.exists("pytest.ini") { file = "pytest.ini" }
        else { return Found() }
        let command = place.exists("uv.lock") ? "uv run pytest"
            : [".venv", "venv"].first { place.exists($0 + "/bin/python") }.map { $0 + "/bin/python -m pytest" } ?? "python3 -m pytest"
        return Found(file: file, list: [place.command(file, "test", command)])
    }

    @Sendable private static func compose(_ place: Place) -> Found {
        guard let file = place.first(["compose.yaml", "compose.yml", "docker-compose.yaml", "docker-compose.yml"]) else { return Found() }
        return Found(file: file, list: [
            place.command(file, "start services", "docker compose up", icon: .package),
            place.command(file, "stop services", "docker compose down", icon: .package),
        ])
    }

    // MARK: Other editors'

    /// VS Code's and Cursor's tasks, but for those that ask for something
    /// only they know: the file in front, or an answer.
    @Sendable private static func tasks(_ place: Place) -> Found {
        let file = ".vscode/tasks.json"
        guard place.folder.isEmpty, let text = place.text(file), let json = JSONComments.object(text),
              let tasks = json["tasks"] as? [[String: Any]] else { return Found() }
        var list: [ProjectCommand] = []
        for task in tasks {
            let options = task["options"] as? [String: Any]
            let program: String
            if task["type"] as? String == "npm", let script = task["script"] as? String {
                program = "npm run " + word(script)
            } else if let command = task["command"] as? String {
                let arguments = (task["args"] as? [Any] ?? []).compactMap { ($0 as? String) ?? ($0 as? [String: Any])?["value"] as? String }
                program = ([command] + arguments.map(word)).joined(separator: " ")
            } else {
                continue
            }
            let name = task["label"] as? String ?? task["taskName"] as? String ?? program
            let command = program.replacingOccurrences(of: "${workspaceFolder}", with: ".")
            let cwd = (options?["cwd"] as? String ?? task["path"] as? String ?? "")
                .replacingOccurrences(of: "${workspaceFolder}", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !command.contains("${"), !cwd.contains("${"), !cwd.contains(".."), task["hide"] as? Bool != true,
                  !list.contains(where: { $0.name == name }) else { continue }
            var found = place.command(file, name, command)
            found.given = name
            found.folder = cwd == "." ? "" : cwd
            list.append(found)
        }
        return Found(file: file, list: list)
    }

    /// T3 Code's actions.
    @Sendable private static func t3(_ place: Place) -> Found {
        let file = "t3.json"
        guard place.folder.isEmpty, let text = place.text(file), let json = JSONComments.object(text),
              let scripts = json["scripts"] as? [[String: Any]] else { return Found() }
        var list: [ProjectCommand] = []
        for script in scripts {
            guard let name = script["name"] as? String, let command = script["command"] as? String,
                  !name.isEmpty, !command.isEmpty, !list.contains(where: { $0.name == name }) else { continue }
            var found = place.command(file, name, command)
            found.given = name
            found.opensPage = script["autoOpenPreview"] as? Bool == true
            list.append(found)
        }
        return Found(file: file, list: list)
    }

    /// A word for the shell, quoted only when it has to be.
    static func word(_ text: String) -> String {
        text.wholeMatch(of: /[A-Za-z0-9_\-.:\/=@%+,]+/) != nil ? text : TerminalSession.quoted(text)
    }
}

/// Commands in the project's agentman.json.
enum SharedCommands {
    static func read(_ text: String) -> [ProjectCommand] {
        guard let json = JSONComments.object(text), let entries = json["commands"] as? [[String: Any]] else { return [] }
        var list: [ProjectCommand] = []
        for entry in entries {
            guard let name = entry["name"] as? String, let command = entry["command"] as? String,
                  !name.isEmpty, !command.isEmpty, !list.contains(where: { $0.name == name }) else { continue }
            let folder = (entry["folder"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            // Only inside the project.
            guard !folder.split(separator: "/").contains("..") else { continue }
            list.append(ProjectCommand(id: CommandFinder.sharedFile + ":" + name, name: name, command: command,
                                       icon: (entry["icon"] as? String).flatMap(CommandIcon.init) ?? .guess(name: name, command: command),
                                       folder: folder, given: name, opensPage: entry["opensPage"] as? Bool == true,
                                       asksForButton: entry["button"] as? Bool == true))
        }
        return list
    }

    /// The file's text with these commands in it, and all else it held kept.
    /// Nil when what's there can't be read, so nothing is written over it.
    static func write(_ commands: [ProjectCommand], over text: String?) -> String? {
        var json: [String: Any] = [:]
        if let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let read = JSONComments.object(text) else { return nil }
            json = read
        }
        json["commands"] = commands.map { command -> [String: Any] in
            var entry: [String: Any] = ["name": command.name, "command": command.command, "icon": command.icon.rawValue]
            if !command.folder.isEmpty { entry["folder"] = command.folder }
            if command.opensPage { entry["opensPage"] = true }
            if command.asksForButton { entry["button"] = true }
            return entry
        }
        guard let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

/// JSON as editors write their settings: with comments, and commas after the
/// last of a list.
enum JSONComments {
    static func object(_ text: String) -> [String: Any]? {
        guard let data = strip(text).data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func strip(_ text: String) -> String {
        var out: [UInt8] = []
        let bytes = Array(text.utf8)
        out.reserveCapacity(bytes.count)
        var at = 0
        var inString = false
        while at < bytes.count {
            let byte = bytes[at]
            let next = at + 1 < bytes.count ? bytes[at + 1] : 0
            if inString {
                out.append(byte)
                if byte == UInt8(ascii: "\\"), at + 1 < bytes.count {
                    out.append(next)
                    at += 1
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
            } else if byte == UInt8(ascii: "/"), next == UInt8(ascii: "/") {
                while at < bytes.count, bytes[at] != UInt8(ascii: "\n") { at += 1 }
                continue
            } else if byte == UInt8(ascii: "/"), next == UInt8(ascii: "*") {
                at += 2
                while at < bytes.count, !(bytes[at] == UInt8(ascii: "*") && at + 1 < bytes.count && bytes[at + 1] == UInt8(ascii: "/")) { at += 1 }
                at += 2
                continue
            } else {
                if byte == UInt8(ascii: "\"") { inString = true }
                // A comma with only the end of its list after it.
                if byte == UInt8(ascii: "]") || byte == UInt8(ascii: "}") {
                    var last = out.count - 1
                    while last >= 0, [0x20, 0x09, 0x0A, 0x0D].contains(out[last]) { last -= 1 }
                    if last >= 0, out[last] == UInt8(ascii: ",") { out.remove(at: last) }
                }
                out.append(byte)
            }
            at += 1
        }
        return String(decoding: out, as: UTF8.self)
    }
}
