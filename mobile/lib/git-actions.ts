import type { GitState } from "./protocol.ts";

/**
 * Whether the branch is ready for a pull request, as the Mac decides it
 * (GitActions.swift): pushed, with nothing left to commit or push, nothing
 * of the remote's missing, and work the default branch doesn't have.
 */
export function canCreatePR(git: GitState | null | undefined): boolean {
  if (!git?.branch || git.branch === git.defaultBranch) return false;
  if (git.changes > 0 || git.ahead > 0 || git.behind > 0) return false;
  return (git.aheadOfDefault ?? 0) > 0 && Boolean(git.upstream || git.remote);
}

/**
 * The branch as just read, still with the pull request opened from it here:
 * the Mac says so once, in its answer to opening it. Gone once there is
 * something new to commit or push.
 */
export function keepPullRequest(before: GitState | null, now: GitState): GitState {
  if (before?.done !== "pr_created" || now.done || now.branch !== before.branch) return now;
  if (now.changes > 0 || now.ahead > 0 || (now.aheadOfDefault ?? 0) !== (before.aheadOfDefault ?? 0)) return now;
  return { ...now, done: before.done, url: before.url };
}

/** The pull request a git action opened or found, when it is a web page to
 *  open: nothing else is opened from here. */
export function pullRequestURL(git: GitState | null | undefined): string | null {
  if (git?.done !== "pr_created" || !git.url) return null;
  try {
    const url = new URL(git.url);
    return url.protocol === "https:" ? url.toString() : null;
  } catch {
    return null;
  }
}
