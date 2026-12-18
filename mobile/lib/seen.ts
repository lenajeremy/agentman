import AsyncStorage from "@react-native-async-storage/async-storage";
import { useEffect, useSyncExternalStore } from "react";

import { useFleet } from "./fleet";
import type { Prefs, PrefsChange, Session } from "./protocol";
import { hasNews, seenToTell, type Seen } from "./today";

/**
 * What the phone has seen of each agent, as the Mac's SeenAgents keeps it:
 * the activity an agent had when it was last opened here. An agent that has
 * done something since, and is done, is news. Kept on the phone, to the
 * newest 500, and told to its Mac, which keeps what was seen on every app
 * (prefs.seen): an agent looked at on the Mac is no news here.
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

/** What a Mac is told of an agent seen: its prefs, and the way to change
 *  them. */
export type SeenHost = {
  prefs: Prefs | null;
  prefsOutdated: boolean;
  daemonOnline: boolean;
  changePrefs(change: PrefsChange): Promise<Prefs>;
};

/** The agents were looked at as they are now: on this phone, and on the
 *  Mac, for every app of the user's. */
export function markSeen(hostId: string, sessions: Session | Session[], host?: SeenHost) {
  const list = Array.isArray(sessions) ? sessions : [sessions];
  tellMac(list, host);
  for (const session of list) remember(hostId, session);
}

function tellMac(sessions: Session[], host?: SeenHost) {
  if (!host?.prefs || host.prefsOutdated || !host.daemonOnline) return;
  const seen = seenToTell(sessions, host.prefs.seen);
  if (Object.keys(seen).length === 0) return;
  // A Mac too old to keep it says no; this phone still remembers.
  host.changePrefs({ seen }).catch(() => {});
}

function remember(hostId: string, session: Session) {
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
  const fleet = useFleet();
  return {
    seen: current,
    loaded,
    isNews: (hostId, session) => {
      if (!loaded) return false;
      const shared = fleet.hosts.find((host) => host.id === hostId)?.store.prefs?.seen?.[session.id];
      return hasNews(current, seenKey(hostId, session.id), session, shared);
    },
  };
}
