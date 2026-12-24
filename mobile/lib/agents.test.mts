import assert from "node:assert/strict";
import { test } from "node:test";

import { launchAgents, picturesStayedBehind, switchAgentError, switchTargets } from "./agents.ts";

test("a thread can move to every agent but its own", () => {
  const targets = switchTargets("claude").map((agent) => agent.kind);
  assert.equal(targets.length, launchAgents.length - 1);
  assert.ok(!targets.includes("claude"));
  assert.ok(targets.includes("codex"));
});

test("Cursor's older name is still Cursor", () => {
  assert.ok(!switchTargets("cursor").some((agent) => agent.kind === "cursor-cli"));
  assert.ok(!switchTargets("cursor-cli").some((agent) => agent.kind === "cursor-cli"));
});

test("an agent the phone can't start still lists them all", () => {
  assert.equal(switchTargets("gemini").length, launchAgents.length);
});

test("a refused switch reads plainly", () => {
  assert.equal(
    switchAgentError("unsupported request", "Codex"),
    "Update Agentman on your Mac to carry threads on with another agent from here.",
  );
  assert.equal(switchAgentError("daemon: codex is not installed on this Mac", "Codex"), "Codex isn't installed on your Mac.");
  assert.equal(
    switchAgentError("That session's folder is no longer on disk", "Codex"),
    "Couldn't move this thread to Codex: that session's folder is no longer on disk",
  );
});

test("an older Mac that left the pictures out is told of", () => {
  assert.equal(picturesStayedBehind(0, {}), null);
  assert.equal(picturesStayedBehind(2, { uploads: 2 }), null);
  assert.match(picturesStayedBehind(1, {}) ?? "", /the picture wasn't sent/);
  assert.match(picturesStayedBehind(2, {}) ?? "", /the pictures weren't sent/);
});
