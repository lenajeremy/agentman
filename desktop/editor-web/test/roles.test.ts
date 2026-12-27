import assert from 'node:assert/strict'
import { test } from 'node:test'
import { INITIAL } from '@shikijs/vscode-textmate'
import { GRAMMARS, LONGEST_LINE, ROLES, SEMANTIC, highlighter, tokenizeLine } from '../src/roles'

/** Each word of some lines with the role the grammar gives it. */
async function roles(language: string, source: string): Promise<Map<string, string>> {
  const core = await highlighter()
  await core.loadLanguage((await GRAMMARS[language]()).default)
  const grammar = core.getLanguage(language)
  const found = new Map<string, string>()
  let stack = INITIAL
  for (const line of source.split('\n')) {
    const result = tokenizeLine(grammar, line, stack, 0)
    stack = result.stack
    result.tokens.forEach((token, i) => {
      const end = result.tokens[i + 1]?.start ?? line.length
      const text = line.slice(token.start, end)
      for (const word of text.split(/[^\w$#@"'.:-]+/).filter(Boolean)) if (!found.has(word)) found.set(word, token.role)
    })
  }
  return found
}

test('TypeScript reads as VS Code reads it: declarations, calls, types, keys, literals', async () => {
  const found = await roles('tsx', [
    'const [captions, setCaptions] = useState<TranscriptTurn[]>([]);',
    'const editorRef = useRef<MonacoEditor.IStandaloneCodeEditor | null>(null);',
    'const pending = useRef({ notes: [], label: "x", count: 45, done: true });',
    '// Headphones or speakers',
    'const timer = useRef<ReturnType<typeof setTimeout> | null>(null);',
    'const minutes = view?.config.minutes ?? 45;',
    'export function useOpenAIRealtime(opts: GeminiLiveOptions) {',
    '  return <LiveRoom title="Call" />',
    '}',
  ].join('\n'))
  assert.equal(found.get('const'), 'keyword')
  assert.equal(found.get('captions'), 'text')
  assert.equal(found.get('useState'), 'function')
  assert.equal(found.get('useRef'), 'function')
  assert.equal(found.get('TranscriptTurn'), 'type')
  assert.equal(found.get('MonacoEditor'), 'type')
  assert.equal(found.get('IStandaloneCodeEditor'), 'type')
  // In a type, null is a type, as in VS Code; both read as keywords.
  assert.equal(found.get('null'), 'type.primitive')
  assert.equal(found.get('true'), 'constant')
  assert.equal(found.get('notes'), 'property')
  assert.equal(found.get('"x"'), 'string')
  assert.equal(found.get('45'), 'number')
  assert.equal(found.get('Headphones'), 'comment')
  assert.equal(found.get('typeof'), 'keyword')
  assert.equal(found.get('ReturnType'), 'type')
  assert.equal(found.get('config'), 'property')
  assert.equal(found.get('useOpenAIRealtime'), 'function')
  assert.equal(found.get('opts'), 'text')
  assert.equal(found.get('LiveRoom'), 'type')
  assert.equal(found.get('title'), 'property')
})

test('primitive types read as keywords, as in the editor the app had', async () => {
  const found = await roles('typescript', 'let a: string | number = 1; type B = Record<string, boolean>; let c = null')
  assert.equal(found.get('string'), 'type.primitive')
  assert.equal(found.get('number'), 'type.primitive')
  assert.equal(found.get('Record'), 'type')
  assert.equal(found.get('null'), 'constant')
})

test('Go, Python, Swift and Rust name their functions, types and keywords', async () => {
  const go = await roles('go', 'func (s *Server) Run(ctx context.Context) error {\n\treturn fmt.Errorf("x %d", 1)\n}')
  assert.equal(go.get('func'), 'keyword')
  assert.equal(go.get('Run'), 'function')
  assert.equal(go.get('Errorf'), 'function')
  assert.equal(go.get('error'), 'type.primitive')
  const python = await roles('python', 'def run(self, items: list[str]) -> None:\n    print("hi")  # done')
  assert.equal(python.get('def'), 'keyword')
  assert.equal(python.get('run'), 'function')
  assert.equal(python.get('print'), 'function')
  assert.equal(python.get('#'), 'comment')
  const swift = await roles('swift', 'struct Tab: Equatable {\n    let id: UUID\n    func save() -> Bool { true }\n}')
  assert.equal(swift.get('struct'), 'keyword')
  assert.equal(swift.get('Tab'), 'type')
  assert.equal(swift.get('save'), 'function')
  const rust = await roles('rust', 'fn main() { let x: u32 = 5; println!("{}", x); }')
  assert.equal(rust.get('fn'), 'keyword')
  assert.equal(rust.get('main'), 'function')
})

test('keys in data files read as properties', async () => {
  const json = await roles('json', '{ "name": "agentman", "private": true }')
  assert.equal(json.get('"name"'), 'property')
  assert.equal(json.get('"agentman"'), 'string')
  const yaml = await roles('yaml', 'jobs:\n  build:\n    runs-on: macos-15')
  assert.equal(yaml.get('jobs'), 'property')
})

test('every grammar loads and reads a line', async () => {
  const core = await highlighter()
  for (const [name, load] of Object.entries(GRAMMARS)) {
    await core.loadLanguage((await load()).default)
    const { tokens } = tokenizeLine(core.getLanguage(name), 'let x = "a" // b', INITIAL)
    assert.ok(tokens.length > 0, name)
  }
})

test('a very long line is left plain', async () => {
  const core = await highlighter()
  await core.loadLanguage((await GRAMMARS.typescript()).default)
  const { tokens } = tokenizeLine(core.getLanguage('typescript'), 'x'.repeat(LONGEST_LINE + 1), INITIAL)
  assert.deepEqual(tokens, [{ start: 0, role: '' }])
})

test('what language servers say maps to roles the grammars use', () => {
  for (const role of Object.values(SEMANTIC)) assert.ok(ROLES.includes(role), role)
})

test('Kraken: declarations, types, calls, fields and words of its own', async () => {
  const found = await roles('kraken', [
    '/// Adds up ages.',
    'import "std/json"',
    'pub const LIMIT = 3',
    'pub trait Shape { fn area(self: &Self) -> float }',
    'impl Shape for Square {}',
    'fn total(users: &[User]) -> int fails str {',
    '    let mut sum = try load(LIMIT)',
    '    for i, user in users { sum += user.age }',
    '    if sum == 0 { fail "nobody" }',
    '    return none else sum',
    '}',
    'test "adds" { assert(true) }',
  ].join('\n'))
  assert.equal(found.get('Adds'), 'comment')
  for (const word of ['import', 'pub', 'const', 'trait', 'impl', 'fn', 'fails', 'let', 'mut', 'try', 'for', 'in', 'test', 'self']) assert.equal(found.get(word), 'keyword', word)
  for (const name of ['area', 'total', 'load', 'assert']) assert.equal(found.get(name), 'function', name)
  for (const type of ['Shape', 'Square', 'User']) assert.equal(found.get(type), 'type', type)
  assert.equal(found.get('int'), 'type.primitive')
  assert.equal(found.get('age'), 'property')
  assert.equal(found.get('none'), 'constant')
})

test('Kraken: a value inside formatted text is code, and the words around it are text', async () => {
  const [one, , two, end] = await lines('kraken', ['print(f"total {sum:03} of {{x}}")', 'let page = f"""', '  hello {user.name}', '"""'])
  assert.match(one, /total ‹string›\{‹keyword›sum‹text›:03‹string.escape›\}‹keyword› of ‹string›\{\{‹string.escape›x‹string›/)
  assert.match(two, /hello ‹string›\{‹keyword›user\.‹text›name‹property›/)
  assert.match(end, /"""‹string›/)
})

const MARKDOWN = 'agentman-markdown'

/** The roles of each line's tokens, as `text‹role›`. */
async function lines(language: string, source: string[]): Promise<string[]> {
  const core = await highlighter()
  if (GRAMMARS[language]) await core.loadLanguage((await GRAMMARS[language]()).default)
  const grammar = core.getLanguage(language)
  let stack = INITIAL
  return source.map((line) => {
    const result = tokenizeLine(grammar, line, stack, 0)
    stack = result.stack
    return result.tokens.map((token, i) => `${line.slice(token.start, result.tokens[i + 1]?.start)}‹${token.role}›`).join('')
  })
}

const code = 'fn total() -> int { return 1 }'

test('Kraken blocks in Markdown are coloured as Kraken, up to their closing fence', async () => {
  const [coloured] = await lines('kraken', [code])
  assert.match(coloured, /fn‹keyword›.*total‹function›/)
  const same = (a: string, b: string, what: string) => assert.equal(a.replaceAll('‹text›', '‹›'), b.replaceAll('‹text›', '‹›'), what)
  for (const fence of ['```kraken', '```kr', '~~~kraken', '```Kraken title="x"', '```kraken:main.kr', '````kraken']) {
    const found = await lines(MARKDOWN, [fence, code, fence.match(/^[`~]+/)![0], '# After'])
    same(found[1], coloured, fence)
    assert.match(found[3], /After‹heading›/, fence)
  }
  for (const [open, close] of [['```kraken', '````'], ['~~~kr', '~~~~~']]) {
    const found = await lines(MARKDOWN, [open, code, close, '# After'])
    assert.match(found[3], /After‹heading›/, close)
  }
  // Of another character, or both, it is part of the code.
  for (const [open, inside, close] of [['```kraken', '```~', '```'], ['~~~kraken', '~~~`', '~~~'], ['````kraken', '```', '````']]) {
    const found = await lines(MARKDOWN, [open, inside, code, close, '# After'])
    same(found[2], coloured, inside)
    assert.match(found[4], /After‹heading›/, inside)
  }
  const list = await lines(MARKDOWN, ['- one', '', '  ```kraken', `  ${code}`, '  ```', '', '# After'])
  assert.match(list[3], /fn‹keyword›/)
  assert.match(list[6], /After‹heading›/)
  const quote = await lines(MARKDOWN, ['> ```kraken', `> ${code}`, '> ```', '', '# After'])
  assert.match(quote[1], /fn‹keyword›/)
  assert.match(quote[4], /After‹heading›/)
  for (const open of ['/* never closed', 'let a = "never closed']) {
    const found = await lines(MARKDOWN, ['```kraken', open, '```', '# After'])
    assert.match(found[3], /After‹heading›/, open)
  }
})

test('the rest of Markdown reads as it does without Kraken', async () => {
  const source = [
    '---', 'title: x', '---', '# One', 'Some *soft* and **strong** `code`, a [link](https://a.b).', '', '- a', '  - b', '1. c', '',
    '> quoted', '', '```', code, '```', '```text', code, '```', '```krakenish', code, '```', '```krill', code, '```',
    '````text', '```kraken', code, '```', '````', '```markdown', '# In a block', '```', '```html', '<b>x</b>', '```',
    '| a | b |', '|---|---|', '| 1 | 2 |', '', '<!-- # note -->', '# After',
  ]
  const core = await highlighter()
  await core.loadLanguage((await import('@shikijs/langs/markdown')).default)
  const found = await lines(MARKDOWN, source)
  assert.deepEqual(found, await lines('markdown', source))
  assert.match(found.at(-1)!, /After‹heading›/)
})

test('Kraken blocks are coloured whichever languages were opened first', async () => {
  const { createHighlighterCore } = await import('@shikijs/core')
  const { createJavaScriptRegexEngine } = await import('@shikijs/engine-javascript')
  for (const order of [[MARKDOWN], ['kraken', MARKDOWN], [MARKDOWN, 'kraken'], [MARKDOWN, 'rust'], ['fsharp', MARKDOWN], ['vue', MARKDOWN], ['svelte', MARKDOWN], ['mdx', MARKDOWN], [MARKDOWN, 'vue', 'fsharp']]) {
    const core = await createHighlighterCore({ themes: [], langs: [], engine: createJavaScriptRegexEngine({ forgiving: true }) })
    for (const language of order) await core.loadLanguage((await GRAMMARS[language]()).default)
    const grammar = core.getLanguage(MARKDOWN)
    const { tokens } = grammar.tokenizeLine(code, grammar.tokenizeLine('```kraken', INITIAL).ruleStack)
    assert.ok(tokens[0].scopes.includes('storage.type.function.kraken'), order.join(', then '))
    core.dispose()
  }
})
