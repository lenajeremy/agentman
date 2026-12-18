import { parseMarkdown, plainText, type Block } from "./markdown.ts";
import type { Message } from "./protocol.ts";

/** The most of a line Today shows of what an agent said. */
const LONGEST = 220;

/** What the agent said last, as one plain line: its last answer, not a
 *  tool's output or a side task's. None when it has said nothing yet. */
export function lastSaid(messages: Message[]): string | null {
  for (let index = messages.length - 1; index >= 0; index -= 1) {
    const message = messages[index];
    if (message.role !== "assistant" || message.isSidechain || !message.text?.trim()) continue;
    const line = oneLine(message.text);
    if (line) return line;
  }
  return null;
}

/** Markdown as one line of plain words: its paragraphs, headings and
 *  list items run together; code blocks, rules and pictures left out. */
export function oneLine(markdown: string, longest = LONGEST): string {
  const words: string[] = [];
  const walk = (blocks: Block[]) => {
    for (const block of blocks) {
      if (block.kind === "paragraph" || block.kind === "heading") words.push(plainText(block.content));
      else if (block.kind === "quote") walk(block.blocks);
      else if (block.kind === "list") for (const item of block.items) walk(item.blocks);
    }
  };
  walk(parseMarkdown(markdown));
  const line = words.join(" ").replace(/\s+/g, " ").trim();
  return line.length > longest ? `${line.slice(0, longest - 1).trimEnd()}…` : line;
}
