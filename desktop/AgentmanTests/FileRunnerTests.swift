import XCTest
@testable import Agentman

/// Which files can be run by themselves, and with what.
final class FileRunnerTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("runner-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func program(_ path: String) throws {
        try write(path, "#!/bin/sh\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent(path).path)
    }

    private func write(_ path: String, _ text: String = "") throws {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    /// "folder: command @line", or nil.
    private func found(_ path: String, _ text: String) -> String? {
        guard let run = FileRunner.find(path, text: text, in: root) else { return nil }
        return (run.command.folder.isEmpty ? "" : run.command.folder + ": ") + run.command.command + (run.line.map { " @\($0)" } ?? "")
    }

    func testGo() throws {
        let main = "package main\n\nimport \"fmt\"\n\nfunc main() {\n}\n"
        XCTAssertEqual(found("hi.go", main), "go run hi.go @5")
        XCTAssertNil(found("lib.go", "package lib\n\nfunc main() {}\n"))
        XCTAssertNil(found("main_test.go", main))
        try write("svc/go.mod", "module svc")
        XCTAssertEqual(found("svc/main.go", main), "svc: go run . @5")
        XCTAssertEqual(found("svc/cmd/am/main.go", main), "svc: go run ./cmd/am @5")
        // The file beside the one with main runs the same program.
        try write("svc/main.go", main)
        XCTAssertEqual(found("svc/flags.go", "package main\n\nvar x = 1\n"), "svc: go run .")
        XCTAssertNil(found("svc/other/flags.go", "package main\n\nvar x = 1\n"))
        XCTAssertEqual(found("svc/gen.go", "//go:build ignore\n\npackage main\n\nfunc main() {}\n"), "go run svc/gen.go @5")
    }

    func testJavaScript() throws {
        XCTAssertEqual(found("a.js", "console.log('hi')\n"), "node a.js")
        XCTAssertEqual(found("a.ts", "const x: number = 1\nmain(x)\n"), "node a.ts")
        XCTAssertEqual(found("a b.mjs", "await go()\n"), "node 'a b.mjs'")
        XCTAssertEqual(found("s.mjs", "#!/usr/bin/env node\nexport const x = 1\n"), "node s.mjs")
        XCTAssertNil(found("lib.ts", "export function a() {}\nsetup()\n"))
        XCTAssertNil(found("vite.config.ts", "defineConfig({})\n"))
        XCTAssertNil(found("a.test.ts", "test('a', () => {})\n"))
        XCTAssertNil(found("types.d.ts", "declare(1)\n"))
        XCTAssertNil(found("page.js", "document.querySelector('a')\n"))
        XCTAssertNil(found("main.ts", "import './app.css'\nmount()\n"))
        XCTAssertNil(found("App.tsx", "render()\n"))
        XCTAssertNil(found("keep.ts", "import { store } from '../store'\nstore.subscribe(() => {})\n"))
        XCTAssertEqual(found("seed.ts", "import { db } from './db.ts'\ndb.seed()\n"), "node seed.ts")
        XCTAssertNil(found("types.ts", "interface A { b: string }\ntype C = A\n"))
        try write("web/package.json", "{}")
        XCTAssertEqual(found("web/scripts/seed.ts", "seed()\n"), "web: node scripts/seed.ts")
        try write("web/node_modules/.bin/tsx")
        XCTAssertEqual(found("web/scripts/seed.ts", "seed()\n"), "web: npx tsx scripts/seed.ts")
        try write("web/bun.lock")
        XCTAssertEqual(found("web/scripts/seed.ts", "seed()\n"), "web: bun scripts/seed.ts")
        try write("d/deno.json", "{}")
        XCTAssertEqual(found("d/x.ts", "serve()\n"), "d: deno run -A x.ts")
    }

    func testPython() throws {
        let main = "import os\n\ndef go():\n    pass\n\nif __name__ == \"__main__\":\n    go()\n"
        XCTAssertEqual(found("a.py", main), "python3 a.py @6")
        XCTAssertEqual(found("a.py", "print('hi')\n"), "python3 a.py")
        XCTAssertNil(found("a.py", "\"\"\"\nprint('in a comment')\n\"\"\"\nimport os\n\ndef go():\n    print(1)\n"))
        XCTAssertNil(found("a.py", "from dotenv import load_dotenv\nload_dotenv()\napp = App()\napp.include_router(x)\n"))
        XCTAssertNil(found("test_a.py", main))
        XCTAssertNil(found("pkg/__init__.py", "print(1)\n"))
        try write("api/requirements.txt")
        try write("api/.venv/bin/python")
        XCTAssertEqual(found("api/tools/a.py", main), "api: .venv/bin/python tools/a.py @6")
        XCTAssertEqual(found("api/tools/b.py", "from .a import go\ngo()\n"), "api: .venv/bin/python -m tools.b")
        try write("uvp/pyproject.toml")
        try write("uvp/uv.lock")
        XCTAssertEqual(found("uvp/a.py", main), "uvp: uv run python a.py @6")
    }

    func testRust() throws {
        let main = "use std::io;\n\nfn main() {\n}\n"
        XCTAssertTrue(found("one.rs", main)!.hasPrefix("rustc one.rs -o \"$TMPDIR/one-"))
        try write("k/Cargo.toml", "[package]\nname = \"kraken\"\n")
        XCTAssertEqual(found("k/src/main.rs", main), "k: cargo run --quiet @3")
        XCTAssertEqual(found("k/src/bin/import.rs", main), "k: cargo run --quiet --bin import @3")
        XCTAssertEqual(found("k/src/bin/tool/main.rs", main), "k: cargo run --quiet --bin tool @3")
        XCTAssertEqual(found("k/examples/hi.rs", main), "k: cargo run --quiet --example hi @3")
        XCTAssertNil(found("k/src/lib.rs", "pub fn a() {}\n"))
        XCTAssertNil(found("k/build.rs", main))
        try write("k/src/bin/import.rs", main)
        XCTAssertEqual(found("k/src/main.rs", main), "k: cargo run --quiet --bin kraken @3")
    }

    func testSwiftCAndKraken() throws {
        XCTAssertEqual(found("a.swift", "print(\"hi\")\n"), "swift a.swift")
        XCTAssertNil(found("View.swift", "import SwiftUI\n\nstruct A: View {\n}\n"))
        XCTAssertTrue(found("m.swift", "@main\nstruct A { static func main() {} }\n")!.hasPrefix("swiftc -parse-as-library -o \"$TMPDIR/m-"))
        try write("p/Package.swift")
        XCTAssertEqual(found("p/Sources/tool/main.swift", "print(1)\n"), "p: swift run --quiet tool")
        XCTAssertNil(found("p/Sources/tool/Other.swift", "struct A {}\n"))
        // `swift run` goes by the product's name, then the target's.
        try write("q/Package.swift", """
        let package = Package(name: "q", products: [
            .library(name: "Kit", targets: ["Kit"]),
            .executable(name: "my-cli", targets: ["CLI"]),
            .executable(
                name: "server",
                targets: ["Kit", "Web"]
            ),
        ], targets: [
            .executableTarget(name: "CLI", dependencies: [.product(name: "Args", package: "args")]),
            .executableTarget(name: "Web", dependencies: ["Kit"], path: "Sources/web-app"),
            .executableTarget(name: "Plain", path: "Sources/plain/"),
        ])
        """)
        XCTAssertEqual(found("q/Sources/CLI/main.swift", "print(1)\n"), "q: swift run --quiet my-cli")
        XCTAssertEqual(found("q/Sources/web-app/main.swift", "print(1)\n"), "q: swift run --quiet server")
        XCTAssertEqual(found("q/Sources/plain/main.swift", "print(1)\n"), "q: swift run --quiet Plain")
        XCTAssertEqual(found("q/Sources/Other/main.swift", "print(1)\n"), "q: swift run --quiet Other")
        try write("app/project.yml")
        XCTAssertNil(found("app/a.swift", "print(1)\n"))

        let c = "#include <stdio.h>\n#include \"list.h\"\n\nint main(void) {\n}\n"
        XCTAssertTrue(found("a.c", c)!.hasPrefix("cc -Wall a.c -o \"$TMPDIR/a-"))
        try write("list.c", "int size() { return 1; }\n")
        XCTAssertTrue(found("a.c", c)!.hasPrefix("cc -Wall a.c list.c -o \"$TMPDIR/a-"))
        XCTAssertNil(found("list.c", "int size() { return 1; }\n"))

        XCTAssertEqual(found("hello.kr", "struct A {}\n\nfn main() {\n}\n"), "kraken run hello.kr @3")
        XCTAssertNil(found("lib.kr", "fn add(a: int) -> int { a }\n"))
        try program("target/release/kraken")
        XCTAssertEqual(found("examples/hello.kr", "fn main() {\n}\n"), "./target/release/kraken run examples/hello.kr @1")
    }

    func testAKrakenProjectIsRunAsOne() throws {
        let main = "fn main() {\n}\n"
        try write("shop/kraken.toml", "[package]\nname = \"shop\"\n")
        XCTAssertEqual(found("shop/src/main.kr", main), "shop: kraken run @1")
        XCTAssertEqual(found("shop/src/tool.kr", main), "shop: kraken run src/tool.kr @1", "another program in it")
        XCTAssertNil(found("shop/src/cart.kr", "pub fn total() -> int { 1 }\n"))
        try write("shop/kraken.toml", "[build]\nentry = \"no.kr\"\n[ package ] # ours\nname = \"shop\"\nentry = './app.kr' # here\n")
        XCTAssertEqual(found("shop/app.kr", main), "shop: kraken run @1")
        XCTAssertEqual(found("shop/src/main.kr", main), "shop: kraken run src/main.kr @1")
        try program("target/debug/kraken")
        XCTAssertEqual(found("shop/app.kr", main), "shop: ../target/debug/kraken run @1", "the compiler built here, from the project's folder")
        try write("kraken.toml", "")
        XCTAssertEqual(found("src/main.kr", main), "./target/debug/kraken run @1")
    }

    func testScriptsAndTheRest() throws {
        XCTAssertEqual(found("run.sh", "echo hi\n"), "sh run.sh")
        XCTAssertEqual(found("run.sh", "#!/bin/bash -e\necho hi\n"), "/bin/bash -e run.sh")
        XCTAssertEqual(found("tool", "#!/usr/bin/env ruby\nputs 1\n"), "ruby tool")
        try write("bin/x", "#!/bin/sh\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("bin/x").path)
        XCTAssertEqual(found("bin/x", "#!/bin/sh\n"), "./bin/x")
        for (path, text) in [("README.md", "# hi"), ("a.json", "{}"), ("style.css", "a {}"), ("empty.py", ""), ("empty.go", "")] {
            XCTAssertNil(found(path, text), path)
        }
    }

    /// A packed script is one line of hundreds of thousands of characters.
    func testAPackedScriptTakesNoTime() {
        let packed = String(repeating: "const a=b(c=>d(e),f=g(h));", count: 15_000)
        let began = Date()
        for name in ["app.js", "a.py", "a.go", "a.swift", "a.rs", "a.c", "a.kr", "a.sh"] { _ = FileRunner.find(name, text: packed, in: root) }
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
    }

    /// AGENTMAN_RUN_ROOTS=<folder>:<folder> lists what each project's files get.
    func testListsRealProjects() throws {
        guard let roots = ProcessInfo.processInfo.environment["AGENTMAN_RUN_ROOTS"] else { throw XCTSkip("Nothing to list") }
        var out = ""
        for path in roots.split(separator: ":") {
            let root = URL(fileURLWithPath: String(path))
            let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])!
            out += "== \(path)\n"
            var read = 0
            var slowest = (0.0, "")
            let began = Date()
            for case let url as URL in files {
                if ["node_modules", "target", "dist", "build", "vendor", "Pods"].contains(url.lastPathComponent) { files.skipDescendants(); continue }
                guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
                read += 1
                let name = String(url.path.dropFirst(root.path.count + 1))
                let start = Date()
                defer {
                    let took = Date().timeIntervalSince(start) * 1000
                    if took > slowest.0 { slowest = (took, name) }
                }
                if let run = FileRunner.find(name, text: text, in: root) {
                    out += "\(name)  →  \(run.command.folder.isEmpty ? "" : "[\(run.command.folder)] ")\(run.command.command)\(run.line.map { "  @\($0)" } ?? "")\n"
                }
            }
            out += "(\(read) files, \(String(format: "%.1f", Date().timeIntervalSince(began) * 1000 / Double(max(read, 1)))) ms each, slowest \(Int(slowest.0)) ms: \(slowest.1))\n"
        }
        try Data(out.utf8).write(to: URL(fileURLWithPath: ProcessInfo.processInfo.environment["AGENTMAN_RUN_LIST"]!))
    }
}
