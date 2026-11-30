/**
 * When the app locks, apart from the screens, so it can be tested without
 * them: at launch, and when it comes back after time away, with the lock on.
 * A moment away, such as Control Centre or a notification pulled down,
 * doesn't lock it; switching to another app and back after a while does.
 */

/** How long away before coming back asks again. */
export const LOCK_AFTER_MS = 30_000;

export type LockEvent =
  | { type: "launch" }
  | { type: "background"; at: number }
  | { type: "active"; at: number };

export interface LockState {
  locked: boolean;
  /** When the app last went to the background, while the lock is on. */
  awaySince: number | null;
}

/** The state after an event, with the lock on or off. */
export function nextLockState(state: LockState, event: LockEvent, enabled: boolean): LockState {
  if (!enabled) return { locked: false, awaySince: null };
  switch (event.type) {
    case "launch":
      return { locked: true, awaySince: null };
    case "background":
      return { locked: state.locked, awaySince: state.awaySince ?? event.at };
    case "active": {
      const away = state.awaySince === null ? 0 : event.at - state.awaySince;
      return { locked: state.locked || away >= LOCK_AFTER_MS, awaySince: null };
    }
  }
}
