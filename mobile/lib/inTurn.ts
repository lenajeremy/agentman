/**
 * Runs lookups made for many agents at once (what each said, what each
 * changed) a few at a time. The relay cuts off a Mac that is sent more than
 * 16 requests at once, so asking about 30 finished agents together took the
 * Mac offline on every phone paired with it.
 */
export function makeTurns(atOnce: number) {
  let running = 0;
  const waiting: (() => void)[] = [];
  return async function inTurn<T>(run: () => Promise<T>): Promise<T> {
    // A finished lookup hands its place straight to the next one waiting,
    // so a new caller can't slip in between and make it one too many.
    if (running >= atOnce) await new Promise<void>((resolve) => waiting.push(resolve));
    else running += 1;
    try {
      return await run();
    } finally {
      const next = waiting.shift();
      if (next) next();
      else running -= 1;
    }
  };
}

/** Shared by every list of lookups, so two lists together stay within it. */
export const inTurn = makeTurns(3);
