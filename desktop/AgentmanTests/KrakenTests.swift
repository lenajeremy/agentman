import XCTest
@testable import Agentman

final class KrakenTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("kraken-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func program(_ path: String, _ script: String = "#!/bin/sh\n") throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(script.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    func testTheCompilerIsTheProjectsOwnThenTheTerminalsThenCargos() throws {
        let home = root.appendingPathComponent("home").path
        XCTAssertNil(Kraken.compiler(in: root, environment: ["PATH": root.path + "/bin"], home: home).flatMap { $0.path.hasPrefix(root.path) ? $0 : nil })
        try program("home/.cargo/bin/kraken")
        XCTAssertEqual(Kraken.compiler(in: root, environment: ["PATH": root.path + "/bin"], home: home)?.path, home + "/.cargo/bin/kraken")
        try program("bin/kraken")
        XCTAssertEqual(Kraken.compiler(in: root, environment: ["PATH": "/nowhere:" + root.path + "/bin"], home: home)?.path, root.path + "/bin/kraken")
        try program("target/debug/kraken")
        XCTAssertEqual(Kraken.compiler(in: root, environment: ["PATH": root.path + "/bin"], home: home)?.path, root.path + "/target/debug/kraken")
        try program("target/release/kraken")
        XCTAssertEqual(Kraken.compiler(in: root, environment: nil, home: home)?.path, root.path + "/target/release/kraken")
    }

    func testFormattingIsOnUntilTurnedOffAndSortingIsOffUntilTurnedOn() {
        let kept = [Kraken.formatKey, Kraken.importsKey].map { ($0, UserDefaults.standard.object(forKey: $0)) }
        defer { for (key, value) in kept { UserDefaults.standard.set(value, forKey: key) } }
        for (key, _) in kept { UserDefaults.standard.removeObject(forKey: key) }
        XCTAssertTrue(Kraken.formats)
        XCTAssertFalse(Kraken.sortsImports)
        UserDefaults.standard.set(false, forKey: Kraken.formatKey)
        UserDefaults.standard.set(true, forKey: Kraken.importsKey)
        XCTAssertFalse(Kraken.formats)
        XCTAssertTrue(Kraken.sortsImports)
        XCTAssertTrue(Kraken.isCode("src/Main.KR"))
        XCTAssertFalse(Kraken.isCode("kr"))
    }
}
