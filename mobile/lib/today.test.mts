import assert from "node:assert/strict";
import test from "node:test";

import { ARCHIVE_AFTER, colourIndex, hasNews, isArchived, pinnedFirst, projectGroups, projectName, projectTitle, seenToTell, todayParts, when, type Seen } from "./today.ts";
import type { Session } from "./protocol.ts";

const now = new Date(2026, 11, 1, 15, 0).getTime();
const hour = 3_600_000;

function session(over: Partial<Session> = {}): Session {
  return {
    id: over.id ?? "s", kind: "claude", nativeId: "n", name: over.id ?? "s",
    cwd: "/Users/me/code/app", state: "idle", inject: "tmux",
    startedAt: now - 5 * hour, lastActivityAt: now - hour, ...over,
  } as Session;
}

test("Today sorts agents the way the Mac does", () => {
  const rows = [
    { session: session({ id: "asking-late", state: "waiting_input", lastActivityAt: now - 1000 }) },
    { session: session({ id: "asking-early", state: "idle", question: { id: "q", prompt: "?", options: [] }, lastActivityAt: now - hour }) },
    { session: session({ id: "busy", state: "busy" }) },
    { session: session({ id: "new", state: "idle", lastActivityAt: now - 2 * hour }) },
    { session: session({ id: "seen-today", state: "idle", lastActivityAt: now - 3 * hour }) },
    { session: session({ id: "seen-yesterday", state: "idle", lastActivityAt: now - 20 * hour }) },
    { session: session({ id: "ended", state: "ended" }) },
  ];
  const parts = todayParts(rows, (row) => row.session.id === "new", now);
  assert.deepEqual(parts.needsYou.map((row) => row.session.id), ["asking-early", "asking-late"]);
  assert.deepEqual(parts.working.map((row) => row.session.id), ["busy"]);
  assert.deepEqual(parts.ready.map((row) => row.session.id), ["new"]);
  assert.deepEqual(parts.idle.map((row) => row.session.id), ["seen-today", "seen-yesterday"]);
});

test("an agent opened stays on Today, idle, until it is archived", () => {
  const opened = { session: session({ id: "opened", state: "idle", lastActivityAt: now - 1000 }) };
  const days = { session: session({ id: "days", state: "idle", lastActivityAt: now - 2 * 24 * hour }) };
  const stale = { session: session({ id: "stale", state: "idle", lastActivityAt: now - ARCHIVE_AFTER - hour }) };
  const rows = [stale, days, opened];
  assert.deepEqual(todayParts(rows, () => true, now).ready.map((row) => row.session.id), ["opened", "days"], "news until opened");
  const parts = todayParts(rows, () => false, now);
  assert.deepEqual(parts.ready, []);
  assert.deepEqual(parts.idle.map((row) => row.session.id), ["opened", "days"], "latest first; three idle days archive it");
  const archivedByHand = todayParts(rows, () => false, now, (row) => isArchived(row.session, { archived: { opened: now } }, now));
  assert.deepEqual(archivedByHand.idle.map((row) => row.session.id), ["days"], "archived by hand");
});

test("an agent is news until it is seen as it is", () => {
  const seen: Seen = { since: now - 10 * hour, seen: { a: now - hour } };
  assert.equal(hasNews(seen, "a", session({ lastActivityAt: now - hour })), false, "seen as it is");
  assert.equal(hasNews(seen, "a", session({ lastActivityAt: now - 1000 })), true, "active since");
  assert.equal(hasNews(seen, "b", session({ lastActivityAt: now - hour })), true, "never seen, since tracking began");
  assert.equal(hasNews(seen, "b", session({ lastActivityAt: now - 11 * hour })), false, "before tracking began");
  assert.equal(hasNews(seen, "b", session({ state: "busy" })), false, "working isn't done");
  assert.equal(hasNews(seen, "b", session({ state: "waiting_input" })), false, "asking isn't done");
});

test("an agent seen on any app is no news here", () => {
  const seen: Seen = { since: now - 10 * hour, seen: {} };
  const done = session({ id: "a", lastActivityAt: now - hour });
  assert.equal(hasNews(seen, "mac:a", done), true, "not seen anywhere");
  assert.equal(hasNews(seen, "mac:a", done, now - hour), false, "seen on the Mac as it is");
  assert.equal(hasNews(seen, "mac:a", done, now - 2 * hour), true, "seen on the Mac before it last finished");
  const here: Seen = { since: now - 10 * hour, seen: { "mac:a": now - hour } };
  assert.equal(hasNews(here, "mac:a", done, now - 2 * hour), false, "seen here, whatever the Mac kept");
});

test("only what an idle agent did since the Mac last heard is told", () => {
  const sessions = [
    session({ id: "done", lastActivityAt: now - hour }),
    session({ id: "told", lastActivityAt: now - hour }),
    session({ id: "busy", state: "busy", lastActivityAt: now - 1000 }),
    session({ id: "asking", state: "waiting_input", lastActivityAt: now - 1000 }),
    session({ id: "quiet", lastActivityAt: 0 }),
  ];
  assert.deepEqual(seenToTell(sessions, { told: now - hour }), { done: now - hour });
  assert.deepEqual(seenToTell(sessions, undefined), { done: now - hour, told: now - hour });
  assert.deepEqual(seenToTell([session({ id: "done", lastActivityAt: now - 2 * hour })], { done: now - hour }), {}, "an older look");
});

test("projects group a repository's worktrees and folders, by name", () => {
  const rows = [
    { host: "mac", session: session({ id: "site", cwd: "/Users/me/code/site", project: "/Users/me/code/site" }) },
    { host: "mac", session: session({ id: "wt", cwd: "/Users/me/Agentman/Worktrees/agentman/redesign", project: "/Users/me/code/agentman", lastActivityAt: now - 2 * hour }) },
    { host: "mac", session: session({ id: "sub", cwd: "/Users/me/code/agentman/mobile", project: "/Users/me/code/agentman", state: "waiting_input" }) },
    { host: "mac", session: session({ id: "old-daemon", cwd: "/Users/me/notes" }) },
    { host: "mini", session: session({ id: "other-mac", cwd: "/Users/me/code/site", project: "/Users/me/code/site" }) },
  ];
  const groups = projectGroups(rows, (row) => row.host);
  assert.deepEqual(groups.map((group) => [group.name, group.rows.map((row) => row.session.id)]), [
    ["agentman", ["sub", "wt"]],
    ["notes", ["old-daemon"]],
    ["site", ["site"]],
    ["site", ["other-mac"]],
  ]);
  assert.equal(groups[0].needsYou, 1);
  assert.equal(groups[0].folder, "/Users/me/code/agentman");
  assert.equal(projectName("/Users/me"), "~");
  assert.equal(new Set(groups.map((group) => group.colour)).size, 4, "each its own colour while any is free");
});

test("a project's colour is the Mac's hash of its folder", () => {
  // Swift: key.unicodeScalars.reduce(UInt32(0)) { $0 &* 31 &+ $1.value } % 7
  let hash = 0n;
  for (const char of "/Users/me/code/agentman") hash = (hash * 31n + BigInt(char.codePointAt(0)!)) % 2n ** 32n;
  assert.equal(colourIndex("/Users/me/code/agentman"), Number(hash % 7n));
  assert.equal(colourIndex("/Users/me/code/agentman"), colourIndex("/Users/me/code/agentman"));
});

test("when says how long ago in a row's words", () => {
  assert.equal(when(now - 10_000, now), "now");
  assert.equal(when(now - 4 * 60_000, now), "4m");
  assert.equal(when(now - 3 * hour, now), "3h");
  assert.equal(when(now - 20 * hour, now), "Yesterday");
  assert.equal(when(now - 3 * 24 * hour, now), "3 days ago");
  assert.equal(when(now - 9 * 24 * hour, now), "Last week");
});

test("a project goes by the name the user gave it on any app, else its folder's", () => {
  const prefs = { projects: { "/Users/me/code/agentman": { name: "Agentman app" } } };
  assert.equal(projectTitle(prefs, "/Users/me/code/agentman"), "Agentman app");
  assert.equal(projectTitle(prefs, "/Users/me/code/site"), "site");
  assert.equal(projectTitle(null, "/Users/me/code/agentman"), "agentman");
  assert.equal(projectTitle({ projects: { "/Users/me/code/site": {} } }, "/Users/me/code/site"), "site");
});

test("projects are grouped, ordered and named by the user's names", () => {
  const rows = [
    { session: session({ id: "a", cwd: "/Users/me/code/zeta" }) },
    { session: session({ id: "b", cwd: "/Users/me/code/beta" }) },
  ];
  const names: Record<string, string> = { "/Users/me/code/zeta": "Alpha" };
  const groups = projectGroups(rows, () => "", (_row, folder) => names[folder] ?? projectName(folder));
  assert.deepEqual(groups.map((group) => group.name), ["Alpha", "beta"]);
});

test("an agent is archived as on the Mac: by hand until it does something, or after three idle days", () => {
  const idle = session({ id: "a", state: "idle", lastActivityAt: now - hour });
  assert.equal(isArchived(idle, null, now), false);
  assert.equal(isArchived(idle, { archived: { a: now } }, now), true, "archived by hand");
  assert.equal(isArchived({ ...idle, lastActivityAt: now + 1 }, { archived: { a: now } }, now + 2), false, "it did something since");
  const old = session({ id: "b", state: "idle", lastActivityAt: now - ARCHIVE_AFTER - hour });
  assert.equal(isArchived(old, null, now), true, "three idle days");
  assert.equal(isArchived(old, { unarchived: { b: now } }, now), false, "brought back");
  assert.equal(isArchived(session({ id: "c", state: "ended" }), null, now), true);
  assert.equal(isArchived(session({ id: "d", state: "busy", lastActivityAt: 0 }), { archived: { d: now } }, now), false, "working never is");
  assert.equal(isArchived(session({ id: "e", state: "waiting_input" }), { archived: { e: now } }, now), false, "asking never is");
});

test("Today leaves archived agents out, but never one that needs you", () => {
  const rows = [
    { session: session({ id: "done", state: "idle", lastActivityAt: now - 1000 }) },
    { session: session({ id: "asks", state: "waiting_input", lastActivityAt: now - 1000 }) },
  ];
  const parts = todayParts(rows, () => false, now, () => true);
  assert.deepEqual(parts.idle, []);
  assert.deepEqual(parts.needsYou.map((row) => row.session.id), ["asks"]);
});

test("pinned agents come first, in the order pinned", () => {
  const rows = ["a", "b", "c", "d"].map((id) => ({ session: session({ id }) }));
  const prefs = { pinned: ["c", "a"] };
  assert.deepEqual(pinnedFirst(rows, () => prefs).map((row) => row.session.id), ["c", "a", "b", "d"]);
});
