import Foundation

/// What the editor does for Kraken beyond what its language server gives any
/// editor: a file put in order when it is saved.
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
}
