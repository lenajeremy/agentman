import assert from 'node:assert/strict'
import { test } from 'node:test'
import { type Colours, draw, type FontTable, mix } from '../src/mermaid'

const colours: Colours = {
  dark: true, ground: '#202020', node: '#2e2e2e', edge: '#5c5c5c', text: '#f2f2f2', soft: '#d0d0d0', line: '#9a9a9a',
  group: '#262626', groupEdge: '#3d3d3d', note: '#3a3320', noteEdge: '#6e5f2e',
  accents: ['#6d9bff', '#3ccb8f', '#f2a867', '#b79cf7', '#6ccbda', '#f2879f', '#d9c06a', '#9fb2c8'],
}
// Every letter half as wide as the font is tall: 500 thousandths, `dw` in base 36.
const letters = (count: number) => 'dw'.repeat(count)
const font: FontTable = { format: 1, family: 'agentman', aliases: [], ascent: 966, descent: 210, lineGap: 0, regular: letters(191), bold: letters(191) }
const drawn = (code: string, c = colours) => draw(code, JSON.stringify(c), JSON.stringify(font))

test('a flowchart is drawn in the colours it is given', async () => {
  const { svg, problem } = await drawn('flowchart LR\n  A[Start] -->|go| B[End]')
  assert.equal(problem, undefined)
  for (const wanted of ['>Start<', '>End<', '>go<', 'fill="#2e2e2e"', 'fill="#f2f2f2"', 'stroke="#9a9a9a"', 'font-family="agentman"']) {
    assert.ok(svg!.includes(wanted), `${wanted} in ${svg}`)
  }
})

test('the same diagram is redrawn when the colours change', async () => {
  const { svg } = await drawn('flowchart LR\n  A[Start]', { ...colours, dark: false, node: '#ffffff', text: '#101010' })
  assert.ok(svg!.includes('fill="#ffffff"') && svg!.includes('fill="#101010"'), svg)
})

test('a diagram cannot bring its own theme, and a box it colours keeps readable words', async () => {
  const { svg, problem } = await drawn("%%{init: {'theme':'forest'}}%%\nflowchart TD\n  A[Pale] --> B[Plain]\n  style A fill:#e1f5fe")
  assert.equal(problem, undefined)
  assert.ok(svg!.includes('fill="#2e2e2e"'), svg)
  assert.match(svg!, /fill="#e1f5fe"[^>]*\/><text fill="#000000"/i)
})

test('a mistake says what it is and where', async () => {
  const { svg, problem, line } = await drawn('flowchart LR\n  A --> B\n  B -->')
  assert.equal(svg, undefined)
  assert.ok(problem && problem.length > 5, problem)
  assert.equal(line, 3)
})

test('words that are no diagram are refused', async () => {
  const { svg, problem } = await drawn('hello there')
  assert.equal(svg, undefined)
  assert.ok(problem)
})

test('colours mix by share', () => {
  assert.equal(mix('#000000', '#ffffff', 0.5), '#808080')
  assert.equal(mix('#202020', '#ff0000', 0), '#202020')
})
