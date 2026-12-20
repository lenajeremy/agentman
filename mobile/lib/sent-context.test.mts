import assert from "node:assert/strict";
import { test } from "node:test";

import { handedLabel, splitSentContext } from "./sent-context.ts";

const handoff = (mode: string, body = "Original request:\nFix it\n") =>
  `<agentman-handoff from="claude" to="codex" mode="${mode}">\nYou (Codex) are taking over…\n<carried_context>\n${body}</carried_context>\n</agentman-handoff>`;

test("a switched thread's first message shows only what was typed", () => {
  const split = splitSentContext(`${handoff("full")}\n\nKeep going with the limits`);
  assert.equal(split.text, "Keep going with the limits");
  assert.deepEqual(split.handoff, { from: "claude", to: "codex", mode: "full" });
  assert.equal(handedLabel(split.handoff!), "Context from Claude Code");
});

test("pictures sent with it stay ahead of the words, for the picture strip", () => {
  const split = splitSentContext(`${handoff("side")}\n\n/Users/mac/.agentman/images/s/a.png Why is it grey?`);
  assert.equal(split.text, "/Users/mac/.agentman/images/s/a.png Why is it grey?");
  assert.equal(handedLabel(split.handoff!), "Context from the thread");
});

test("a fork with no words of its own is all context", () => {
  const split = splitSentContext(handoff("fork"));
  assert.equal(split.text, "");
  assert.equal(handedLabel(split.handoff!), "Forked from Claude Code");
});

test("what the Mac asks for itself isn't shown as the person's words", () => {
  const forked = splitSentContext(
    `${handoff("fork")}\n\nContext has been carried over to this forked thread. Briefly summarize where things stand and wait for my next instruction.`,
  );
  assert.equal(forked.text, "");
  assert.equal(handedLabel(forked.handoff!), "Forked from Claude Code");
  // The same words typed without a hand-over are the person's own.
  const typed = "Briefly acknowledge the handoff and where things stand, then wait for my next instruction.";
  assert.equal(splitSentContext(typed).text, typed);
});

test("a block cut short never shows as words", () => {
  const split = splitSentContext('<agentman-handoff from="codex" to="claude" mode="full">\nYou (Claude Code) are taking ov');
  assert.equal(split.text, "");
  assert.equal(handedLabel(split.handoff!), "Context from Codex");
});

test("mentions become chips", () => {
  const message = [
    "Compare with @Auth refactor and #12",
    "",
    "<referenced_context>",
    "Attached context from Agentman mentions:",
    '<thread id="claude:1" name="Auth refactor" agent="claude" folder="/Users/me/code/api">',
    "User: hi",
    "</thread>",
    "",
    '<pull_request number="12" title="Add rate limits" state="open">',
    "Changed files: a.go",
    "</pull_request>",
    "",
    '<project name="site" path="/Users/me/code/site">',
    "README",
    "</project>",
    "</referenced_context>",
  ].join("\n");
  const split = splitSentContext(message);
  assert.equal(split.text, "Compare with @Auth refactor and #12");
  assert.deepEqual(split.references, [
    { kind: "thread", title: "Auth refactor" },
    { kind: "pr", title: "#12 Add rate limits" },
    { kind: "project", title: "site" },
  ]);
});

test("a message that only talks about the tags is left alone", () => {
  const message = "Why does <referenced_context> show up in my bubble?";
  assert.deepEqual(splitSentContext(message), { handoff: null, references: [], text: message });
  const quoted = "Look:\n<referenced_context>\nAttached context from Agentman mentions:\n</referenced_context>\nand then more words";
  assert.equal(splitSentContext(quoted).text, quoted);
});
