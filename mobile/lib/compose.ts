/**
 * A screen asking a task's conversation to open with its message box ready:
 * Review's "Ask for changes" goes back to the task, which takes the request
 * as it comes into view. Kept here rather than in a route's params so going
 * back to a screen already open needs nothing pushed.
 */
let wanted: string | null = null;

export function askToCompose(sessionId: string): void {
  wanted = sessionId;
}

/** Whether this task was asked to open ready to write; asked once. */
export function takeCompose(sessionId: string): boolean {
  if (wanted !== sessionId) return false;
  wanted = null;
  return true;
}
