import type { Question, QuestionOption } from "./protocol";

/**
 * How Today and a task's docked card say what an agent is asking, kept free
 * of React so it is tested on its own. The agent's own words are what is
 * sent and what VoiceOver reads; these only make a permission prompt read
 * as one on a narrow screen.
 */

/** A permission prompt (run this, edit that), as against a question the
 *  agent asked: an agent's question can be closed unanswered, a
 *  permission prompt can't. */
export function isApproval(question: Question): boolean {
  return !question.closable && !question.multiple && !(question.steps && question.steps.length > 1) &&
    question.options.length >= 2;
}

const HEADLINES: [RegExp, string][] = [
  [/^bash( command)?$|^run( command)?$|^command$/i, "Wants to run a command"],
  [/^(edit|update)( file)?$/i, "Wants to edit a file"],
  [/^(write|create)( file)?$/i, "Wants to create a file"],
  [/^(read)( file)?$/i, "Wants to read a file"],
  [/^(web ?)?fetch$/i, "Wants to open a web page"],
  [/^(web ?)?search$/i, "Wants to search the web"],
];

/** The ask in a line: what a permission prompt wants, or the question. */
export function askHeadline(question: Question): string {
  const title = question.title?.trim() ?? "";
  if (isApproval(question)) {
    for (const [pattern, words] of HEADLINES) if (pattern.test(title)) return words;
    return title ? `Wants your OK: ${title}` : question.prompt || "Wants your OK";
  }
  return question.prompt || title || "Asks you something";
}

/** What an agent is asking for, in a few words after "Needs you ·":
 *  "wants to run a command", "asks a question"; "wants your OK" for a
 *  prompt of a kind not named here. */
export function askShort(question: Question | undefined): string {
  if (!question) return "waiting on you";
  if (!isApproval(question)) return "asks a question";
  const title = question.title?.trim() ?? "";
  for (const [pattern, words] of HEADLINES) {
    if (pattern.test(title)) return words.charAt(0).toLowerCase() + words.slice(1);
  }
  return "wants your OK";
}

/** A Bash approval's command, on its own, for the `$` line; the rest of its
 *  detail is what the agent said it's for. */
export function commandOf(question: Question): { command: string; about: string } | null {
  if (!isApproval(question) || !/^bash( command)?$|^run( command)?$|^command$/i.test(question.title?.trim() ?? "")) return null;
  const lines = (question.detail ?? "").split("\n").map((line) => line.trimEnd());
  const first = lines.findIndex((line) => line.trim() !== "");
  if (first < 0) return null;
  return { command: lines[first].trim(), about: lines.slice(first + 1).join("\n").trim() };
}

/** Which buttons a permission prompt gets: the way on, the one after it,
 *  the way out, and whether more are left to the conversation. */
export function approvalActions(question: Question): {
  primary?: QuestionOption;
  secondary?: QuestionOption;
  negative?: QuestionOption;
  more: boolean;
} {
  const options = question.options;
  const negativeIndex = options.findIndex((option, index) =>
    index === options.length - 1 && /^(no|deny|reject|cancel|don'?t)\b/i.test(option.label.trim()));
  const negative = negativeIndex >= 0 ? options[negativeIndex] : undefined;
  const rest = options.filter((_, index) => index !== negativeIndex);
  const primary = rest.find((option) => /^(yes|allow|approve|proceed)/i.test(option.label.trim())) ?? rest[0];
  const others = rest.filter((option) => option !== primary);
  return { primary, secondary: others[0], negative, more: others.length > 1 };
}

/** An option's label as a button: short where the agent's is a sentence. */
/** The commands an "always allow" choice covers ("npm install"), or null
 *  for any other choice: where there is room, it is said in full. */
export function alwaysAllows(option: QuestionOption): string | null {
  const command = /^yes, and don'?t ask again for (.+?) commands?\b/i.exec(option.label.trim());
  return command ? command[1].trim() : null;
}

export function actionLabel(option: QuestionOption, approval: boolean): string {
  const label = option.label.trim();
  if (!approval) return label;
  if (/^yes\.?$/i.test(label)) return "Allow";
  if (/^no\.?$/i.test(label)) return "Deny";
  const command = /^yes, and don'?t ask again for (.+?) commands?\b/i.exec(label);
  if (command) return `Always allow ${command[1].trim().split(/\s+/)[0]}`;
  if (/^yes, and always allow access to /i.test(label)) return "Always allow here";
  if (/^yes, allow all edits/i.test(label)) return "Allow all edits";
  if (/^yes, and (switch to|use) auto mode/i.test(label)) return "Switch to auto mode";
  if (/^yes, and don'?t ask again/i.test(label)) return "Always allow";
  if (/^no, and tell /i.test(label)) return "Deny and explain";
  return label.length > 28 ? `${label.slice(0, 26).trimEnd()}…` : label;
}
