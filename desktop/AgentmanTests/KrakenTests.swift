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

    func testWhatTheLinterSaidIsRead() {
        XCTAssertEqual(Kraken.read("src/main.kr:1:1 …\n\nfixed 1 problem\n0 errors, 1 warning\n", status: 0), .fixed(1))
        XCTAssertEqual(Kraken.read("fixed 12 problems\n2 errors, 0 warnings", status: 1), .fixed(12))
        XCTAssertEqual(Kraken.read("0 errors, 2 warnings", status: 0), .nothing(errors: false))
        XCTAssertEqual(Kraken.read("", status: 0), .nothing(errors: false))
        XCTAssertEqual(Kraken.read("error: …\n1 error, 0 warnings", status: 1), .nothing(errors: true))
        XCTAssertEqual(Kraken.read("print(\"fixed 3 problems\")\n0 errors, 1 warning", status: 0), .nothing(errors: false), "the code it shows is not what it says")
        XCTAssertEqual(Kraken.read("\nerror: unknown flag --fix\nusage", status: 2), .failed("error: unknown flag --fix"))
        XCTAssertEqual(Kraken.Fixed.fixed(1).words, "Fixed 1 problem")
        XCTAssertEqual(Kraken.Fixed.fixed(3).words, "Fixed 3 problems")
    }

    func testTheRealLinterRepairsTheFileOnly() async throws {
        guard let compiler = Kraken.compiler(in: root) else { throw XCTSkip("No Kraken here") }
        let file = root.appendingPathComponent("it's a file.kr")
        try Data("import \"std/fs\"\n\nfn main() {\n    print(1)\n}\n".utf8).write(to: file)
        let first = await Kraken.fix(file, in: root, environment: ["PATH": compiler.deletingLastPathComponent().path])
        XCTAssertEqual(first, .fixed(1))
        XCTAssertFalse(try String(contentsOf: file, encoding: .utf8).contains("import"))
        let again = await Kraken.fix(file, in: root, environment: nil)
        XCTAssertEqual(again, .nothing(errors: false))
        try Data("fn main( {\n".utf8).write(to: file)
        let broken = await Kraken.fix(file, in: root, environment: nil)
        XCTAssertEqual(broken, .nothing(errors: true))
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "fn main( {\n")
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
