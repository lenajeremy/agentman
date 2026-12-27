import Foundation

/// What the editor does for Kraken beyond what its language server gives any
/// editor: a file put in order when it is saved, and `kraken lint --fix`.
enum Kraken {
    static let formatKey = "krakenFormatOnSave"
    static let importsKey = "krakenSortImportsOnSave"

    /// On until turned off, as in Kraken's own plugins for other editors.
    static var formats: Bool { UserDefaults.standard.object(forKey: formatKey) as? Bool ?? true }
    static var sortsImports: Bool { UserDefaults.standard.bool(forKey: importsKey) }

    static func isCode(_ path: String) -> Bool { (path as NSString).pathExtension.lowercased() == "kr" }

    /// In the compiler's own project, the compiler built there.
    static func built(in root: URL) -> String? {
        ["target/release/kraken", "target/debug/kraken"].first { FileManager.default.isExecutableFile(atPath: root.appendingPathComponent($0).path) }
    }

    /// The compiler as a command in one of a project's folders has it.
    static func command(in root: URL, from folder: String = "") -> String {
        guard let own = built(in: root) else { return "kraken" }
        let up = folder.split(separator: "/").map { _ in "../" }.joined()
        return (up.isEmpty ? "./" : up) + own
    }

    // MARK: - kraken.toml

    static let projectFile = "kraken.toml"

    /// The file a project starts at, from its kraken.toml: `entry` under
    /// `[package]`, or the one Kraken takes without it.
    static func entry(_ toml: String) -> String {
        var section = ""
        for line in toml.split(whereSeparator: \.isNewline).prefix(2000) where line.utf8.count < 600 {
            let line = line.drop { $0 == " " || $0 == "\t" }
            if let match = line.prefixMatch(of: #/\[\s*([^\[\]]+?)\s*\]/#) { section = String(match.1) }
            if section == "package", let match = line.prefixMatch(of: #/entry\s*=\s*(?:"([^"]+)"|'([^']+)')/#) {
                let path = String(match.1 ?? match.2 ?? "")
                return path.hasPrefix("./") ? String(path.dropFirst(2)) : path
            }
        }
        return "src/main.kr"
    }

    /// The compiler for a project: its own, the one a terminal there would
    /// run, or one where cargo and Homebrew put it.
    static func compiler(in root: URL, environment: [String: String]? = nil, home: String = NSHomeDirectory()) -> URL? {
        if let own = built(in: root) { return root.appendingPathComponent(own) }
        let named = (environment?["PATH"] ?? "").split(separator: ":").map(String.init)
        return (named + [home + "/.cargo/bin", home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"])
            .map { URL(fileURLWithPath: $0).appendingPathComponent("kraken") }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// Whether this Mac has Kraken, for what only its users need to see.
    static func isInstalled() async -> Bool {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if compiler(in: home) != nil { return true }
        let environment = await UserEnvironment.values(in: home, shell: TerminalSession.shell)
        return compiler(in: home, environment: environment) != nil
    }

    // MARK: - Fixing what the linter can

    /// How `kraken lint --fix` went for a file.
    enum Fixed: Equatable, Sendable {
        case fixed(Int)
        /// It ran, and left the file as it was: with mistakes, or not.
        case nothing(errors: Bool)
        case failed(String)

        var words: String {
            switch self {
            case .fixed(1): "Fixed 1 problem"
            case .fixed(let count): "Fixed \(count) problems"
            case .nothing(errors: true): "Nothing Kraken can fix by itself. Fix the errors first."
            case .nothing(errors: false): "Nothing Kraken can fix by itself"
            case .failed(let why): why
            }
        }
    }

    /// Repairs what is safe to repair in a file, on disk.
    static func fix(_ file: URL, in root: URL, environment: [String: String]?) async -> Fixed {
        guard let compiler = compiler(in: root, environment: environment) else { return .failed("The kraken compiler isn’t on this Mac") }
        let output = Subprocess.Collected()
        let exit = await Subprocess.run(compiler.path, ["lint", "--fix", file.path], timeout: 60) { output.add($0) }
        return read(output.text + "\n" + exit.error, status: exit.status)
    }

    /// Reads what `kraken lint --fix` said: "fixed 2 problems", and the count
    /// of what is left.
    static func read(_ said: String, status: Int32) -> Fixed {
        if let match = said.firstMatch(of: #/(?m)^fixed (\d+) problems?$/#), let count = Int(match.1), count > 0 { return .fixed(count) }
        if said.firstMatch(of: #/(?m)^(\d+) errors?, \d+ warnings?$/#) != nil || status == 0 { return .nothing(errors: status != 0) }
        let first = said.split(separator: "\n").first.map(String.init) ?? "kraken lint stopped"
        return .failed(first)
    }
}
