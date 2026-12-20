import assert from "node:assert/strict";
import { test } from "node:test";

import { canCreatePR, pullRequestURL } from "./git-actions.ts";

const pushed = {
  sessionId: "s", branch: "rate-limits", defaultBranch: "main", upstream: "origin/rate-limits",
  ahead: 0, behind: 0, aheadOfDefault: 3, changes: 0,
};

test("a pushed branch with work main lacks is ready for a pull request", () => {
  assert.equal(canCreatePR(pushed), true);
});

test("not before everything is committed and pushed, nor behind", () => {
  assert.equal(canCreatePR({ ...pushed, changes: 2 }), false);
  assert.equal(canCreatePR({ ...pushed, ahead: 1 }), false);
  assert.equal(canCreatePR({ ...pushed, behind: 1 }), false);
});

test("not from the default branch, nor with nothing new, nor with no remote", () => {
  assert.equal(canCreatePR({ ...pushed, branch: "main" }), false);
  assert.equal(canCreatePR({ ...pushed, aheadOfDefault: 0 }), false);
  assert.equal(canCreatePR({ ...pushed, upstream: undefined }), false);
  assert.equal(canCreatePR({ ...pushed, upstream: undefined, remote: "origin" }), true);
  // A Mac too old to say how far ahead of the default branch it is.
  assert.equal(canCreatePR({ ...pushed, aheadOfDefault: undefined }), false);
});

test("only a web page is opened", () => {
  assert.equal(pullRequestURL({ ...pushed, done: "pr_created", url: "https://github.com/o/r/pull/7" }), "https://github.com/o/r/pull/7");
  assert.equal(pullRequestURL({ ...pushed, done: "pr_created", url: "javascript:alert(1)" }), null);
  assert.equal(pullRequestURL({ ...pushed, done: "pushed", url: "https://github.com/o/r/pull/7" }), null);
});
