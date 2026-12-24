import assert from "node:assert/strict";
import { test } from "node:test";

import { expandPRMentions, prMentionAt, prStateLabel, withPRMention } from "./pr-mentions.ts";

const pr = { number: 12, title: "Add rate limits", state: "OPEN", branch: "rate-limits", url: "https://github.com/o/r/pull/12" };

test("a # word at the caret is a mention, wherever it starts", () => {
  assert.deepEqual(prMentionAt("#", 1), { start: 0, end: 1, query: "" });
  assert.deepEqual(prMentionAt("look at #rate", 13), { start: 8, end: 13, query: "rate" });
  assert.deepEqual(prMentionAt("see #12 now", 7), { start: 4, end: 7, query: "12" });
});

test("not mid-word, not inside a word, not a ## heading", () => {
  assert.equal(prMentionAt("#rate", 3), null);
  assert.equal(prMentionAt("issue#12", 8), null);
  assert.equal(prMentionAt("## Plan", 2), null);
  assert.equal(prMentionAt("plain words", 5), null);
});

test("picking puts the number in and the caret after it", () => {
  const at = prMentionAt("look at #rate", 13)!;
  assert.deepEqual(withPRMention("look at #rate", at, pr), { text: "look at #12 ", caret: 12 });
  const mid = prMentionAt("look at #ra and fix", 11)!;
  assert.deepEqual(withPRMention("look at #ra and fix", mid, pr), { text: "look at #12 and fix", caret: 12 });
});

test("a picked number goes out with its title and one reference", () => {
  const picked = new Map([[12, pr]]);
  const sent = expandPRMentions("Review #12, then #12 again, not #13 or issue#12.", picked);
  assert.equal(sent.text, 'Review PR #12 ("Add rate limits"), then PR #12 ("Add rate limits") again, not #13 or issue#12.');
  assert.deepEqual(sent.references, [
    { kind: "pr", number: 12, name: "Add rate limits", branch: "rate-limits", url: "https://github.com/o/r/pull/12" },
  ]);
});

test("nothing picked, nothing changed", () => {
  assert.deepEqual(expandPRMentions("Fix #12", new Map()), { text: "Fix #12", references: [] });
  assert.deepEqual(expandPRMentions("#123 is not #12", new Map([[12, pr]])).text, '#123 is not PR #12 ("Add rate limits")');
});

test("where it stands, in a word", () => {
  assert.equal(prStateLabel(pr), "Open");
  assert.equal(prStateLabel({ ...pr, draft: true }), "Draft");
  assert.equal(prStateLabel({ ...pr, state: "MERGED" }), "Merged");
  assert.equal(prStateLabel({ ...pr, state: "closed" }), "Closed");
});
