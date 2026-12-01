import assert from "node:assert/strict";
import test from "node:test";

import { numberedLines, ranSaysMore, runDuration, searchFinds, stepDetail, stepTitle } from "./steps.ts";
import type { Message } from "./protocol.ts";

function step(name: string, over: Partial<Message> & { title?: string; summary?: string; status?: "ok" | "error" | "running" } = {}): Message {
  return {
    id: over.id ?? name, sessionId: "s", role: "tool", ts: over.ts ?? 0, text: over.text,
    tool: { name, title: over.title, summary: over.summary, status: over.status ?? "ok" },
  };
}

test("a step reads as its verb and what it acted on", () => {
  assert.deepEqual(stepTitle(step("Read", { title: "Read package.json" })), { verb: "Read", target: "package.json" });
  assert.deepEqual(stepTitle(step("Grep", { title: "Searched for “expo-crypto”" })), { verb: "Searched", target: "expo-crypto" });
  assert.deepEqual(stepTitle(step("Bash", { title: "Ran the Go tests" })), { verb: "Ran", target: "the Go tests" });
  assert.deepEqual(stepTitle(step("Bash", { title: "Checked the build" })), { verb: "Checked the build", target: "" });
  assert.deepEqual(stepTitle(step("Read", { summary: "/Users/me/app/src/a.ts" }), "/Users/me/app"), { verb: "Read", target: "src/a.ts" });
  // The title names the file; its path in the project says which.
  assert.deepEqual(stepTitle(step("Read", { title: "Read e2e.ts", summary: "/Users/me/app/mobile/lib/e2e.ts" }), "/Users/me/app"),
    { verb: "Read", target: "mobile/lib/e2e.ts" });
  assert.deepEqual(stepTitle(step("Read", { title: "Read e2e.ts", summary: "/etc/hosts" }), "/Users/me/app"), { verb: "Read", target: "/etc/hosts" });
});

test("what came back, in a few words", () => {
  assert.equal(stepDetail(step("Read", { text: "a\nb\nc\n" })), "3 lines");
  assert.equal(stepDetail(step("Grep", { text: "a.ts:3:x\nb.ts:5:y\nc.ts:1:z" })), "Found in 3 files");
  assert.equal(stepDetail(step("Grep", { text: "a.ts:3:x\na.ts:9:y" })), "2 matches");
  assert.equal(stepDetail(step("Bash", { status: "error", text: "boom" })), "Failed");
  assert.equal(stepDetail(step("Read")), "");
});

test("a search's finds, by file", () => {
  assert.deepEqual(searchFinds("lib/e2e.ts:3:import x\nlib/e2e.ts:88:await y\npkg.json:31:\"expo-crypto\"\nnot a find"), [
    { file: "lib/e2e.ts", lines: [{ n: 3, text: "import x" }, { n: 88, text: "await y" }] },
    { file: "pkg.json", lines: [{ n: 31, text: "\"expo-crypto\"" }] },
  ]);
});

test("how long a run took", () => {
  assert.equal(runDuration([step("a", { ts: 0 }), step("b", { ts: 14_000 })]), "14 seconds");
  assert.equal(runDuration([step("a", { ts: 0 }), step("b", { ts: 150_000 })]), "3 minutes");
  assert.equal(runDuration([step("a", { ts: 0 })]), "");
});

test("a read's numbered lines, and when the raw command says more", () => {
  assert.deepEqual(numberedLines("     1\timport x\n     2\t"), [{ n: 1, text: "import x" }, { n: 2, text: "" }]);
  assert.deepEqual(numberedLines("  12→const a = 1;"), [{ n: 12, text: "const a = 1;" }]);
  assert.deepEqual(numberedLines("     1\tpackage relay\n     2\n     3\timport x"),
    [{ n: 1, text: "package relay" }, { n: 2, text: "" }, { n: 3, text: "import x" }], "an empty line's tab trimmed");
  assert.equal(numberedLines("42"), null, "a count is not a file");
  assert.equal(numberedLines("3\n5"), null);
  assert.equal(numberedLines("plain output\nmore"), null);
  const read = step("Read", { title: "Read e2e.ts", summary: "/Users/me/app/lib/e2e.ts" });
  assert.equal(ranSaysMore(read, "/Users/me/app"), false, "the title names the file");
  assert.equal(ranSaysMore(step("Bash", { title: "Built the app", summary: "npm run build" }), "/Users/me/app"), true);
  assert.equal(ranSaysMore(step("Grep", { title: "Searched for “x”", summary: "x" })), false);
});

