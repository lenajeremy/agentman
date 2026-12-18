import AsyncStorage from "@react-native-async-storage/async-storage";
import { useEffect, useState } from "react";

import { inTurn } from "../../lib/inTurn";
import type { FleetRow } from "./Rows";

/** What a task changed, in all: its files and the lines added and removed. */
export type ChangeTotals = { files: number; added: number; removed: number };

/** Answers kept by row and its last activity: asked once per finished turn,
 *  not each time Today is drawn. */
const known = new Map<string, ChangeTotals>();
/** Answers to ask for again, shown until the new one comes. */
const stale = new Set<string>();
/** Asked and not answered yet: not asked again meanwhile. */
const asking = new Set<string>();
/** Bumped when what is known changes outside a screen's own asking: kept
 *  answers read back, or forgetChangeTotals. */
let round = 0;
const listeners = new Set<() => void>();
const stamp = (row: FleetRow) => `${row.key}\0${row.session.cwd}\0${row.session.lastActivityAt}`;
const none: ChangeTotals = { files: 0, added: 0, removed: 0 };

// Kept between launches, so Today opens with each finished task where it
// belongs rather than moving it once its Mac answers. Read back, each is
// asked for again: a commit since changes it.
const KEY = "agentman.changeTotals.v1";
const KEPT = 300;
void AsyncStorage.getItem(KEY)
  .then((raw) => {
    const entries: unknown = raw ? JSON.parse(raw) : [];
    if (!Array.isArray(entries)) return;
    for (const entry of entries) {
      if (!Array.isArray(entry) || typeof entry[0] !== "string" || known.has(entry[0])) continue;
      const totals = entry[1] as Partial<ChangeTotals> | null;
      if (!totals || typeof totals.files !== "number") continue;
      known.set(entry[0], { files: totals.files, added: Number(totals.added) || 0, removed: Number(totals.removed) || 0 });
      stale.add(entry[0]);
    }
    changed();
  })
  .catch(() => {});

let saving: ReturnType<typeof setTimeout> | undefined;
function learn(asked: string, totals: ChangeTotals) {
  // Newest last, for what is kept.
  known.delete(asked);
  known.set(asked, totals);
  clearTimeout(saving);
  saving = setTimeout(() => {
    void AsyncStorage.setItem(KEY, JSON.stringify([...known.entries()].slice(-KEPT))).catch(() => {});
  }, 1000);
}

function changed() {
  round += 1;
  for (const listener of listeners) listener();
}

/** Asks again for what each task changed: a commit or a discard, here or
 *  on the Mac, changes what is left without the agent doing anything. What
 *  was counted shows until the new count comes. */
export function forgetChangeTotals() {
  for (const key of known.keys()) stale.add(key);
  changed();
}

/**
 * What each finished task changed, for Ready to review's "2 files +18 −6".
 * Asked of each task's Mac when its row shows and again when it next
 * finishes, or after forgetChangeTotals. A task outside a repository
 * changed none; one whose Mac doesn't answer is not known.
 */
export function useChangeTotals(rows: FleetRow[]): (row: FleetRow) => ChangeTotals | undefined {
  const [, redraw] = useState(0);
  useEffect(() => {
    const listener = () => redraw((n) => n + 1);
    listeners.add(listener);
    return () => {
      listeners.delete(listener);
    };
  }, []);
  const wanted = rows.filter((row) =>
    row.host.store.daemonOnline && !asking.has(stamp(row)) && (!known.has(stamp(row)) || stale.has(stamp(row))));
  const key = `${round}\n${wanted.map(stamp).join("\n")}`;
  useEffect(() => {
    if (wanted.length === 0) return;
    let current = true;
    for (const row of wanted) {
      const asked = stamp(row);
      stale.delete(asked);
      asking.add(asked);
      void inTurn(() => row.host.store.workspace(row.session.id, "list_changes"))
        .then((result) => {
          const changes = result.changes ?? [];
          learn(asked, {
            files: changes.length,
            added: changes.reduce((sum, change) => sum + (change.added ?? 0), 0),
            removed: changes.reduce((sum, change) => sum + (change.removed ?? 0), 0),
          });
          if (current) redraw((n) => n + 1);
        })
        .catch((error: unknown) => {
          // Outside a repository there is nothing to review; a Mac that
          // didn't answer is asked again next time.
          if (error instanceof Error && /not a git/i.test(error.message)) {
            learn(asked, none);
            if (current) redraw((n) => n + 1);
          }
        })
        .finally(() => asking.delete(asked));
    }
    return () => {
      current = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key]);
  return (row) => known.get(stamp(row));
}
