import assert from "node:assert/strict";
import test from "node:test";

import { decodePrefs } from "./protocol.ts";
import { currentSpace, entering, inSpace, quietIn, spaceChoices, spaceLabel, spaceOf } from "./spaces.ts";

const work = decodePrefs({
  spaces: [{ id: "space-a1", name: "Work", icon: "💼" }, { id: "space-a2", name: "Personal" }],
  space: "space-a1",
  projects: { "/code/site": { space: "space-a1" }, "/code/blog": { space: "space-a2" }, "/code/new": {} },
})!;
const other = decodePrefs({
  spaces: [{ id: "space-b1", name: "work" }, { id: "space-b2", name: "Clients", icon: "🏢" }],
  space: "space-b2",
  projects: { "/srv/api": { space: "space-b1" } },
})!;

test("the Mac's spaces are read, and what isn't one is left out", () => {
  const prefs = decodePrefs({
    spaces: [{ id: "space-a1", name: " Work ", icon: "💼" }, { id: "bad id!", name: "X" }, { id: "space-a3", name: "  " }],
    space: "space-gone",
    notifyAllSpaces: true,
    projects: { "/code/site": { space: "space-a1" }, "/code/odd": { space: 7 } },
  })!;
  assert.deepEqual(prefs.spaces, [{ id: "space-a1", name: "Work", icon: "💼" }]);
  // In a space that is gone: every space.
  assert.equal(prefs.space, "");
  assert.equal(prefs.notifyAllSpaces, true);
  assert.equal(prefs.projects?.["/code/site"]?.space, "space-a1");
  assert.equal(prefs.projects?.["/code/odd"]?.space, undefined);
  // From a Mac that predates spaces: none.
  assert.deepEqual(decodePrefs({ projects: {} })!.spaces, []);
});

test("a project shows in its own space, and every project in every space", () => {
  assert.equal(spaceOf(work, "/code/site"), "Work");
  assert.equal(spaceOf(work, "/code/new"), "");
  assert.ok(inSpace(work, "/code/site", "Work"));
  assert.ok(inSpace(work, "/code/site", "work"));
  assert.ok(!inSpace(work, "/code/blog", "Work"));
  assert.ok(!inSpace(work, "/code/new", "Work"));
  for (const project of ["/code/site", "/code/blog", "/code/new"]) assert.ok(inSpace(work, project, ""));
  assert.ok(inSpace(null, "/code/site", ""));
  assert.ok(!inSpace(null, "/code/site", "Work"));
});

test("spaces of the same name on two Macs are one, and each Mac is told its own", () => {
  const macs = [{ id: "a", prefs: work }, { id: "b", prefs: other }];
  const choices = spaceChoices(macs);
  assert.deepEqual(choices.map(({ name }) => name), ["Work", "Personal", "Clients"]);
  assert.deepEqual(choices[0].ids, { a: "space-a1", b: "space-b1" });
  assert.equal(choices[2].icon, "🏢");
  assert.deepEqual(entering(choices, ["a", "b"], "Work"), { a: "space-a1", b: "space-b1" });
  // A Mac without one so called shows every space.
  assert.deepEqual(entering(choices, ["a", "b"], "Clients"), { a: "", b: "space-b2" });
  assert.deepEqual(entering(choices, ["a", "b"], ""), { a: "", b: "" });
  // The active Mac's space is the one the user is in.
  assert.equal(currentSpace(macs, "a"), "Work");
  assert.equal(currentSpace(macs, "b"), "Clients");
  assert.equal(currentSpace([{ id: "c", prefs: decodePrefs({}) }, ...macs], "c"), "Work");
  // A Mac without the space shows every space; the user is still in it.
  assert.equal(currentSpace([{ id: "a", prefs: { ...work, space: "" } }, { id: "b", prefs: other }], "a"), "Clients");
  assert.equal(currentSpace([{ id: "a", prefs: { ...work, space: "" } }], "a"), "");
  assert.equal(currentSpace([], null), "");
});

test("agents outside the space keep quiet, unless every space is asked for", () => {
  assert.ok(quietIn(work, "/code/blog"));
  assert.ok(quietIn(work, "/code/new"));
  assert.ok(!quietIn(work, "/code/site"));
  assert.ok(!quietIn({ ...work, notifyAllSpaces: true }, "/code/blog"));
  assert.ok(!quietIn({ ...work, space: "" }, "/code/blog"));
  assert.ok(!quietIn(null, "/code/blog"));
});

test("a space is said with its emoji first", () => {
  assert.equal(spaceLabel({ name: "Work", icon: "💼" }), "💼  Work");
  assert.equal(spaceLabel({ name: "Personal" }), "Personal");
});
