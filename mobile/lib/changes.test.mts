import assert from "node:assert/strict";
import test from "node:test";

import { changeGaps, changeSpan, fileChanges, lineNumber, undoOf } from "./changes.ts";

const diff = [
  "diff --git a/index.html b/index.html",
  "--- a/index.html",
  "+++ b/index.html",
  "@@ -41,3 +41,5 @@",
  " <a class=\"download\"",
  "-href=\"/dl/v0.50.0/Agentman.dmg\">",
  "+href=\"/dl/latest\" data-version>",
  "+Download for Mac",
  "+<small>{version}</small>",
  " </a>",
  "@@ -84,2 +86,5 @@",
  " <script type=\"module\">",
  "+const r = await fetch('/release.json')",
  "+const { version } = await r.json()",
  "+fill('[data-version]', version)",
  " </script>",
  "",
].join("\n");

test("a file's changes are its hunks, with the lines around them", () => {
  const changes = fileChanges(diff);
  assert.equal(changes.length, 2);
  assert.deepEqual(changes.map((change) => [change.added, change.removed]), [[3, 1], [3, 0]]);
  assert.deepEqual(changes.map(changeSpan), ["42–44", "87–89"]);
  // One column: a removed line by its old number, the rest by their new.
  assert.deepEqual(changes[0].rows.map(lineNumber), [41, 42, 42, 43, 44, 45]);
});

test("an undo sends what the change made and what it replaced", () => {
  assert.deepEqual(undoOf(fileChanges(diff)[0]), {
    newStart: 41,
    newLines: ["<a class=\"download\"", "href=\"/dl/latest\" data-version>", "Download for Mac", "<small>{version}</small>", "</a>"],
    oldLines: ["<a class=\"download\"", "href=\"/dl/v0.50.0/Agentman.dmg\">", "</a>"],
  });
});

test("the unchanged lines between changes, and after the last", () => {
  const changes = fileChanges(diff);
  assert.deepEqual(changeGaps(changes, 100), { before: [40, 40], after: 10 });
  assert.deepEqual(changeGaps(changes, null), { before: [40, 40], after: 0 });
  assert.deepEqual(changeGaps([], 3), { before: [], after: 3 });
});

test("a change that only removed lines is placed by those", () => {
  const [change] = fileChanges("@@ -5,3 +5,2 @@\n a\n-gone\n b\n");
  assert.equal(changeSpan(change), "6");
});
