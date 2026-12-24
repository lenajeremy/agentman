import assert from 'node:assert/strict'
import { test } from 'node:test'
import { duration, links, opensWithError, pieces, rows } from '../src/outputlines'

const named = (text: string) => links(text).map((l) => ('url' in l ? l.url : `${l.path} ${l.line} ${l.column}`))

test('places in files, as each language writes them', () => {
  assert.deepEqual(named(' --> bad.kr:2:18'), ['bad.kr 2 18'])
  assert.deepEqual(named('./main.go:12:3: undefined: x'), ['./main.go 12 3'])
  assert.deepEqual(named('  File "/tmp/a b/x.py", line 7, in <module>'), ['/tmp/a b/x.py 7 1'])
  assert.deepEqual(named('    at run (file:///Users/me/app/src/index.ts:4:9)'), ['/Users/me/app/src/index.ts 4 9'])
  assert.deepEqual(named('src/app.ts(3,14): error TS2322'), ['src/app.ts 3 14'])
  assert.deepEqual(named("thread 'main' panicked at src/main.rs:2:5:"), ['src/main.rs 2 5'])
  assert.deepEqual(named('a.c:1:2 and b.c:3'), ['a.c 1 2', 'b.c 3 1'])
})

test('what only looks like one is left alone', () => {
  assert.deepEqual(named('12:30:15 done, ratio 3.4:1, example.com:443, v1.go2:3x'), [])
  assert.deepEqual(named('main.go is fine'), [])
})

test('pages, without the full stop or bracket after them', () => {
  assert.deepEqual(named('Listening on http://localhost:3000.'), ['http://localhost:3000'])
  assert.deepEqual(named('(see https://kraken.dev/docs)'), ['https://kraken.dev/docs'])
  assert.deepEqual(named('http://localhost:3000/app.js:4:2'), ['http://localhost:3000/app.js:4:2'])
})

test('a line is cut where its links are, and keeps its colours', () => {
  const cut = pieces([{ t: 'at ma', c: 1 }, { t: 'in.go:3 now', b: true }])
  assert.deepEqual(cut.map((p) => [p.t, p.c, p.b, !!p.link]), [
    ['at ', 1, undefined, false], ['ma', 1, undefined, true], ['in.go:3', undefined, true, true], [' now', undefined, true, false],
  ])
  assert.deepEqual(pieces([{ t: 'plain' }]), [{ t: 'plain' }])
  assert.deepEqual(pieces([]), [])
})

test('rows: long lines wrap, empty ones count, and it stops at the most', () => {
  assert.equal(rows([[{ t: 'a'.repeat(25) }], [], [{ t: 'b' }]], 10, 12), 5)
  assert.equal(rows(Array.from({ length: 400 }, () => [{ t: 'x' }]), 80, 12), 12)
})

test('a compiler opens with its error, a program that failed does not', () => {
  const opens = (text: string) => opensWithError([[{ t: text }]])
  for (const text of ['error: type mismatch', 'error[E0425]: cannot find value', '# command-line-arguments', 'a.c:3:5: error: expected', 'src/a.ts(3,1): error TS1', 'a.swift:1:1: error: x']) {
    assert.ok(opens(text), text)
  }
  for (const text of ['Reading', 'Traceback (most recent call last):', '# My notes on it', 'errors were found', "thread 'main' panicked"]) assert.ok(!opens(text), text)
  assert.ok(!opensWithError([]))
})

test('how long it took', () => {
  assert.deepEqual([0, 0.04, 0.64, 9.99, 10.2, 59.9, 125, 3725].map(duration), ['1 ms', '40 ms', '0.6 s', '9.9 s', '10 s', '59 s', '2 min 5 s', '1 h 2 min'])
})
