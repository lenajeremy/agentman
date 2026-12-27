import Foundation

/// How the file in front is run: the command, and the line it starts at.
struct FileRun: Equatable, Sendable {
    var command: ProjectCommand
    /// Where the program starts, its `main`, which gets a ▶ beside it. Nil
    /// for a script, which starts at its top.
    var line: Int?

    /// The id a file's run goes by, beside the project's commands.
    static func id(_ path: String) -> String { "file:" + path }
}

/// Works out whether a file can be run by itself, and with what. Most files
/// can't: a component, a module others import, a settings file. Those get no
/// button, so one that is there does something.
enum FileRunner {
    /// Reads the text given, which may not be saved yet, and looks at the
    /// files around it. Nil when there is nothing to run.
    static func find(_ path: String, text: String, in root: URL) -> FileRun? {
        guard text.utf8.count < 1 << 19 else { return nil }
        let file = File(path: path, text: text, root: root)
        guard let found = language(file)?(file) else { return nil }
        let command = ProjectCommand(id: FileRun.id(path), name: file.name, command: found.command, icon: .run,
                                     folder: found.folder, given: file.name)
        return FileRun(command: command, line: found.line)
    }

    private struct Found {
        var command: String
        /// Inside the project; "" is the project's own.
        var folder = ""
        var line: Int?
    }

    private static func language(_ file: File) -> ((File) -> Found?)? {
        switch file.type {
        case "go": go
        case "ts", "mts", "cts", "js", "mjs", "cjs": javaScript
        case "py": python
        case "rs": rust
        case "swift": swift
        case "c", "cc", "cpp", "cxx": c
        case "kr": kraken
        default: script
        }
    }

    // MARK: - Languages

    /// Its whole package, since its files are compiled together: `main` may
    /// be in the one beside it.
    private static func go(_ file: File) -> Found? {
        guard !file.name.hasSuffix("_test.go"), file.line(#/^package main\b/#) != nil else { return nil }
        let main = file.line(#/^func main\(\)/#)
        if file.line(#/^//go:build ignore\b/#) != nil {
            return main.map { Found(command: "go run \(word(file.path))", line: $0) }
        }
        guard main != nil || file.siblings("go").contains(where: { !$0.name.hasSuffix("_test.go") && $0.line(#/^func main\(\)/#) != nil })
        else { return nil }
        guard let module = file.nearest(["go.mod"]) else {
            return main.map { Found(command: "go run \(word(file.path))", line: $0) }
        }
        let package = File.inside(module, file.folder)
        return Found(command: "go run " + word(package.isEmpty ? "." : "./" + package), folder: module, line: main)
    }

    private static func javaScript(_ file: File) -> Found? {
        let lower = file.name.lowercased()
        let parts = lower.split(separator: ".").dropFirst().dropLast()
        // Read by a tool, or by the compiler, and not run.
        guard !lower.hasPrefix("."), parts.allSatisfy({ !["config", "test", "spec", "stories", "d", "setup"].contains($0) }) else { return nil }
        let asks = file.shebang != nil || file.line(#/import\.meta\.main\b|require\.main\s*===?\s*module/#) != nil
        if !asks {
            guard file.line(#/^(export\s|export\{|module\.exports\b|exports\.)/#) == nil,
                  // For a page, not for Node.
                  file.line(#/\b(document|window)\.\w|^self\.addEventListener/#) == nil,
                  file.line(#/^(import|\}\s*from)\b.*["'](react|react-dom.*|react-native|vue|svelte|.*\.(css|scss|vue|svelte|html|svg|png))["']/#) == nil,
                  file.line(#/^(await\s+)?[\w$][\w$.]*\s*\(|^(const|let|var)\s.*=.*\(|^;?\((async\b|function\b|\()|^(for|while|if|try|switch)\b/#) != nil
            else { return nil }
        }
        let folder = file.nearest(["package.json", "deno.json", "deno.jsonc"]) ?? ""
        let path = word(File.inside(folder, file.path))
        let has = { (name: String) in file.exists(File.join(folder, name)) }
        let typed = file.type.hasSuffix("ts")
        let runner = if has("deno.json") || has("deno.jsonc") {
            "deno run -A"
        } else if has("bun.lock") || has("bun.lockb") {
            "bun"
        } else if typed, has("node_modules/.bin/tsx") {
            "npx tsx"
        } else if typed, has("node_modules/.bin/ts-node") {
            "npx ts-node"
        } else {
            "node"
        }
        // "./store", with no ending, is found by a bundler and not by Node.
        if runner == "node", !asks, file.line(#/^(import\b|export\b|\}).*["']\.{1,2}\/([^"']*\/)?[^"'.\/]+["']/#) != nil { return nil }
        return Found(command: "\(runner) \(path)", folder: folder)
    }

    private static func python(_ file: File) -> Found? {
        let tests = file.name.hasPrefix("test_") || file.name.hasSuffix("_test.py")
        guard !tests, !["__init__.py", "conftest.py", "setup.py"].contains(file.name) else { return nil }
        let main = file.line(#/^if\s+\(?\s*__name__\s*==\s*["']__main__["']/#)
        guard main != nil || file.shebang != nil || pythonActs(file.lines) else { return nil }
        let folder = file.nearest([".venv", "venv", "pyproject.toml", "uv.lock", "requirements.txt", "manage.py", "setup.py"]) ?? ""
        let has = { (name: String) in file.exists(File.join(folder, name)) }
        let python = if has(".venv/bin/python") {
            ".venv/bin/python"
        } else if has("venv/bin/python") {
            "venv/bin/python"
        } else if has("uv.lock") {
            "uv run python"
        } else if has("poetry.lock") {
            "poetry run python"
        } else {
            "python3"
        }
        let path = File.inside(folder, file.path)
        // One of a package's own, which imports the ones beside it, only runs
        // as part of the package.
        if file.line(#/^\s*from\s+\.+\w*\s+import\b/#) != nil {
            let module = path.dropLast(3).split(separator: "/").joined(separator: ".")
            return Found(command: "\(python) -m \(word(module))", folder: folder, line: main)
        }
        return Found(command: "\(python) \(word(path))", folder: folder, line: main)
    }

    /// Whether a file does something when run, and doesn't only define what
    /// others import: a call, a loop, at the start of a line.
    private static func pythonActs(_ lines: [Substring]) -> Bool {
        // Setting up, which a module does too as it is imported.
        let setUp: Set<Substring> = ["load_dotenv", "basicConfig", "insert", "append", "filterwarnings", "include_router", "setup",
                                     "register", "add_middleware", "mount", "simplefilter", "getLogger", "seed", "set_page_config"]
        var quote: String?
        for line in lines where !line.isEmpty {
            let wasQuoted = quote != nil
            // Text over several lines is not code.
            for mark in ["\"\"\"", "'''"] where quote == nil || quote == mark {
                if line.components(separatedBy: mark).count % 2 == 0 { quote = quote == nil ? mark : nil }
            }
            if wasQuoted { continue }
            if line.prefixMatch(of: #/(for|while|with)\s/#) != nil { return true }
            if let call = line.prefixMatch(of: #/([A-Za-z_][\w.]*)\s*\(/#), let last = call.1.split(separator: ".").last, !setUp.contains(last),
               !["def", "class", "if", "elif", "return", "assert", "del", "not"].contains(last) { return true }
        }
        return false
    }

    private static func rust(_ file: File) -> Found? {
        guard let main = file.line(#/^(pub\s+)?(async\s+)?fn\s+main\s*\(/#), file.name != "build.rs" else { return nil }
        guard let crate = file.nearest(["Cargo.toml"]) else {
            return compiled("rustc", file, others: [], line: main)
        }
        let parts = File.inside(crate, file.path).split(separator: "/").map(String.init)
        // "src/bin/import.rs", or "src/bin/import/main.rs".
        func named(_ after: Int) -> String? {
            if parts.count == after + 1 { return String(parts[after].dropLast(3)) }
            return parts.count == after + 2 && parts[after + 1] == "main.rs" ? parts[after] : nil
        }
        var command = "cargo run --quiet"
        if parts == ["src", "main.rs"] {
            // With others beside it, cargo asks which.
            if file.exists(File.join(crate, "src/bin")), let name = file.read(File.join(crate, "Cargo.toml"))?.line(#/^name\s*=\s*["'](?<name>[^"']+)["']/#, "name") {
                command += " --bin \(word(name))"
            }
        } else if parts.starts(with: ["src", "bin"]), let name = named(2) {
            command += " --bin \(word(name))"
        } else if parts.first == "examples", let name = named(1) {
            command += " --example \(word(name))"
        } else {
            return nil
        }
        return Found(command: command, folder: crate, line: main)
    }

    private static func swift(_ file: File) -> Found? {
        let main = file.line(#/^@main\b/#)
        if let package = file.nearest(["Package.swift"]) {
            let parts = File.inside(package, file.path).split(separator: "/").map(String.init)
            guard parts.count >= 3, parts[0] == "Sources", main != nil || file.name == "main.swift" else { return nil }
            let name = file.read(File.join(package, "Package.swift")).map { product(from: parts[1], in: $0.text) } ?? parts[1]
            return Found(command: "swift run --quiet \(word(name))", folder: package, line: main)
        }
        if file.shebang == nil {
            // One of an app's files, which Xcode builds.
            guard !file.above(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") || $0 == "project.yml" }),
                  main != nil || file.line(#/^(await\s+|try\s+)*[A-Za-z_][\w.]*\(|^(for|while|repeat)\b/#) != nil else { return nil }
        }
        return Found(command: (main == nil ? "swift " : "swiftc -parse-as-library -o \(binary(file)) ") + word(file.path) + (main == nil ? "" : " && \(binary(file))"), line: main)
    }

    /// What `swift run` calls the program in one of a package's folders: the
    /// product it is part of, or its target, which may have another name.
    private static func product(from folder: String, in manifest: String) -> String {
        let target = manifest.matches(of: #/\.executableTarget\s*\(\s*name:\s*"([^"]+)"((?:[^()]|\([^()]*\))*)\)/#)
            .first { $0.2.firstMatch(of: #/\bpath:\s*"(?:\./)?([^"]+?)/?"/#)?.1 == "Sources/\(folder)" }.map { String($0.1) } ?? folder
        return manifest.matches(of: #/\.executable\s*\(\s*name:\s*"([^"]+)"\s*,\s*targets:\s*\[([^\]]*)\]/#)
            .first { $0.2.contains("\"\(target)\"") }.map { String($0.1) } ?? target
    }

    private static func c(_ file: File) -> Found? {
        guard let main = file.line(#/^(int|void|auto)?\s*main\s*\(/#) else { return nil }
        // The ones whose headers it includes are compiled with it.
        let beside = file.lines.compactMap { line -> String? in
            guard let match = line.prefixMatch(of: #/\s*#\s*include\s+"([^"]+)\.(h|hh|hpp)"/#) else { return nil }
            let path = File.join(file.folder, String(match.1) + "." + file.type)
            guard path != file.path, let other = file.read(path), other.line(#/^(int|void|auto)?\s*main\s*\(/#) == nil else { return nil }
            return path
        }
        return compiled(file.type == "c" ? "cc -Wall" : "c++ -std=c++20 -Wall", file, others: beside, line: main)
    }

    /// How a Kraken file's tests are run: the command, without which of them,
    /// the folder it is run in, and the file as it names it.
    static func krakenTests(_ path: String, in root: URL) -> (command: String, folder: String, path: String) {
        let folder = File(path: path, text: "", root: root).nearest([Kraken.projectFile]) ?? ""
        let inside = File.inside(folder, path)
        return ("\(Kraken.command(in: root, from: folder)) test \(word(inside))", folder, inside)
    }

    private static func kraken(_ file: File) -> Found? {
        guard let main = file.line(#/^(pub\s+)?fn\s+main\s*\(/#) else { return nil }
        guard let project = file.nearest([Kraken.projectFile]) else {
            return Found(command: "\(Kraken.command(in: file.root)) run \(word(file.path))", line: main)
        }
        // The file the project starts at is run as the project.
        let compiler = Kraken.command(in: file.root, from: project), path = File.inside(project, file.path)
        let entry = file.read(File.join(project, Kraken.projectFile)).map { Kraken.entry($0.text) }
        return Found(command: "\(compiler) run" + (path == entry ? "" : " " + word(path)), folder: project, line: main)
    }

    /// A script that says itself what runs it, or a shell's.
    private static func script(_ file: File) -> Found? {
        let shells = ["sh": "sh", "bash": "bash", "zsh": "zsh"]
        guard file.shebang != nil || shells[file.type] != nil else { return nil }
        if FileManager.default.isExecutableFile(atPath: file.root.appendingPathComponent(file.path).path), file.shebang != nil {
            return Found(command: word("./" + file.path))
        }
        // "#!/usr/bin/env -S node --flag" and "#!/bin/bash -e".
        var words = (file.shebang ?? "").split(separator: " ").map(String.init)
        if words.first?.hasSuffix("/env") == true {
            words.removeFirst()
            if words.first == "-S" { words.removeFirst() }
        }
        guard let program = words.isEmpty ? shells[file.type] : words.joined(separator: " ") else { return nil }
        return Found(command: "\(program) \(word(file.path))")
    }

    // MARK: - Commands

    /// Compiled out of the project's way, then run.
    private static func compiled(_ compiler: String, _ file: File, others: [String], line: Int?) -> Found {
        let sources = ([file.path] + others).map(word).joined(separator: " ")
        return Found(command: "\(compiler) \(sources) -o \(binary(file)) && \(binary(file))", line: line)
    }

    /// Where a file's program is put: a name of its own in the Mac's folder
    /// for passing things.
    private static func binary(_ file: File) -> String {
        var hash: UInt32 = 2166136261
        for byte in file.root.appendingPathComponent(file.path).path.utf8 { hash = (hash ^ UInt32(byte)) &* 16777619 }
        let name = file.name.prefix { $0 != "." }.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return "\"$TMPDIR/\(name)-\(String(hash, radix: 16))\""
    }

    /// A word as the shell reads it back, in quotes only when it needs them.
    static func word(_ text: String) -> String {
        text.wholeMatch(of: #/[A-Za-z0-9_@%+=:,.\/\-]+/#) != nil ? text : TerminalSession.quoted(text)
    }

    // MARK: - The file, and what is around it

    private struct File {
        /// Inside the project.
        let path: String
        let text: String
        let root: URL
        /// Its lines, the ones too long for a person to have written left
        /// empty: looking through a packed script's would take minutes.
        let lines: [Substring]

        init(path: String, text: String, root: URL) {
            (self.path, self.text, self.root) = (path, text, root)
            lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { $0.utf8.count > 600 ? "" : $0 }
        }

        var name: String { (path as NSString).lastPathComponent }
        var folder: String { (path as NSString).deletingLastPathComponent }
        var type: String { (path as NSString).pathExtension.lowercased() }

        /// What its first line says runs it.
        var shebang: String? {
            guard text.hasPrefix("#!") else { return nil }
            let line = text.prefix { !$0.isNewline }.dropFirst(2).trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? nil : line
        }

        /// The first line with this in it, from 1.
        func line<Output>(_ pattern: Regex<Output>) -> Int? {
            lines.firstIndex { !$0.isEmpty && $0.firstMatch(of: pattern) != nil }.map { $0 + 1 }
        }

        /// What a named part of the first line with this in it is.
        func line(_ pattern: Regex<(Substring, name: Substring)>, _ part: String) -> String? {
            lines.lazy.compactMap { $0.firstMatch(of: pattern) }.first.map { String($0.output.name) }
        }

        func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) }

        func read(_ path: String) -> File? {
            guard let data = try? Data(contentsOf: root.appendingPathComponent(path)), data.count < 1 << 20 else { return nil }
            return File(path: path, text: String(decoding: data, as: UTF8.self), root: root)
        }

        /// The other files of a type in its folder.
        func siblings(_ type: String) -> [File] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? []
            return names.filter { $0.hasSuffix("." + type) && $0 != name }.sorted().prefix(80).compactMap { read(Self.join(folder, $0)) }
        }

        /// Its folder and the ones above it, up to the project's own.
        private var folders: [String] {
            var all = [folder]
            while let last = all.last, !last.isEmpty { all.append((last as NSString).deletingLastPathComponent) }
            return all
        }

        /// The nearest of them with one of these in it.
        func nearest(_ names: [String]) -> String? {
            folders.first { folder in names.contains { exists(Self.join(folder, $0)) } }
        }

        func above(where matches: (String) -> Bool) -> Bool {
            folders.contains { folder in
                ((try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(folder).path)) ?? []).contains(where: matches)
            }
        }

        static func join(_ folder: String, _ name: String) -> String { folder.isEmpty ? name : folder + "/" + name }

        /// A path as it is from one of the folders above it.
        static func inside(_ folder: String, _ path: String) -> String {
            folder.isEmpty ? path : path == folder ? "" : String(path.dropFirst(folder.count + 1))
        }
    }
}
