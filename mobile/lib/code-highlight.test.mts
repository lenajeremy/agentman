import assert from "node:assert/strict";
import test from "node:test";

import {
  changedWordRanges,
  highlightCodeLine,
  pairHunkChangedWords,
} from "./code-highlight.ts";
import type { DiffRow } from "./diff.ts";

test("highlights Go keywords, properties, functions, strings, comments, and built-in types", () => {
  const line = 'if wt := s.cwds.lookup(transcript, cwd); wt != "" { s.lsofMu.Lock(); return nil } // keep';
  const spans = highlightCodeLine(line, "internal/source/antigravity.go");
  assert.ok(spans.some((s) => s.text === "if" && s.token === "keyword"));
  assert.ok(spans.some((s) => s.text === "cwds" && s.token === "property"));
  assert.ok(spans.some((s) => s.text === "lookup" && s.token === "function"));
  assert.ok(spans.some((s) => s.text === '""' && s.token === "string"));
  assert.ok(spans.some((s) => s.text === "lsofMu" && s.token === "property"));
  assert.ok(spans.some((s) => s.text === "Lock" && s.token === "function"));
  assert.ok(spans.some((s) => s.text === "return" && s.token === "keyword"));
  assert.ok(spans.some((s) => s.text === "// keep" && s.token === "comment"));

  const sig = "func parse(path string) error { return slot.error }";
  const sigSpans = highlightCodeLine(sig, "parser.go");
  assert.ok(sigSpans.some((s) => s.text === "string" && s.token === "type"));
  assert.ok(sigSpans.some((s) => s.text === "error" && s.token === "type"));
  // `.error` property access must stay property, not type.
  assert.ok(sigSpans.some((s) => s.text === "error" && s.token === "property"));
  assert.equal(sigSpans.filter((s) => s.text === "error" && s.token === "type").length, 1);
});

test("highlights TypeScript primitives, types, and spotlight chips", () => {
  const line = "  visible: boolean; path: string; notes: QueuedReviewNote[];";
  const spans = highlightCodeLine(line, "mobile/components/review/InlineAskSheet.tsx", {
    spotlight: "QueuedReviewNote",
  });
  assert.ok(spans.some((s) => s.text === "boolean" && s.token === "type"));
  assert.ok(spans.some((s) => s.text === "string" && s.token === "type"));
  assert.ok(spans.some((s) => s.text === "QueuedReviewNote" && s.spotlight === true));
});

test("computes word-level diff ranges across paired removed and added lines", () => {
  const rows: DiffRow[] = [
    { kind: "context", text: "if s.cwds != nil {", oldNumber: 277, newNumber: 277 },
    {
      kind: "remove",
      text: '  if wt := s.cwds.lookup(transcript, cwd, antigravityTranscriptWorktreeCwd); wt != "" {',
      oldNumber: 278,
    },
    {
      kind: "add",
      text: '  if wt := s.cwds.lookup(transcript, cwd, antigravityTranscriptWorktreeCwdRange); wt != "" {',
      newNumber: 278,
    },
    { kind: "context", text: "}", oldNumber: 279, newNumber: 279 },
    { kind: "remove", text: "return oldHelper(ctx, req)", oldNumber: 280 },
    { kind: "add", text: "return newHelper(ctx, req)", newNumber: 280 },
  ];
  const map = pairHunkChangedWords(rows);
  // Pure insertion highlights the widened identifier on the added line.
  const added = map.get(2);
  assert.ok(added);
  assert.equal(rows[2].text.slice(added.start, added.end), "antigravityTranscriptWorktreeCwdRange");

  // Replacement highlights the widened identifier on both sides.
  const repOld = map.get(4);
  const repNew = map.get(5);
  assert.ok(repOld);
  assert.ok(repNew);
  assert.equal(rows[4].text.slice(repOld.start, repOld.end), "oldHelper");
  assert.equal(rows[5].text.slice(repNew.start, repNew.end), "newHelper");

  const [a, b] = changedWordRanges("completely different", "12345");
  assert.equal(a, null);
  assert.equal(b, null);
});

test("skips regex highlighting on long minified lines", () => {
  const huge = "const x = " + "a".repeat(2000);
  const spans = highlightCodeLine(huge, "bundle.js");
  assert.equal(spans.length, 1);
  assert.equal(spans[0].token, undefined);
});
