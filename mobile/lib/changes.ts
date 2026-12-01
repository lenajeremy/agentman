import { type DiffRow, parseDiff } from "./diff.ts";

/**
 * A file's changes as the board's "A file's changes" reads them, the Mac's
 * ReviewChange: each of the diff's hunks a change, with the lines around
 * it, kept free of React so it is tested on its own.
 */
export interface FileChange {
  /** Where its lines start, in the file as it was and as it is. */
  oldStart: number;
  newStart: number;
  newCount: number;
  rows: DiffRow[];
  added: number;
  removed: number;
}

export function fileChanges(diff: string): FileChange[] {
  const changes: FileChange[] = [];
  let current: FileChange | null = null;
  const header = /^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@/;
  for (const row of parseDiff(diff)) {
    const hunk = row.kind === "hunk" ? header.exec(row.text) : null;
    if (hunk) {
      current = {
        oldStart: Number(hunk[1]),
        newStart: Number(hunk[3]),
        newCount: hunk[4] === undefined ? 1 : Number(hunk[4]),
        rows: [],
        added: 0,
        removed: 0,
      };
      changes.push(current);
    } else if (current && (row.kind === "add" || row.kind === "remove" || row.kind === "context")) {
      current.rows.push(row);
      if (row.kind === "add") current.added += 1;
      if (row.kind === "remove") current.removed += 1;
    }
  }
  return changes;
}

/** What the undo sends: the lines the change made, and those it replaced. */
export function undoOf(change: FileChange): { newStart: number; newLines: string[]; oldLines: string[] } {
  return {
    newStart: change.newStart,
    newLines: change.rows.filter((row) => row.kind !== "remove").map((row) => row.text),
    oldLines: change.rows.filter((row) => row.kind !== "add").map((row) => row.text),
  };
}

/** The lines it changed, as the file has them now: "41–47", "16"; the
 *  lines it removed when it added none. */
export function changeSpan(change: FileChange): string {
  const added = change.rows.filter((row) => row.kind === "add").map((row) => row.newNumber ?? 0);
  const lines = added.length > 0 ? added : change.rows.filter((row) => row.kind === "remove").map((row) => row.oldNumber ?? 0);
  if (lines.length === 0) return String(change.newStart);
  const first = Math.min(...lines);
  const last = Math.max(...lines);
  return first === last ? String(first) : `${first}–${last}`;
}

/** The unchanged lines before each change, by the file as it is now, and
 *  after the last, given how many lines it has (null when not known). */
export function changeGaps(changes: FileChange[], total: number | null): { before: number[]; after: number } {
  let shown = 0;
  const before = changes.map((change) => {
    const gap = Math.max(0, change.newStart - 1 - shown);
    shown = change.newStart - 1 + change.newCount;
    return gap;
  });
  return { before, after: total === null ? 0 : Math.max(0, total - shown) };
}

/** A diff's numbered lines in one column: a removed line by its old number,
 *  any other by its new one. */
export function lineNumber(row: DiffRow): number | undefined {
  return row.kind === "remove" ? row.oldNumber : row.newNumber;
}
