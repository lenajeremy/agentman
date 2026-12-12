import type { FileChange } from "./changes.ts";
import type {
  ChangeCategory,
  ReviewChapter,
  ReviewGuide,
  ReviewLink,
  WorkspaceChange,
} from "./protocol.ts";

export interface QueuedReviewNote {
  id: string;
  path: string;
  startLine: number;
  endLine: number;
  snippet?: string;
  text: string;
}

export interface CategoryCounts {
  files: number;
  added: number;
  removed: number;
}

export interface ReviewBreakdown {
  code: CategoryCounts;
  tests: CategoryCounts;
  generated: CategoryCounts;
  total: CategoryCounts;
}

export type NarrativeSegment =
  | { kind: "text"; text: string }
  | { kind: "link"; text: string; link: ReviewLink; primary: boolean };

const GENERATED_NAMES = new Set([
  "package-lock.json",
  "yarn.lock",
  "pnpm-lock.yaml",
  "go.sum",
  "cargo.lock",
  "podfile.lock",
  "package.resolved",
  "gemfile.lock",
  "poetry.lock",
  "composer.lock",
]);

/** Resolves a change's category, falling back to deterministic path rules for older daemons. */
export function resolveChangeCategory(change: WorkspaceChange): ChangeCategory {
  if (
    change.category === "code" ||
    change.category === "tests" ||
    change.category === "generated"
  ) {
    return change.category;
  }
  const lower = change.path.toLowerCase();
  const slash = lower.lastIndexOf("/");
  const base = slash >= 0 ? lower.slice(slash + 1) : lower;

  if (
    GENERATED_NAMES.has(base) ||
    base.endsWith(".pb.go") ||
    base.endsWith(".gen.go") ||
    base.endsWith(".generated.ts") ||
    base.endsWith(".generated.swift") ||
    base.endsWith(".min.js") ||
    base.endsWith(".min.css") ||
    base.endsWith(".snap") ||
    lower.includes("/generated/") ||
    lower.includes("/__snapshots__/") ||
    lower.includes("/fixtures/") ||
    lower.includes(".xcassets/") ||
    lower.endsWith(".xcodeproj/project.pbxproj")
  ) {
    return "generated";
  }

  if (
    base.endsWith("_test.go") ||
    base.endsWith("tests.swift") ||
    base.endsWith("test.swift") ||
    /\.(test|spec)\.[cm]?[jt]sx?$/.test(base) ||
    lower.includes("/__tests__/") ||
    lower.includes("/tests/") ||
    lower.includes("/agentmantests/")
  ) {
    return "tests";
  }

  return "code";
}

/** Splits a file path into filename and short directory context. */
export function splitChangePath(path: string): { name: string; dir: string; shortDir: string } {
  const slash = path.lastIndexOf("/");
  if (slash < 0) return { name: path, dir: "", shortDir: "" };
  const name = path.slice(slash + 1);
  const dir = path.slice(0, slash + 1);
  const parts = path.slice(0, slash).split("/").filter(Boolean);
  const shortDir = parts[parts.length - 1] ?? "";
  return { name, dir, shortDir };
}

/** Computes file counts and +/- line totals per category and overall. */
export function computeReviewBreakdown(changes: WorkspaceChange[]): ReviewBreakdown {
  const breakdown: ReviewBreakdown = {
    code: { files: 0, added: 0, removed: 0 },
    tests: { files: 0, added: 0, removed: 0 },
    generated: { files: 0, added: 0, removed: 0 },
    total: { files: 0, added: 0, removed: 0 },
  };
  for (const change of changes) {
    const cat = resolveChangeCategory(change);
    const added = change.added ?? 0;
    const removed = change.removed ?? 0;
    breakdown[cat].files += 1;
    breakdown[cat].added += added;
    breakdown[cat].removed += removed;
    breakdown.total.files += 1;
    breakdown.total.added += added;
    breakdown.total.removed += removed;
  }
  return breakdown;
}

/** Meaningful (Code-only with ≈) counts by default when non-code files exist, or exact totals. */
export function headerDisplayCounts(
  changes: WorkspaceChange[],
  showTotalCounts = false,
): { added: number; removed: number; approximate: boolean } {
  const breakdown = computeReviewBreakdown(changes);
  if (!showTotalCounts && breakdown.code.files > 0 && breakdown.code.files < breakdown.total.files) {
    return { added: breakdown.code.added, removed: breakdown.code.removed, approximate: true };
  }
  return { added: breakdown.total.added, removed: breakdown.total.removed, approximate: false };
}

/** Filters changes shown in Guide view based on Tests and Generated toggles. */
export function visibleGuideChanges(
  changes: WorkspaceChange[],
  showTests: boolean,
  showGenerated: boolean,
): WorkspaceChange[] {
  const breakdown = computeReviewBreakdown(changes);
  if (breakdown.code.files === 0) return changes;
  return changes.filter((change) => {
    const cat = resolveChangeCategory(change);
    if (cat === "code") return true;
    if (cat === "tests") return showTests;
    return showGenerated;
  });
}

/** Counts how many non-code files are currently hidden from Guide view. */
export function hiddenCategoryFileCount(
  changes: WorkspaceChange[],
  showTests: boolean,
  showGenerated: boolean,
): number {
  const breakdown = computeReviewBreakdown(changes);
  if (breakdown.code.files === 0) return 0;
  return (
    (showTests ? 0 : breakdown.tests.files) +
    (showGenerated ? 0 : breakdown.generated.files)
  );
}

/** Groups changes into Code / Tests / Generated for the Raw Diff tab, with optional query filter. */
export function groupChangesByCategory(
  changes: WorkspaceChange[],
  query = "",
): {
  code: WorkspaceChange[];
  tests: WorkspaceChange[];
  generated: WorkspaceChange[];
} {
  const needle = query.trim().toLowerCase();
  const code: WorkspaceChange[] = [];
  const tests: WorkspaceChange[] = [];
  const generated: WorkspaceChange[] = [];
  for (const change of changes) {
    if (needle && !change.path.toLowerCase().includes(needle)) continue;
    const cat = resolveChangeCategory(change);
    if (cat === "tests") tests.push(change);
    else if (cat === "generated") generated.push(change);
    else code.push(change);
  }
  return { code, tests, generated };
}

/** Lightweight fingerprint of a change list so guide fetches only fire when changes shift. */
export function changeListSignature(
  cwd: string | undefined,
  scope: "uncommitted" | "branch",
  changes: WorkspaceChange[],
): string {
  const parts = changes.map((c) => `${c.path}|${c.status}|${c.added ?? 0}|${c.removed ?? 0}`);
  return `${cwd ?? ""}#${scope}#${parts.join(";")}`;
}

/**
 * Splits a chapter's narrative summary into plain text and underlined link spans
 * for every matching ReviewLink phrase without overlapping matches.
 */
export function splitNarrativeLinks(
  summary: string,
  links?: ReviewLink[],
): NarrativeSegment[] {
  if (!summary) return [];
  if (!links || links.length === 0) return [{ kind: "text", text: summary }];

  const lowerSummary = summary.toLowerCase();
  type Match = { start: number; end: number; link: ReviewLink; order: number };
  const matches: Match[] = [];

  links.forEach((link, order) => {
    const phrase = link.text.trim();
    if (!phrase) return;
    let idx = summary.indexOf(phrase);
    if (idx < 0) idx = lowerSummary.indexOf(phrase.toLowerCase());
    if (idx < 0) return;
    const end = idx + phrase.length;
    const overlaps = matches.some((m) => idx < m.end && end > m.start);
    if (!overlaps) {
      matches.push({ start: idx, end, link, order });
    }
  });

  if (matches.length === 0) return [{ kind: "text", text: summary }];
  matches.sort((a, b) => a.start - b.start);

  const segments: NarrativeSegment[] = [];
  let cursor = 0;
  matches.forEach((m, index) => {
    if (m.start > cursor) {
      segments.push({ kind: "text", text: summary.slice(cursor, m.start) });
    }
    segments.push({
      kind: "link",
      text: summary.slice(m.start, m.end),
      link: m.link,
      primary: index === 0,
    });
    cursor = m.end;
  });
  if (cursor < summary.length) {
    segments.push({ kind: "text", text: summary.slice(cursor) });
  }
  return segments;
}

/** Builds a clean deterministic guide locally when the daemon is older or fallback is needed. */
export function localFallbackGuide(
  changes: WorkspaceChange[],
  scope: "uncommitted" | "branch",
  baseBranch?: string,
  note?: string,
): ReviewGuide {
  const breakdown = computeReviewBreakdown(changes);
  const code = changes.filter((c) => resolveChangeCategory(c) === "code");
  const primary = code.length > 0 ? code : changes;

  const grouped = new Map<string, WorkspaceChange[]>();
  for (const ch of primary) {
    const slash = ch.path.lastIndexOf("/");
    const dir = slash >= 0 ? ch.path.slice(0, slash) : "";
    const key = dir || "Root files";
    const bucket = grouped.get(key);
    if (bucket) bucket.push(ch);
    else grouped.set(key, [ch]);
  }

  const dirs = [...grouped.keys()].sort((a, b) => a.localeCompare(b));
  const chapters: ReviewChapter[] = dirs.map((dir, index) => {
    const items = grouped.get(dir) ?? [];
    const names = items.map((item) => splitChangePath(item.path).name);
    let summary: string;
    if (names.length === 1) {
      summary = `Updates ${names[0]} (+${items[0].added ?? 0} −${items[0].removed ?? 0}).`;
    } else if (names.length === 2) {
      summary = `Updates ${names[0]} and ${names[1]}.`;
    } else {
      summary = `Updates ${names[0]}, ${names[1]}, and ${names.length - 2} more files.`;
    }
    const links: ReviewLink[] = items.slice(0, 2).map((item) => ({
      text: splitChangePath(item.path).name,
      path: item.path,
      startLine: 1,
    }));
    return {
      id: `ch-${index + 1}`,
      index: index + 1,
      role: index === 0 ? "core" : "consequence",
      title: dir === "Root files" ? "Root files" : `Changes in ${dir}`,
      summary,
      links,
      files: items.map((i) => i.path),
    };
  });

  const headline =
    code.length === 1
      ? `Changes to ${splitChangePath(code[0].path).name}`
      : code.length > 1
        ? `Changes across ${code.length} code files`
        : changes.length === 1
          ? `Changes to ${splitChangePath(changes[0].path).name}`
          : `Changes across ${changes.length} files`;

  return {
    headline,
    chapters,
    scope,
    baseBranch,
    diffHash: "",
    generatedAt: Date.now(),
    source: "fallback",
    note,
    codeFiles: breakdown.code.files,
    testFiles: breakdown.tests.files,
    generatedFiles: breakdown.generated.files,
    codeAdded: breakdown.code.added,
    codeRemoved: breakdown.code.removed,
    testAdded: breakdown.tests.added,
    testRemoved: breakdown.tests.removed,
    genAdded: breakdown.generated.added,
    genRemoved: breakdown.generated.removed,
  };
}

/** Formats a compact location badge: "handoff.go :94–96" or "handoff.go". */
export function formatLocationPill(path: string, startLine?: number, endLine?: number): string {
  const name = splitChangePath(path).name;
  if (!startLine || startLine <= 0) return name;
  if (endLine && endLine > startLine) return `${name} :${startLine}–${endLine}`;
  return `${name} :${startLine}`;
}

/** Formats a single file/line reference for an agent prompt. */
export function formatPromptLocation(path: string, startLine?: number, endLine?: number): string {
  if (!startLine || startLine <= 0) return path;
  if (endLine && endLine > startLine) return `${path}:${startLine}-${endLine}`;
  return `${path}:${startLine}`;
}

/** Formats one or more queued review notes into a single clear prompt for the agent. */
export function composeReviewNotesPrompt(notes: QueuedReviewNote[]): string {
  if (notes.length === 0) return "";
  if (notes.length === 1) {
    const note = notes[0];
    return `Regarding \`${formatPromptLocation(note.path, note.startLine, note.endLine)}\`:\n${note.text.trim()}`;
  }
  const lines = ["Please address these review notes:"];
  notes.forEach((note, index) => {
    lines.push(
      `${index + 1}. \`${formatPromptLocation(note.path, note.startLine, note.endLine)}\`: ${note.text.trim()}`,
    );
  });
  return lines.join("\n");
}

/** Formats an inline ask or quoted chat message with its file/line anchor. */
export function composeQuotedMessage(
  quote: { path: string; startLine?: number; endLine?: number; snippet?: string },
  text: string,
): string {
  const loc = formatPromptLocation(quote.path, quote.startLine, quote.endLine);
  const body = text.trim();
  if (!body) return `Regarding \`${loc}\`:`;
  return `Regarding \`${loc}\`:\n${body}`;
}

/**
 * Extracts a leading `Regarding \`path:lines\`:` anchor from a user message so
 * chat bubbles render the compact orange pill from Mobile 10.
 */
export function parseQuotedMessage(
  text: string,
): { path: string; startLine?: number; endLine?: number; body: string } | null {
  const match = /^Regarding `([^`\n]+)`:\s*\n?([\s\S]*)$/.exec(text.trim());
  if (!match) return null;
  const rawLoc = match[1].trim();
  const body = match[2].trim();
  const lineMatch = /^(.*):(\d+)(?:[-–](\d+))?$/.exec(rawLoc);
  if (lineMatch && lineMatch[1]) {
    return {
      path: lineMatch[1],
      startLine: Number(lineMatch[2]),
      endLine: lineMatch[3] ? Number(lineMatch[3]) : undefined,
      body,
    };
  }
  return { path: rawLoc, body };
}

/** Finds the hunk index that covers (or lies closest to) a target line range. */
export function findHunkIndexForLine(
  changes: FileChange[],
  startLine?: number,
  endLine?: number,
): number {
  if (!startLine || startLine <= 0 || changes.length === 0) return -1;
  const targetEnd = endLine && endLine >= startLine ? endLine : startLine;
  // Exact overlap first.
  for (let i = 0; i < changes.length; i += 1) {
    const ch = changes[i];
    const hunkEnd = ch.newStart + Math.max(ch.newCount - 1, 0);
    if (startLine <= hunkEnd && targetEnd >= ch.newStart) {
      return i;
    }
  }
  // Nearest hunk within 25 lines.
  let best = -1;
  let bestDist = 26;
  for (let i = 0; i < changes.length; i += 1) {
    const ch = changes[i];
    const hunkEnd = ch.newStart + Math.max(ch.newCount - 1, 0);
    const dist = startLine < ch.newStart ? ch.newStart - startLine : startLine - hunkEnd;
    if (dist < bestDist) {
      bestDist = dist;
      best = i;
    }
  }
  return best;
}

/** Maps a daemon harness ID to the AgentIcon key in agentMarks.ts. */
export function harnessIconKind(id: string): string {
  if (id === "agy") return "antigravity";
  return id;
}

/** Human-readable label for a selected or active Agentman harness. */
export function harnessLabel(
  subscription: string | undefined,
  activeSubscription: string | undefined,
  subscriptions?: { id: string; name: string; available: boolean }[],
): string {
  const resolveName = (id: string): string => {
    const found = subscriptions?.find((s) => s.id === id);
    if (found) return found.name;
    switch (id) {
      case "claude":
        return "Claude Code";
      case "codex":
        return "Codex";
      case "agy":
        return "Antigravity";
      case "opencode":
        return "OpenCode";
      case "kiro":
        return "Kiro";
      case "cursor-cli":
        return "Cursor";
      case "gemini":
        return "Gemini CLI";
      default:
        return id;
    }
  };
  if (subscription === "api_key") return "API key";
  if (subscription) return resolveName(subscription);
  if (activeSubscription) return resolveName(activeSubscription);
  return "Automatic";
}
