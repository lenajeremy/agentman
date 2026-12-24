/**
 * `#` and a pull request's number or words in a message box: the
 * repository's pull requests that match, to name one as `#12`, as on the
 * Mac. A picked one goes out as `PR #12 ("Its title")`, with a reference
 * the Mac turns into the PR's details for the agent to read.
 */

import type { DaemonEvent, MentionRef, PullRequest, Request } from "./protocol.ts";

type Ask = (request: Request, timeoutMs?: number) => Promise<DaemonEvent>;

/** The `#word` being typed at the caret: where it starts, and what follows
 *  the `#`. */
export interface PRMentionAt {
  start: number;
  end: number;
  query: string;
}

/**
 * The `#` mention the caret is at the end of, if it is: a word that starts
 * with `#`, at the start of the box or after a space, with no other `#` in
 * it (so a Markdown `##` heading isn't one).
 */
export function prMentionAt(text: string, caret: number): PRMentionAt | null {
  if (caret < 0 || caret > text.length) return null;
  if (caret < text.length && !/\s/.test(text[caret])) return null;
  let start = caret;
  while (start > 0 && !/\s/.test(text[start - 1])) start -= 1;
  const word = text.slice(start, caret);
  if (!word.startsWith("#") || word.slice(1).includes("#")) return null;
  return { start, end: caret, query: word.slice(1) };
}

/** The box with the picked pull request's number in place of the `#word`,
 *  and where the caret goes: after the space that ends it. */
export function withPRMention(text: string, at: PRMentionAt, pr: PullRequest): { text: string; caret: number } {
  const inserted = `#${pr.number} `;
  const rest = text.slice(at.end).replace(/^ /, "");
  return { text: text.slice(0, at.start) + inserted + rest, caret: at.start + inserted.length };
}

/**
 * The message as it is sent: each `#12` that names a picked pull request
 * becomes `PR #12 ("Its title")`, and each such PR a reference, once. A
 * `#12` that wasn't picked is left as typed.
 */
export function expandPRMentions(
  text: string,
  picked: ReadonlyMap<number, PullRequest>,
): { text: string; references: MentionRef[] } {
  if (picked.size === 0 || !text.includes("#")) return { text, references: [] };
  const references: MentionRef[] = [];
  const seen = new Set<number>();
  const out = text.replace(/(^|\s)#(\d+)\b/g, (whole, before: string, digits: string) => {
    const pr = picked.get(Number(digits));
    if (!pr) return whole;
    if (!seen.has(pr.number)) {
      seen.add(pr.number);
      references.push({
        kind: "pr",
        number: pr.number,
        ...(pr.title ? { name: pr.title } : {}),
        ...(pr.branch ? { branch: pr.branch } : {}),
        ...(pr.url ? { url: pr.url } : {}),
      });
    }
    return `${before}${pr.title ? `PR #${pr.number} ("${pr.title}")` : `PR #${pr.number}`}`;
  });
  return { text: out, references };
}

/** Where a pull request stands, in a word: Open, Draft, Merged or Closed. */
export function prStateLabel(pr: PullRequest): string {
  const state = pr.state.toUpperCase();
  if (state === "MERGED") return "Merged";
  if (state === "CLOSED") return "Closed";
  return pr.draft ? "Draft" : "Open";
}

/** The repository's pull requests matching what follows the `#`, best
 *  first; none when the Mac can't list them (no GitHub CLI, or not a
 *  GitHub repository). */
export async function findPRs(ask: Ask, sessionId: string, query: string): Promise<PullRequest[]> {
  const reply = await ask({ type: "list_prs", sessionId, text: query });
  return reply.prs ?? [];
}
