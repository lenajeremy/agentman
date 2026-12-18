import AsyncStorage from "@react-native-async-storage/async-storage";
import { useEffect, useState } from "react";

import type { Message } from "../../lib/protocol";
import { inTurn } from "../../lib/inTurn";
import { lastSaid, oneLine } from "../../lib/said";
import type { FleetRow } from "./Rows";

/** What each agent said last, by row and its last activity: asked once per
 *  finished turn. Null when it said nothing. */
const known = new Map<string, string | null>();
/** Asked and not answered yet: not asked again meanwhile. */
const asking = new Set<string>();
const listeners = new Set<() => void>();
const stamp = (row: FleetRow) => `${row.key}\0${row.session.lastActivityAt}`;

// Kept between launches, so Today opens with each line in place.
const KEY = "agentman.lastSaid.v1";
const KEPT = 200;
void AsyncStorage.getItem(KEY)
  .then((raw) => {
    const entries: unknown = raw ? JSON.parse(raw) : [];
    if (!Array.isArray(entries)) return;
    for (const entry of entries) {
      if (!Array.isArray(entry) || typeof entry[0] !== "string" || known.has(entry[0])) continue;
      if (typeof entry[1] === "string" || entry[1] === null) known.set(entry[0], entry[1]);
    }
    for (const listener of listeners) listener();
  })
  .catch(() => {});

let saving: ReturnType<typeof setTimeout> | undefined;
function learn(asked: string, said: string | null) {
  known.delete(asked);
  known.set(asked, said);
  clearTimeout(saving);
  saving = setTimeout(() => {
    void AsyncStorage.setItem(KEY, JSON.stringify([...known.entries()].slice(-KEPT))).catch(() => {});
  }, 1000);
}

/**
 * What each finished agent did, in a line, for its row: Agentman's summary
 * of it when there is one, else the last thing it said, asked of its Mac
 * once each time it finishes. As the Mac's Today has it.
 */
export function useLastSaid(rows: FleetRow[]): (row: FleetRow) => string | undefined {
  const [, redraw] = useState(0);
  useEffect(() => {
    const listener = () => redraw((n) => n + 1);
    listeners.add(listener);
    return () => {
      listeners.delete(listener);
    };
  }, []);
  const wanted = rows.filter((row) => row.host.store.daemonOnline && !known.has(stamp(row)) && !asking.has(stamp(row)));
  const key = wanted.map(stamp).join("\n");
  useEffect(() => {
    if (wanted.length === 0) return;
    let current = true;
    for (const row of wanted) {
      const asked = stamp(row);
      asking.add(asked);
      void inTurn(() => row.host.store.ask({ type: "fetch_messages", sessionId: row.session.id, limit: 12 }))
        .then((event) => {
          const messages: Message[] = event.page?.messages ?? [];
          learn(asked, lastSaid(messages));
          if (current) redraw((n) => n + 1);
        })
        .catch(() => {
          // Asked again next time Today shows it.
        })
        .finally(() => asking.delete(asked));
    }
    return () => {
      current = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [key]);
  return (row) => {
    const brief = row.host.manager.briefs[row.session.id]?.summary?.trim();
    if (brief) return oneLine(brief);
    return known.get(stamp(row)) ?? undefined;
  };
}
