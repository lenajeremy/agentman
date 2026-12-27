// A server's edits, made as small as they can be. One that formats a file, or
// repairs something in it, answers with a single edit from the first letter
// that changed to the last: put in like that, the cursor and the folds inside
// it would be lost. Apart from the editor, so tests can run it.

import { linesDiffComputers } from 'monaco-editor/editor/common/diff/linesDiffComputers'

/** A range by line and column, from 1. */
export interface Range {
  startLineNumber: number
  startColumn: number
  endLineNumber: number
  endColumn: number
}

export interface Edit {
  range: Range
  text: string
}

/** Where each line starts, for lines joined by one character. */
function starts(lines: string[]): number[] {
  const at: number[] = []
  let next = 0
  for (const line of lines) {
    at.push(next)
    next += line.length + 1
  }
  return at
}

/** The text after some edits, none of which overlap. */
export function applied(text: string, edits: Edit[]): string {
  const at = starts(text.split('\n'))
  const offset = (line: number, column: number) => (at[line - 1] ?? text.length) + column - 1
  const last = [...edits]
    .map((edit, index) => ({ from: offset(edit.range.startLineNumber, edit.range.startColumn), to: offset(edit.range.endLineNumber, edit.range.endColumn), text: edit.text, index }))
    .sort((a, b) => b.from - a.from || b.index - a.index)
  let result = text
  for (const edit of last) result = result.slice(0, edit.from) + edit.text + result.slice(edit.to)
  return result
}

/** Edits that turn one text into another, each around what changed and no
 * more. Lines end in "\n" in both. */
export function between(before: string, after: string): Edit[] {
  if (before === after) return []
  const old = before.split('\n')
  const lines = after.split('\n')
  const part = (range: Range) => {
    const picked = lines.slice(range.startLineNumber - 1, range.endLineNumber)
    picked[picked.length - 1] = picked[picked.length - 1].slice(0, range.endColumn - 1)
    picked[0] = picked[0].slice(range.startColumn - 1)
    return picked.join('\n')
  }
  const diff = linesDiffComputers.getDefault().computeDiff(old, lines, { ignoreTrimWhitespace: false, maxComputationTimeMs: 500, computeMoves: false })
  const edits = diff.changes.flatMap((change): Edit[] =>
    (change.innerChanges ?? []).map((inner) => ({ range: plain(inner.originalRange), text: part(inner.modifiedRange) })))
  if (applied(before, edits) === after) return edits
  return [{ range: { startLineNumber: 1, startColumn: 1, endLineNumber: old.length, endColumn: old[old.length - 1].length + 1 }, text: after }]
}

const plain = ({ startLineNumber, startColumn, endLineNumber, endColumn }: Range): Range => ({ startLineNumber, startColumn, endLineNumber, endColumn })

/** The same change as these edits make, in as small edits as cover it. */
export function smaller(text: string, edits: Edit[]): Edit[] {
  return between(text, applied(text, edits))
}
