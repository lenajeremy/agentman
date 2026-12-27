import assert from 'node:assert/strict'
import { test } from 'node:test'
import { applied, between, smaller, type Edit } from '../src/edits'

const edit = (startLineNumber: number, startColumn: number, endLineNumber: number, endColumn: number, text: string): Edit =>
  ({ range: { startLineNumber, startColumn, endLineNumber, endColumn }, text })

test('edits are put in where they say, whatever their order', () => {
  assert.equal(applied('one\ntwo\n', [edit(1, 1, 1, 4, '1'), edit(2, 1, 2, 4, '2')]), '1\n2\n')
  assert.equal(applied('ab', [edit(1, 2, 1, 2, 'x'), edit(1, 2, 1, 2, 'y')]), 'axyb')
  assert.equal(applied('one', [edit(1, 4, 1, 4, '\ntwo')]), 'one\ntwo')
})

test('one edit over the whole file becomes one at each change', () => {
  const before = 'fn main() {\n    let a=1\n    let kept = "here"\n    let b=2\n}\n'
  const after = 'fn main() {\n    let a = 1\n    let kept = "here"\n    let b = 2\n}\n'
  const edits = smaller(before, [edit(1, 1, 6, 1, after)])
  assert.equal(applied(before, edits), after)
  assert.ok(edits.every((e) => e.range.startLineNumber === e.range.endLineNumber && e.range.startLineNumber !== 3), JSON.stringify(edits))
  assert.deepEqual([...new Set(edits.map((e) => e.range.startLineNumber))], [2, 4])
})

test('whatever changed, the small edits come to the same text', () => {
  const texts = ['', '\n', 'a', 'a\n', 'a\nb\nc\n', 'b\nc\na\n', '\n\na\n', 'if x{print(x)}', 'if x { print(x) }\n', 'é🙂a\nb', '🙂é a\n\n\nb\n', 'x\n'.repeat(400), 'x\ny\n'.repeat(200)]
  for (const before of texts) {
    for (const after of texts) assert.equal(applied(before, between(before, after)), after, JSON.stringify([before.slice(0, 20), after.slice(0, 20)]))
  }
  assert.deepEqual(between('same', 'same'), [])
})
