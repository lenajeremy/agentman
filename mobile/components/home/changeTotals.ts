import { useEffect, useState } from "react";

import type { FleetRow } from "./Rows";

/** What a task changed, in all: its files and the lines added and removed. */
export type ChangeTotals = { files: number; added: number; removed: number };

/** Answers kept by row and its last activity: asked once per finished turn,
 *  not each time Today is drawn. */
const known = new Map<string, ChangeTotals>();
const stamp = (row: FleetRow) => `${row.key}\0${row.session.cwd}\0${row.session.lastActivityAt}`;

/**
 * What each finished task changed, for Ready to review's "2 files +18 −6".
 * Asked of each task's Mac when its row shows and again when it next
 * finishes; a task outside a repository, or a Mac that doesn't answer, has
 * none.
 */
export function useChangeTotals(rows: FleetRow[]): (row: FleetRow) => ChangeTotals | undefined {
  const [, redraw] = useState(0);
  const wanted = rows.filter((row) => row.host.store.daemonOnline && !known.has(stamp(row)));
  const key = wanted.map(stamp).join("\n");
  useEffect(() => {
    if (wanted.length === 0) return;
    let current = true;
    for (const row of wanted) {
      void row.host.store
        .workspace(row.session.id, "list_changes")
        .then((result) => {
          const changes = result.changes ?? [];
          known.set(stamp(row), {
            files: changes.length,
            added: changes.reduce((sum, change) => sum + (change.added ?? 0), 0),
            removed: changes.reduce((sum, change) => sum + (change.removed ?? 0), 0),
          });
          if (current) redraw((n) => n + 1);
        })
        .catch(() => {
          // Outside a repository there is nothing to count.
        });
    }
    return () => {
      current = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key]);
  return (row) => known.get(stamp(row));
}
