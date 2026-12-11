/**
 * A screen asking a task's conversation to open with its message box ready:
 * Review's "Ask for changes" or "Quote in chat" goes back to the task, which
 * takes the request (and optional quoted file/line context) as it comes into
 * view. Kept here rather than in a route's params so going back to a screen
 * already open needs nothing pushed.
 */
export interface PendingQuote {
  path: string;
  startLine?: number;
  endLine?: number;
  snippet?: string;
}

interface PendingCompose {
  sessionId: string;
  quote?: PendingQuote;
  prefill?: string;
}

let wanted: PendingCompose | null = null;

export function askToCompose(
  sessionId: string,
  options?: { quote?: PendingQuote; prefill?: string },
): void {
  wanted = { sessionId, quote: options?.quote, prefill: options?.prefill };
}

/** Whether this task was asked to open ready to write; asked once. */
export function takeCompose(sessionId: string): boolean {
  if (wanted?.sessionId !== sessionId) return false;
  wanted = null;
  return true;
}

/** Takes both the focus request and any attached file/line quote once. */
export function takeComposeRequest(
  sessionId: string,
): { quote?: PendingQuote; prefill?: string } | null {
  if (wanted?.sessionId !== sessionId) return null;
  const req = { quote: wanted.quote, prefill: wanted.prefill };
  wanted = null;
  return req;
}
