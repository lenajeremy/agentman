import type { Prefs, Session } from "./protocol";

/**
 * How Today and Projects sort the agents, kept free of React so it is
 * tested on its own. The rules are the Mac's (TodayView.swift's
 * TodayAgents, ProjectGroups.swift), so the two read the same.
 */

/** Anything carrying a session: the fleet's rows. */
export type WithSession = { session: Session };

/** An agent blocked on the user: asking, or waiting on an answer. */
export function needsAnswer(session: Session): boolean {
  return session.state === "waiting_input" || Boolean(session.question);
}

/** What the phone has seen of each agent: the activity it last saw, by
 *  key, and when it began keeping track (what finished before is no news). */
export type Seen = { since: number; seen: Record<string, number> };

/** Finished something the user hasn't looked at: done for now (not
 *  working, not asking, not ended) and active since they last saw it, here
 *  or, in `shared`, on any of their apps. */
export function hasNews(seen: Seen, key: string, session: Session, shared?: number): boolean {
  if (session.state !== "idle" || needsAnswer(session)) return false;
  return session.lastActivityAt > Math.max(seen.seen[key] ?? seen.since, shared ?? 0);
}

/** What to tell the Mac was seen: agents done for now, each with the
 *  activity it had, past what the Mac keeps already. A working one is left
 *  out: news is only ever what an idle agent did, and it would be told at
 *  every step. */
export function seenToTell(sessions: Session[], kept: Record<string, number> | undefined): Record<string, number> {
  const seen: Record<string, number> = {};
  for (const session of sessions) {
    if (session.state !== "idle" || !session.lastActivityAt) continue;
    if (session.lastActivityAt <= (kept?.[session.id] ?? 0)) continue;
    seen[session.id] = session.lastActivityAt;
  }
  return seen;
}

/** Today's parts: asking, ready to review, working, and the rest, idle:
 *  seen, or done before the phone kept track, until they are archived
 *  (by hand, or after three idle days, as on the Mac). Ended agents are in
 *  none of them. */
export type TodayParts<T> = { needsYou: T[]; ready: T[]; working: T[]; idle: T[] };

export function todayParts<T extends WithSession>(
  rows: T[],
  news: (row: T) => boolean,
  now: number = Date.now(),
  // Without the user's choices, still the three idle days.
  archived: (row: T) => boolean = (row) => isArchived(row.session, null, now),
): TodayParts<T> {
  const parts: TodayParts<T> = { needsYou: [], ready: [], working: [], idle: [] };
  for (const row of rows) {
    const { session } = row;
    if (session.state === "ended") continue;
    if (needsAnswer(session)) parts.needsYou.push(row);
    // Done with: out of Today until it works or asks again.
    else if (archived(row)) continue;
    else if (session.state === "busy") parts.working.push(row);
    else if (news(row)) parts.ready.push(row);
    else parts.idle.push(row);
  }
  const recent = (a: T, b: T) => b.session.lastActivityAt - a.session.lastActivityAt;
  // What has waited longest first; the rest, the latest first.
  parts.needsYou.sort((a, b) => a.session.lastActivityAt - b.session.lastActivityAt);
  parts.ready.sort(recent);
  parts.working.sort(recent);
  parts.idle.sort(recent);
  return parts;
}

/** A project and its agents. */
export type ProjectGroup<T> = {
  /** Unique across Macs: the Mac's id, then the project's folder. */
  key: string;
  name: string;
  /** The project's folder: its main checkout, or the agent's own folder
   *  outside a repository. */
  folder: string;
  rows: T[];
  needsYou: number;
  /** Which of the tile colours it has, as the Mac picks it. */
  colour: number;
};

/** How many colours project tiles have (the Mac's ProjectTile's). */
export const COLOUR_COUNT = 7;

/** A project's own colour, the Mac's hash of its folder, so a project is
 *  the same colour on both. */
export function colourIndex(key: string): number {
  let hash = 0;
  for (const char of key) hash = (Math.imul(hash, 31) + (char.codePointAt(0) ?? 0)) >>> 0;
  return hash % COLOUR_COUNT;
}

/** The folder an agent's project is known by. */
export function projectFolder(session: Session): string {
  return (session.project || session.cwd || "/").replace(/\/+$/, "") || "/";
}

/** An agent idle this long is archived by itself, as on the Mac. */
export const ARCHIVE_AFTER = 3 * 24 * 3_600_000;

/**
 * Archived, as the Mac's sidebar has it: by hand, until the agent works or
 * asks again; or by itself once it has ended or sat idle for three days,
 * unless the user brought it back since it last did anything. An agent
 * working or waiting on the user never is.
 */
export function isArchived(session: Session, prefs: Prefs | null | undefined, now: number = Date.now()): boolean {
  if (session.state === "busy" || needsAnswer(session)) return false;
  const active = session.lastActivityAt || 0;
  const at = prefs?.archived?.[session.id];
  if (at !== undefined) return active <= at;
  const back = prefs?.unarchived?.[session.id];
  if (back !== undefined && active <= back) return false;
  if (session.state === "ended") return true;
  return now - active > ARCHIVE_AFTER;
}

/** Pinned agents first, in the order pinned; the rest as they were. */
export function pinnedFirst<T extends WithSession>(rows: T[], prefs: (row: T) => Prefs | null | undefined): T[] {
  const place = (row: T) => {
    const index = prefs(row)?.pinned?.indexOf(row.session.id) ?? -1;
    return index < 0 ? Number.MAX_SAFE_INTEGER : index;
  };
  return rows.map((row, index) => ({ row, index })).sort((a, b) => place(a.row) - place(b.row) || a.index - b.index).map(({ row }) => row);
}

/** What a project is called: the name the user gave it on any of their
 *  apps, or its folder's. */
export function projectTitle(prefs: Prefs | null | undefined, folder: string): string {
  return prefs?.projects?.[folder]?.name || projectName(folder);
}

/** A folder's name, as the project is called. */
export function projectName(folder: string): string {
  const parts = folder.split("/").filter(Boolean);
  if (parts.length === 0) return "/";
  if (parts.length === 2 && parts[0] === "Users") return "~";
  return parts[parts.length - 1];
}

/** Where an agent sits in its project: asking first, then working, then
 *  what it did last, the latest first. */
function rank(session: Session): number {
  if (needsAnswer(session)) return 0;
  if (session.state === "busy") return 1;
  if (session.state === "ended") return 3;
  return 2;
}

/** A project's agents in that order. */
export function agentOrder(a: Session, b: Session): number {
  return rank(a) - rank(b) || b.lastActivityAt - a.lastActivityAt;
}

/**
 * The agents by project, a project's by rank. Projects come by name, so
 * they stay where they are while their agents change; two of one name are
 * told apart by their folders.
 */
export function projectGroups<T extends WithSession>(
  rows: T[],
  scope: (row: T) => string = () => "",
  title: (row: T, folder: string) => string = (_row, folder) => projectName(folder),
): ProjectGroup<T>[] {
  const groups = new Map<string, ProjectGroup<T>>();
  for (const row of rows) {
    const folder = projectFolder(row.session);
    const key = `${scope(row)}\u0000${folder}`;
    let group = groups.get(key);
    if (!group) {
      group = { key, name: title(row, folder), folder, rows: [], needsYou: 0, colour: 0 };
      groups.set(key, group);
    }
    group.rows.push(row);
    if (needsAnswer(row.session)) group.needsYou += 1;
  }
  for (const group of groups.values()) {
    group.rows.sort((a, b) => agentOrder(a.session, b.session));
  }
  const sorted = [...groups.values()].sort(
    (a, b) => a.name.localeCompare(b.name, undefined, { sensitivity: "base" }) || a.folder.localeCompare(b.folder),
  );
  // Each its colour; one taken already moves a project to the next free
  // one, while any is free.
  const taken = new Set<number>();
  for (const group of sorted) {
    let colour = colourIndex(group.folder);
    if (taken.size < COLOUR_COUNT) {
      while (taken.has(colour)) colour = (colour + 1) % COLOUR_COUNT;
    }
    taken.add(colour);
    group.colour = colour;
  }
  return sorted;
}

/** How long ago, for a row's second line: "now", "4m", "3h", "Yesterday",
 *  "3 days ago", "Last week", then the date. */
export function when(at: number, now: number = Date.now()): string {
  const minutes = Math.floor((now - at) / 60_000);
  if (minutes < 1) return "now";
  if (minutes < 60) return `${minutes}m`;
  const hours = Math.floor(minutes / 60);
  const today = new Date(now);
  today.setHours(0, 0, 0, 0);
  if (at >= today.getTime()) return `${hours}h`;
  const days = Math.ceil((today.getTime() - at) / 86_400_000);
  if (days <= 1) return "Yesterday";
  if (days < 7) return `${days} days ago`;
  if (days < 14) return "Last week";
  return new Date(at).toLocaleDateString(undefined, { day: "numeric", month: "short" });
}
