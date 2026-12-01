import AsyncStorage from "@react-native-async-storage/async-storage";
import { useEffect, useSyncExternalStore } from "react";

import type { WorkspaceChange } from "./protocol";

/**
 * Files ticked as looked at in a task's Review, kept on the phone, as the
 * Mac keeps its own: a file stays ticked until it changes again, told by
 * its lines added and removed.
 */
const KEY = "agentman.looked.v1";

let looked: Record<string, string> = {};
let loading: Promise<void> | null = null;
const listeners = new Set<() => void>();

function emit() {
  looked = { ...looked };
  for (const listener of listeners) listener();
}

function load() {
  loading ??= AsyncStorage.getItem(KEY)
    .then((raw) => {
      const stored = raw ? (JSON.parse(raw) as Record<string, string>) : null;
      if (stored && typeof stored === "object") looked = { ...stored, ...looked };
    })
    .catch(() => {})
    .finally(emit);
  return loading;
}

function key(sessionId: string, path: string) {
  return `${sessionId}\u0000${path}`;
}

/** What a change is, for telling whether it changed since it was ticked. */
export function changeStamp(change: WorkspaceChange): string {
  return `${change.status}:${change.added ?? 0}:${change.removed ?? 0}`;
}

export function setLooked(sessionId: string, change: WorkspaceChange, on: boolean) {
  const next = { ...looked };
  if (on) next[key(sessionId, change.path)] = changeStamp(change);
  else delete next[key(sessionId, change.path)];
  // The newest 2,000 are plenty: older ticks are for tasks long done.
  const entries = Object.entries(next);
  looked = entries.length > 2000 ? Object.fromEntries(entries.slice(entries.length - 2000)) : next;
  void AsyncStorage.setItem(KEY, JSON.stringify(looked)).catch(() => {});
  emit();
}

function subscribe(listener: () => void) {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

/** Whether each file of a task was looked at as it is now. */
export function useLooked(sessionId: string): (change: WorkspaceChange) => boolean {
  useEffect(() => {
    void load();
  }, []);
  const current = useSyncExternalStore(subscribe, () => looked);
  return (change) => current[key(sessionId, change.path)] === changeStamp(change);
}
