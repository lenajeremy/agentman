import assert from "node:assert/strict";
import test from "node:test";

import type { Message } from "./protocol.ts";
import { lastSaid, oneLine } from "./said.ts";

const message = (over: Partial<Message>): Message => ({ id: "m", sessionId: "s", role: "assistant", ts: 1, ...over });

test("what an agent said last is its last answer, in one plain line", () => {
  const messages = [
    message({ role: "user", text: "Fix the pricing page" }),
    message({ text: "Looking at **pricing.tsx** now." }),
    message({ role: "tool", text: "ran the tests" }),
    message({ text: "Done.\n\n- Price is **12**\n- Plan is `team`\n\n```ts\nconst price = 12;\n```" }),
    message({ text: "A side task's answer", isSidechain: true }),
    message({ text: "   " }),
  ];
  assert.equal(lastSaid(messages), "Done. Price is 12 Plan is team");
  assert.equal(lastSaid([message({ role: "user", text: "Hello" })]), null, "nothing said yet");
});

test("a long answer is cut at a word's end with an ellipsis", () => {
  const line = oneLine(`# Summary\n\n${"word ".repeat(80)}`, 40);
  assert.ok(line.length <= 40);
  assert.ok(line.startsWith("Summary word word"));
  assert.ok(line.endsWith("…"));
  assert.equal(oneLine("> Quoted [link](https://example.com) text"), "Quoted link text");
});
