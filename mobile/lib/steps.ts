import type { Message } from "./protocol";
import type { FeatherName } from "./tool-icon";

/**
 * How the steps panel says a step, kept free of React so it is tested on
 * its own: the verb and what it acted on (set in code type), a line about
 * what came back, how long a run took, and a search's finds by file.
 */

/** "Read package.json" → { verb: "Read", target: "package.json" }; a step
 *  with no target is all verb. */
export function stepTitle(message: Message, cwd = ""): { verb: string; target: string } {
  const tool = message.tool;
  const title = (tool?.title ?? "").trim();
  const summary = (tool?.summary ?? "").trim();
  const match = /^(Read|Searched for|Searched|Ran|Edited|Wrote|Created|Listed|Opened|Looked at|Fetched)\s+(.+)$/.exec(title);
  if (match) {
    const verb = match[1] === "Searched for" ? "Searched" : match[1];
    // A file by its path in the project, as the title gives only its name.
    if (/^(Read|Edited|Wrote|Created|Looked at)$/.test(verb) && summary.startsWith("/") && !summary.includes("\n")) {
      return { verb, target: relative(summary, cwd) };
    }
    return { verb, target: unquote(match[2]) };
  }
  if (title) return { verb: title, target: "" };
  return { verb: tool?.name ?? "Step", target: relative(summary, cwd) };
}

/** A path inside the project as the project names it; others as they are. */
function relative(path: string, cwd: string): string {
  const prefix = cwd ? `${cwd.replace(/\/+$/, "")}/` : "";
  return prefix && path.startsWith(prefix) ? path.slice(prefix.length) : path;
}

function unquote(text: string): string {
  return text.replace(/^[“"'‘](.*)[”"'’]$/, "$1");
}

/** A search's finds by file, from grep's "path:line:text" output. */
export function searchFinds(output: string): { file: string; lines: { n: number; text: string }[] }[] {
  const files = new Map<string, { n: number; text: string }[]>();
  for (const line of output.split("\n")) {
    const match = /^(.+?):(\d+):(.*)$/.exec(line);
    if (!match) continue;
    const list = files.get(match[1]) ?? [];
    list.push({ n: Number(match[2]), text: match[3] });
    files.set(match[1], list);
  }
  return [...files].map(([file, lines]) => ({ file, lines }));
}

/** What came back, in a few words: "48 lines", "Found in 3 files",
 *  "2 matches", "Failed". */
export function stepDetail(message: Message): string {
  const tool = message.tool;
  if (tool?.status === "error") return "Failed";
  if (tool?.status === "running") return "Running…";
  const output = (message.text ?? "").replace(/\s+$/, "");
  if (!output) return "";
  const lines = output.split("\n").length;
  if (/(grep|search|glob|find)/i.test(tool?.name ?? "")) {
    const finds = searchFinds(output);
    if (finds.length > 1) return `Found in ${finds.length} files`;
    const count = finds.length === 1 ? finds[0].lines.length : lines;
    return count === 1 ? "1 match" : `${count} matches`;
  }
  return lines === 1 ? "1 line" : `${lines} lines`;
}

/** How long a run took, from its first step to its last: "14 seconds",
 *  "2 minutes"; "" under a second. */
export function runDuration(calls: readonly Message[]): string {
  if (calls.length < 2) return "";
  const seconds = Math.round((calls[calls.length - 1].ts - calls[0].ts) / 1000);
  if (seconds < 1) return "";
  if (seconds < 90) return seconds === 1 ? "1 second" : `${seconds} seconds`;
  const minutes = Math.round(seconds / 60);
  return `${minutes} minutes`;
}

/** A step's mark, as the board draws them: a page for a file read, a
 *  magnifier for a search, a prompt for a command, a pencil for an edit. */
export function stepIcon(name: string): FeatherName {
  const n = name.toLowerCase();
  if (/(bash|shell|exec|command|terminal)/.test(n)) return "terminal";
  if (/(edit|write|patch|notebook)/.test(n)) return "edit-3";
  if (/(grep|glob|search|find|list|ls)/.test(n)) return "search";
  if (/(web|fetch|http|url|browse)/.test(n)) return "globe";
  if (/(read|view|cat|open)/.test(n)) return "file";
  if (/(task|agent)/.test(n)) return "git-branch";
  return "tool";
}

/** A file's lines as a read gave them, numbered ("   12→text" or
 *  "    12\ttext"; an empty line may come as its number alone, its tab
 *  trimmed), or null when the output isn't numbered lines. */
export function numberedLines(output: string): { n: number; text: string }[] | null {
  const lines = output.split("\n");
  const parsed: { n: number; text: string }[] = [];
  for (const line of lines) {
    const match = /^\s*(\d+)(?:(?:→|\t)(.*))?$/.exec(line);
    if (!match) return null;
    parsed.push({ n: Number(match[1]), text: match[2] ?? "" });
  }
  // A number alone is a line only among lines that are numbered: "42" on
  // its own is a command's answer.
  return parsed.some((line, i) => /^\s*\d+(?:→|\t)/.test(lines[i])) ? parsed : null;
}

/** Whether a step's raw command or path says more than its title does: a
 *  file it read is named there already. */
export function ranSaysMore(message: Message, cwd = ""): boolean {
  const summary = (message.tool?.summary ?? "").trim();
  if (!summary) return false;
  const { target } = stepTitle(message, cwd);
  return summary !== target && relative(summary, cwd) !== target;
}

