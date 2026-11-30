import assert from "node:assert/strict";
import { test } from "node:test";

import { LOCK_AFTER_MS, nextLockState } from "./app-lock-policy.ts";

const open = { locked: false, awaySince: null };

test("with the lock on, the app opens locked", () => {
  assert.deepEqual(nextLockState(open, { type: "launch" }, true), { locked: true, awaySince: null });
});

test("a moment away doesn't lock it; a while away does", () => {
  const away = nextLockState(open, { type: "background", at: 1_000 }, true);
  assert.equal(nextLockState(away, { type: "active", at: 1_000 + 5_000 }, true).locked, false);
  assert.equal(nextLockState(away, { type: "active", at: 1_000 + LOCK_AFTER_MS }, true).locked, true);
});

test("locked stays locked until unlocked, whatever happens", () => {
  const locked = { locked: true, awaySince: null };
  const away = nextLockState(locked, { type: "background", at: 1 }, true);
  assert.equal(nextLockState(away, { type: "active", at: 2 }, true).locked, true);
});

test("with the lock off, nothing locks", () => {
  assert.equal(nextLockState(open, { type: "launch" }, false).locked, false);
  const away = nextLockState(open, { type: "background", at: 0 }, false);
  assert.equal(nextLockState(away, { type: "active", at: 10 * LOCK_AFTER_MS }, false).locked, false);
});
