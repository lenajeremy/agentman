import assert from "node:assert/strict";
import test from "node:test";

import { decodeDaemonEvent, isHiddenFromLists, isSideChat } from "./protocol.ts";

const base = {
  id: "claude:s", kind: "claude", nativeId: "s", name: "app", cwd: "/work/app",
  state: "idle", inject: "api", startedAt: 1, lastActivityAt: 2,
};

test("a side chat, a fork and a switched thread decode with how they relate", () => {
  const event = decodeDaemonEvent({
    type: "sessions",
    sessions: [
      { ...base, id: "claude:side", parentSessionId: "claude:s", relation: "side" },
      { ...base, id: "claude:fork", parentSessionId: "claude:s", relation: "fork" },
      { ...base, id: "claude:old", supersededBy: "codex:new" },
      { ...base, id: "codex:new", kind: "codex", parentSessionId: "claude:old", relation: "handoff" },
      // A newer Mac's relation still lists.
      { ...base, id: "claude:later", parentSessionId: "claude:s", relation: "something-new" },
    ],
  });
  assert.ok(event && event.type === "sessions");
  const sessions = event.sessions ?? [];
  assert.equal(sessions.length, 5);
  const by = Object.fromEntries(sessions.map((session) => [session.id, session]));
  assert.equal(by["claude:side"].relation, "side");
  assert.equal(by["claude:fork"].parentSessionId, "claude:s");
  assert.equal(by["claude:old"].supersededBy, "codex:new");

  // Lists leave out the side chat, which its thread lists, and the session
  // Codex took over; the fork and the new session are threads of their own.
  assert.deepEqual(
    sessions.filter((session) => !isHiddenFromLists(session)).map((session) => session.id),
    ["claude:fork", "codex:new", "claude:later"],
  );
  assert.equal(isSideChat(by["claude:side"]), true);
  assert.equal(isSideChat(by["claude:fork"]), false);
});

test("a session with a relation that is not a word is refused", () => {
  const event = decodeDaemonEvent({
    type: "sessions",
    sessions: [{ ...base, relation: 7 }, { ...base, id: "claude:ok" }],
  });
  assert.ok(event && event.type === "sessions");
  assert.deepEqual((event.sessions ?? []).map((session) => session.id), ["claude:ok"]);
});

test("a switch divider keeps its agents, and a broken one keeps its words", () => {
  const page = (handoff: unknown) => decodeDaemonEvent({
    type: "messages",
    sessionId: "codex:new",
    messages: [{
      id: "handoff-div:t:1", sessionId: "codex:new", role: "system", ts: 5,
      text: "Switched from Claude Code to Codex", notice: "handoff", handoff,
    }],
  });
  const good = page({ fromKind: "claude", toKind: "codex", mode: "full" });
  assert.ok(good && good.type === "messages");
  assert.deepEqual(good.messages?.[0].handoff, { fromKind: "claude", toKind: "codex", mode: "full" });

  const broken = page({ fromKind: 3 });
  assert.ok(broken && broken.type === "messages");
  assert.equal(broken.messages?.[0].text, "Switched from Claude Code to Codex");
  assert.equal(broken.messages?.[0].handoff, undefined);
});
