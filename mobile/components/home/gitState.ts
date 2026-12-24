import { useCallback, useEffect, useState } from "react";

import { keepPullRequest } from "../../lib/git-actions";
import type { GitState } from "../../lib/protocol";
import type { Store } from "../../lib/store";

/**
 * A task's branch as its Mac reads it: asked when the task opens, again when
 * `again` changes (the agent settling, when commits happen), and after each
 * git action through `read`. Null for a folder git doesn't keep, or while
 * the Mac is away.
 */
export function useGitState(store: Store, sessionId: string, again?: unknown) {
  const [git, setGit] = useState<GitState | null>(null);
  const read = useCallback(async () => {
    if (!sessionId || !store.daemonOnline) return;
    try {
      const reply = await store.ask({ type: "git_status", sessionId }, 15_000);
      const now = reply.git;
      if (reply.type === "git" && now) setGit((before) => keepPullRequest(before, now));
    } catch {
      // A folder git doesn't keep has no branch to show.
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [sessionId, store.daemonOnline]);
  useEffect(() => {
    void read();
  }, [read, again]);
  return { git, setGit, read };
}
