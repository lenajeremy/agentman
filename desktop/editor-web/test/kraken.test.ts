import assert from 'node:assert/strict'
import { test } from 'node:test'
import { conf } from '../src/kraken'

const grows = (line: string) => conf.indentationRules!.increaseIndentPattern.test(line)
const after = (before: string, rest = '') => conf.onEnterRules!.find((rule) => rule.beforeText.test(before) && (!rule.afterText || rule.afterText.test(rest)))?.action

test('a line that opens a block indents the next', () => {
  for (const line of ['fn main() {', '    when x {', 'let xs = [', 'print(', 'if a { // why', 'let s = "}" {']) assert.ok(grows(line), line)
  for (const line of ['fn main() {}', 'let a = 1', '// {', 'let s = "{"', "let c = '{'", '} // {', '']) assert.ok(!grows(line), line)
  for (const line of ['}', '    ]', ')', '} else {']) assert.ok(conf.indentationRules!.decreaseIndentPattern.test(line), line)
})

test('a comment cut in two goes on as a comment', () => {
  assert.deepEqual(after('/// Adds two', 'numbers.'), { indentAction: 0, appendText: '/// ' })
  assert.deepEqual(after('    // why', 'this'), { indentAction: 0, appendText: '// ' })
  assert.equal(after('// done'), undefined)
  assert.deepEqual(after('let page = f"""'), { indentAction: 1 })
})

test('a long line does not hold the editor up', () => {
  const began = performance.now()
  for (const line of ['x'.repeat(5000), '"'.repeat(3001), "a('".repeat(1500), '/* '.repeat(1500), '(['.repeat(2000), '/'.repeat(4000)]) grows(line)
  assert.ok(performance.now() - began < 300, `${performance.now() - began} ms`)
})
