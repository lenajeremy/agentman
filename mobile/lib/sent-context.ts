/**
 * Context the Mac sends with a message, taken back out so the bubble shows
 * only what was typed, as the Mac app does (SentMessage.swift):
 *
 * - A thread carried on by another agent, a side chat or a fork starts with
 *   the conversation so far, wrapped in <agentman-handoff from to mode>.
 * - An @thread, @project or #PR mention ends with what it refers to, in a
 *   <referenced_context> block.
 *
 * Each becomes a chip naming it. Anything else stays words.
 */

import { agentLabel } from "./theme.ts";

const HANDOFF_OPEN = "<agentman-handoff";
const HANDOFF_CLOSE = "</agentman-handoff>";
const REFERENCES_OPEN = "<referenced_context>\nAttached context from Agentman mentions:";
const REFERENCES_CLOSE = "</referenced_context>";
/** What the Mac asks for itself when a hand-over comes with no words of the
 *  person's (context_handoff.go): not theirs, so not shown as theirs. */
const STAND_INS = new Set([
  "Acknowledge briefly that you have the parent context and are ready for a quick side question.",
  "Context has been carried over to this forked thread. Briefly summarize where things stand and wait for my next instruction.",
  "Briefly acknowledge the handoff and where things stand, then wait for my next instruction.",
]);
const BLOCK = /<(thread|project|pull_request)\s+([^>]+)>\n([\s\S]*?)\n<\/\1>/g;
const ATTRIBUTE = /([a-z_]+)="([^"]*)"/g;

/** The conversation a message was handed with. */
export interface HandedContext {
  /** The agent it came from, and the one it went to. */
  from: string;
  to: string;
  /** "full" for a switch, "side" or "fork". */
  mode: string;
}

/** Something an @ or # mention brought along. */
export interface SentReference {
  kind: "thread" | "project" | "pr";
  title: string;
}

export interface SentContext {
  handoff: HandedContext | null;
  references: SentReference[];
  /** What was typed, pictures' paths included. */
  text: string;
}

function attributes(raw: string): Record<string, string> {
  const found: Record<string, string> = {};
  for (const match of raw.matchAll(ATTRIBUTE)) found[match[1]] = match[2];
  return found;
}

function references(raw: string): SentReference[] {
  const out: SentReference[] = [];
  for (const match of raw.matchAll(BLOCK)) {
    const attrs = attributes(match[2]);
    if (match[1] === "thread") out.push({ kind: "thread", title: attrs.name || "Thread" });
    else if (match[1] === "project") out.push({ kind: "project", title: attrs.name || "Project" });
    else {
      const number = attrs.number ? `#${attrs.number}` : "Pull request";
      out.push({ kind: "pr", title: attrs.title ? `${number} ${attrs.title}` : number });
    }
  }
  return out;
}

export function splitSentContext(message: string): SentContext {
  let text = message.trim();
  let handoff: HandedContext | null = null;
  if (text.startsWith(HANDOFF_OPEN)) {
    const openEnd = text.indexOf(">");
    const attrs = attributes(openEnd >= 0 ? text.slice(HANDOFF_OPEN.length, openEnd) : "");
    handoff = { from: attrs.from ?? "", to: attrs.to ?? "", mode: attrs.mode ?? "full" };
    const close = text.indexOf(HANDOFF_CLOSE);
    // Cut short (a pane's preview of it): none of it is words.
    text = close >= 0 ? text.slice(close + HANDOFF_CLOSE.length).trim() : "";
    if (STAND_INS.has(text)) text = "";
  }
  let found: SentReference[] = [];
  const start = text.lastIndexOf(REFERENCES_OPEN);
  if (start >= 0) {
    const tail = text.slice(start + REFERENCES_OPEN.length);
    const close = tail.lastIndexOf(REFERENCES_CLOSE);
    // Only at the very end: a message that quotes one keeps it.
    if (close < 0 || tail.slice(close + REFERENCES_CLOSE.length).trim() === "") {
      found = references(close >= 0 ? tail.slice(0, close) : tail);
      text = text.slice(0, start).trim();
    }
  }
  return { handoff, references: found, text: handoff || found.length > 0 ? text : message };
}

/** The chip for handed-over context: where it came from. */
export function handedLabel(handoff: HandedContext): string {
  const from = handoff.from ? agentLabel(handoff.from).name : "";
  if (handoff.mode === "fork") return from ? `Forked from ${from}` : "Forked thread";
  if (handoff.mode === "side") return "Context from the thread";
  return from ? `Context from ${from}` : "Context carried over";
}
