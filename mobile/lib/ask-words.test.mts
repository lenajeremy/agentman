import assert from "node:assert/strict";
import test from "node:test";

import { actionLabel, alwaysAllows, approvalActions, askHeadline, askShort, commandOf, isApproval } from "./ask-words.ts";
import type { Question } from "./protocol.ts";

const permission: Question = {
  id: "p",
  title: "Bash command",
  prompt: "Do you want to proceed?",
  detail: "npm install expo-crypto@58.0.9\nInstall the new version of expo-crypto",
  options: [
    { key: "1", label: "Yes" },
    { key: "2", label: "Yes, and don't ask again for npm install commands in ~/code/agentman" },
    { key: "3", label: "No" },
  ],
};

const asked: Question = {
  id: "q",
  title: "Export",
  prompt: "Which format should boards export to by default?",
  custom: true,
  closable: true,
  options: [
    { key: "1", label: "PNG, at 2× for sharp screens" },
    { key: "2", label: "PDF, with every page" },
  ],
};

test("a permission prompt reads as what it wants", () => {
  assert.equal(isApproval(permission), true);
  assert.equal(isApproval(asked), false, "an agent's question can be closed");
  assert.equal(askHeadline(permission), "Wants to run a command");
  assert.equal(askHeadline({ ...permission, title: "Edit file" }), "Wants to edit a file");
  assert.equal(askHeadline({ ...permission, title: "Kiro wants to" }), "Needs approval: Kiro wants to");
  assert.equal(askHeadline(asked), "Which format should boards export to by default?");
});

test("what it asks for, in a few words", () => {
  assert.equal(askShort(permission), "wants to run a command");
  assert.equal(askShort({ ...permission, title: "Write" }), "wants to create a file");
  assert.equal(askShort({ ...permission, title: "Kiro wants to" }), "needs approval");
  assert.equal(askShort(asked), "has a question");
  assert.equal(askShort(undefined), "waiting on you");
});

test("a command is set apart from what it's for", () => {
  assert.deepEqual(commandOf(permission), {
    command: "npm install expo-crypto@58.0.9",
    about: "Install the new version of expo-crypto",
  });
  assert.equal(commandOf({ ...permission, title: "Edit file" }), null);
  assert.equal(commandOf(asked), null);
});

test("its buttons: the way on, the next one, the way out", () => {
  const actions = approvalActions(permission);
  assert.equal(actions.primary?.key, "1");
  assert.equal(actions.secondary?.key, "2");
  assert.equal(actions.negative?.key, "3");
  assert.equal(actions.more, false);
  const four = approvalActions({
    ...permission,
    options: [
      { key: "1", label: "Yes" },
      { key: "2", label: "Yes, and always allow access to /tmp/x from this project" },
      { key: "3", label: "Yes, and switch to auto mode · auto mode handles these prompts for you" },
      { key: "4", label: "No" },
    ],
  });
  assert.equal(four.secondary?.key, "2");
  assert.equal(four.more, true, "the third way on is left to the conversation");
});

test("long labels become short buttons; questions keep theirs", () => {
  const [yes, always, no] = permission.options;
  assert.equal(actionLabel(yes, true), "Allow");
  assert.equal(actionLabel(always, true), "Always allow npm");
  assert.equal(alwaysAllows(always), "npm install", "in full where there is room");
  assert.equal(alwaysAllows(yes), null);
  assert.equal(actionLabel(no, true), "Deny");
  assert.equal(actionLabel({ key: "x", label: "Yes, and always allow access to /tmp from this project" }, true), "Always allow here");
  assert.equal(actionLabel(asked.options[0], false), "PNG, at 2× for sharp screens");
});
