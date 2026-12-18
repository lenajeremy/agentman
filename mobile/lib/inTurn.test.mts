import assert from "node:assert/strict";
import test from "node:test";

import { makeTurns } from "./inTurn.ts";

test("no more than the limit run at once, and every one runs", async () => {
  const inTurn = makeTurns(3);
  let running = 0;
  let most = 0;
  const done: number[] = [];
  await Promise.all(
    Array.from({ length: 30 }, (_, n) =>
      inTurn(async () => {
        running += 1;
        most = Math.max(most, running);
        await new Promise((resolve) => setTimeout(resolve, n % 4));
        running -= 1;
        done.push(n);
      }),
    ),
  );
  assert.equal(most, 3);
  assert.equal(done.length, 30);
});

test("a lookup that fails gives its place to the next", async () => {
  const inTurn = makeTurns(1);
  const first = inTurn(async () => {
    throw new Error("the Mac didn't answer");
  });
  const second = inTurn(async () => "answered");
  await assert.rejects(first);
  assert.equal(await second, "answered");
});
