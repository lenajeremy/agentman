import AsyncStorage from "@react-native-async-storage/async-storage";
import { useEffect, useSyncExternalStore } from "react";

import type { Session } from "./protocol";
import { hasNews, type Seen } from "./today";

/**
 * What the phone has seen of each agent, as the Mac's SeenAgents keeps it:
 * the activity an agent had when it was last opened here. An agent that has
 * done something since, and is done, is ready to review. Kept on the phone,
 * and to the newest 500.
 */
const KEY = "agentman.seen.v1";

let state: Seen = { since: Date.now(), seen: {} };
let loaded = false;
let loading: Promise<void> | null = null;
const listeners = new Set<() => void>();

function emit() {
  state = { ...state };
  for (const listener of listeners) listener();
}

function save() {
  void AsyncStorage.setItem(KEY, JSON.stringify(state)).catch(() => {});
}

function load(): Promise<void> {
  if (loading) return loading;
  loading = AsyncStorage.getItem(KEY)
    .then((raw) => {
      const stored = raw ? (JSON.parse(raw) as Partial<Seen>) : null;
      if (stored && typeof stored.since === "number" && stored.seen && typeof stored.seen === "object") {
        state = { since: stored.since, seen: { ...stored.seen, ...state.seen } };
      } else {
        // The first time: what finished before now isn't news.
        save();
      }
    })
    .catch(() => {})
    .finally(() => {
      loaded = true;
      emit();
    });
  return loading;
}

/** An agent's key: its Mac's and its own. */
export function seenKey(hostId: string, sessionId: string): string {
  return `${hostId}:${sessionId}`;
}

/** The agent was looked at as it is now. */
export function markSeen(hostId: string, session: Session) {
  const key = seenKey(hostId, session.id);
  if (state.seen[key] === session.lastActivityAt) return;
  let seen = { ...state.seen, [key]: session.lastActivityAt };
  const entries = Object.entries(seen);
  if (entries.length > 500) {
    seen = Object.fromEntries(entries.sort((a, b) => b[1] - a[1]).slice(0, 400));
  }
  state = { ...state, seen };
  save();
  emit();
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

/** What the phone has seen, and whether it has loaded it: nothing is news
 *  until then, so Ready to review doesn't flash everything at launch. */
export function useSeen(): { seen: Seen; loaded: boolean; isNews(hostId: string, session: Session): boolean } {
  useEffect(() => {
    void load();
  }, []);
  const current = useSyncExternalStore(subscribe, () => state);
  return {
    seen: current,
    loaded,
    isNews: (hostId, session) => loaded && hasNews(current, seenKey(hostId, session.id), session),
  };
}
