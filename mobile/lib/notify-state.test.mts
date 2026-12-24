import assert from "node:assert/strict";
import test from "node:test";

import { notifyState } from "./notify-state.ts";

test("a phone that has not asked yet is offered the question", () => {
  assert.equal(notifyState({ granted: false, status: "undetermined", canAskAgain: true }), "undetermined");
  // Android 13 says "denied" before it has asked anything.
  assert.equal(notifyState({ granted: false, status: "denied", canAskAgain: true }), "undetermined");
});

test("a no that only Settings can change is a no", () => {
  assert.equal(notifyState({ granted: false, status: "denied", canAskAgain: false }), "denied");
  assert.equal(notifyState({ granted: false, status: "denied" }), "denied");
});

test("allowed, and allowed quietly, are both on", () => {
  assert.equal(notifyState({ granted: true, status: "granted", canAskAgain: true }), "granted");
  assert.equal(notifyState({ granted: false, status: "undetermined", canAskAgain: true }, true), "granted");
});
