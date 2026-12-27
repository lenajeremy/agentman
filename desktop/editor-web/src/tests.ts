import * as monaco from 'monaco-editor'
import { element, icon, needRoom } from './output'

/**
 * The tests in a file: a ▶ in the margin beside each, a tick or a cross once
 * it ran, how long it took after its first line, and a card under the line
 * that failed, saying why.
 */

export interface Test {
  name: string
  line: number
  state: 'new' | 'waiting' | 'passed' | 'failed'
  time: string
  /** The code changed since. */
  outdated: boolean
}

export interface Failure {
  /** Another failure of the same test has another. */
  id: string
  /** The test's name; empty when none of them could run. */
  key: string
  line: number
  /** The line is the one at fault. */
  washes: boolean
  outdated: boolean
  message: string
  /** Where it failed, when that isn't the line it is shown under. */
  place: { path: string; line: number; column: number } | null
  output: string[]
}

export interface Shown {
  tests: Test[]
  failures: Failure[]
  stopping: boolean
  /** Who can be asked to repair it. */
  agent: { name: string; icon: string } | null
}

interface File {
  id: string
  shown: Shown
  marks: string[]
  times: string[]
  /** The line of each failure, which moves with the code. */
  anchors: Map<string, { failure: Failure; decoration: string }>
}

type Editor = monaco.editor.IStandaloneCodeEditor
type Post = (message: Record<string, unknown>) => void

const above = 6
const below = 8
/** So many lines of what a test printed at most; more of them scroll. */
const mostRows = 12

const files = new Map<monaco.editor.ITextModel, File>()
const cards = new Map<Editor, Map<string, Card>>()
let post: Post = () => {}

export function set(model: monaco.editor.ITextModel, id: string, shown: Shown) {
  const before = files.get(model)
  const file: File = before ?? { id, shown, marks: [], times: [], anchors: new Map() }
  file.id = id
  file.shown = shown
  files.set(model, file)
  const last = model.getLineCount()
  const tests = shown.tests.filter((test) => test.line <= last)

  file.marks = model.deltaDecorations(file.marks, tests.map((test) => ({
    range: new monaco.Range(test.line, 1, test.line, 1),
    options: {
      marginClassName: `test-mark test-${test.state}${test.outdated ? ' test-old' : ''}${shown.stopping ? ' test-stopping' : ''}${test.line > 99 ? ' run-close-by' : ''}`,
      lineNumberHoverMessage: { value: test.state === 'waiting' ? 'Stop' : test.state === 'new' ? 'Run This Test' : 'Run This Test Again' },
      stickiness: monaco.editor.TrackedRangeStickiness.NeverGrowsWhenTypingAtEdges,
    },
  })))
  file.times = model.deltaDecorations(file.times, tests.filter((test) => test.time).map((test) => {
    const end = model.getLineMaxColumn(test.line)
    return {
      range: new monaco.Range(test.line, end, test.line, end),
      options: {
        showIfCollapsed: true,
        after: { content: test.time, inlineClassName: `test-time${test.outdated ? ' test-old' : ''}`, cursorStops: monaco.editor.InjectedTextCursorStops.None },
      },
    }
  }))
  needRoom(model, Math.max(0, ...tests.map((test) => test.line)))

  // A failure of a test that runs again stays, dimmed, until there is news of
  // it: the code would jump up and down again.
  const waiting = new Set(shown.tests.filter((test) => test.state === 'waiting').map((test) => test.name))
  const now = new Map(shown.failures.map((failure) => [failure.key, failure]))
  for (const [key, anchor] of file.anchors) {
    const runs = key ? waiting.has(key) : waiting.size > 0
    if (now.get(key)?.id === anchor.failure.id || (!now.has(key) && runs)) continue
    model.deltaDecorations([anchor.decoration], [])
    file.anchors.delete(key)
  }
  for (const [key, failure] of now) {
    const old = file.anchors.get(key)
    const line = Math.min(old ? model.getDecorationRange(old.decoration)?.startLineNumber ?? failure.line : failure.line, last)
    const washed = failure.washes && !failure.outdated
    const [decoration] = model.deltaDecorations(old ? [old.decoration] : [], [{
      range: new monaco.Range(line, 1, line, 1),
      options: {
        isWholeLine: true,
        className: washed ? 'test-line' : undefined,
        marginClassName: washed ? 'test-line' : undefined,
        stickiness: monaco.editor.TrackedRangeStickiness.NeverGrowsWhenTypingAtEdges,
      },
    }])
    file.anchors.set(key, { failure, decoration })
  }
  for (const editor of cards.keys()) if (editor.getModel() === model) sync(editor)
}

/** The file was closed. */
export function detach(model: monaco.editor.ITextModel) {
  files.delete(model)
}

export function install(editor: Editor, send: Post) {
  post = send
  cards.set(editor, new Map())
  // Before the editor has it, which would pick the whole line.
  for (const type of ['pointerdown', 'mousedown'] as const) {
    editor.getContainerDomNode().addEventListener(type, (e) => {
      if (!(e.target as Element).closest?.('.test-mark')) return
      e.stopPropagation()
      e.preventDefault()
      const model = editor.getModel()
      const file = model ? files.get(model) : undefined
      if (!model || !file || type !== 'mousedown' || e.button !== 0 || e.ctrlKey) return
      const line = editor.getTargetAtClientPoint(e.clientX, e.clientY)?.position?.lineNumber
      const index = file.marks.findIndex((mark) => model.getDecorationRange(mark)?.startLineNumber === line)
      const test = file.shown.tests.filter((test) => test.line <= model.getLineCount())[index]
      if (test) send({ type: 'tests', id: file.id, action: test.state === 'waiting' ? 'stop' : 'run', name: test.name })
    }, true)
  }
  const each = (does: (card: Card) => void) => cards.get(editor)?.forEach(does)
  editor.onDidChangeModel(() => {
    each((card) => card.dispose())
    cards.get(editor)?.clear()
    sync(editor)
  })
  editor.onDidChangeModelContent(() => each((card) => card.place()))
  editor.onDidLayoutChange(() => each((card) => card.layout()))
  editor.onDidChangeConfiguration((e) => {
    if (e.hasChanged(monaco.editor.EditorOption.fontInfo) || e.hasChanged(monaco.editor.EditorOption.lineHeight)) each((card) => card.layout())
  })
  editor.onDidScrollChange((e) => {
    if (e.scrollLeftChanged) each((card) => card.shift(e.scrollLeft))
  })
  editor.onDidDispose(() => {
    each((card) => card.dispose())
    cards.delete(editor)
  })
}

function sync(editor: Editor) {
  const model = editor.getModel()
  const file = model ? files.get(model) : undefined
  const mine = cards.get(editor)
  if (!mine) return
  for (const [key, card] of mine) {
    if (file?.anchors.has(key)) continue
    card.close()
    mine.delete(key)
  }
  if (!model || !file) return
  for (const [key, { failure, decoration }] of file.anchors) {
    let card = mine.get(key)
    if (!card) mine.set(key, card = new Card(editor))
    card.show(file, failure, () => model.getDecorationRange(decoration)?.startLineNumber ?? failure.line)
  }
}

/** Why a test failed, under the line that did. */
class Card {
  private node = element('div', 'run-zone')
  private card = element('div', 'run-card run-failed test-card')
  private row = element('div', 'test-row')
  private text = element('div', 'run-text')
  private side = element('div', 'run-side')
  private printed = element('div', 'run-text test-output')
  private opens = this.button('output', 'test-opens')
  private again = this.button('run', 'run-again')
  private fix = this.button('fix', 'test-fix')
  private clear = this.button('close', 'run-close')
  private zone: { id: string; view: monaco.editor.IViewZone & { afterLineNumber: number; heightInPx: number } } | null = null
  private file: File | null = null
  private failure: Failure | null = null
  private line: () => number = () => 1
  private opened = false
  private watch = new ResizeObserver(() => this.place())

  constructor(private editor: Editor) {
    this.text.tabIndex = this.printed.tabIndex = -1
    this.opens.append(element('span', '', 'Output'))
    this.again.append(icon('again'), element('span', '', 'Run Again'))
    this.clear.append(icon('close'))
    this.clear.title = 'Close'
    this.clear.setAttribute('aria-label', 'Close')
    this.side.append(this.opens, this.again, this.fix, this.clear)
    this.row.append(this.text, this.side)
    this.card.append(this.row, this.printed)
    this.node.append(this.card)
    // The editor would take these for its text.
    for (const type of ['mousedown', 'pointerdown', 'dblclick', 'contextmenu'] as const) {
      this.node.addEventListener(type, (e) => e.stopPropagation())
    }
    this.node.addEventListener('mousedown', (e) => {
      // A button leaves the keyboard where it was; the text takes it, to be copied.
      if (!(e.target as HTMLElement).closest('.run-text')) e.preventDefault()
    })
    this.node.addEventListener('keydown', (e) => {
      e.stopPropagation()
      if (e.key === 'Escape') {
        e.preventDefault()
        this.editor.focus()
      } else if (e.key.toLowerCase() === 'a' && e.metaKey) {
        e.preventDefault()
        const text = (e.target as HTMLElement).closest('.run-text')
        if (text) getSelection()?.selectAllChildren(text)
      }
    })
    this.node.addEventListener('wheel', (e) => {
      const { printed } = this
      if (Math.abs(e.deltaX) > Math.abs(e.deltaY) || !printed.contains(e.target as Node)) return
      if (e.deltaY < 0 ? printed.scrollTop > 0 : printed.scrollTop + printed.clientHeight < printed.scrollHeight - 1) e.stopPropagation()
    }, { passive: true })
    this.text.addEventListener('click', (e) => {
      const { place } = this.failure ?? {}
      if (place && (e.target as HTMLElement).closest('.run-link') && getSelection()?.isCollapsed !== false) this.send('open', place)
    })
    this.watch.observe(this.card)
  }

  private button(action: string, className: string) {
    const made = element('button', className)
    made.addEventListener('click', () => {
      if (action === 'output') return this.open(!this.opened)
      if (action === 'close' && this.node.contains(document.activeElement)) this.editor.focus()
      this.send(action)
    })
    return made
  }

  private send(action: string, more: object = {}) {
    const { file, failure } = this
    if (file && failure) post({ type: 'tests', id: file.id, action, card: failure.id, name: failure.key || undefined, ...more })
  }

  private open(on: boolean) {
    this.opened = on
    this.opens.setAttribute('aria-expanded', String(on))
    this.opens.title = on ? 'Hide what it printed' : 'Show what it printed'
    this.printed.hidden = !on
    this.place()
  }

  show(file: File, failure: Failure, line: () => number) {
    const isNew = this.failure?.id !== failure.id
    const was = this.failure?.output.length
    this.file = file
    this.failure = failure
    this.line = line
    const waits = !file.shown.failures.includes(failure)
    this.card.classList.toggle('run-before', waits)
    this.text.replaceChildren(element('span', '', failure.message))
    if (failure.place) {
      const link = element('span', 'run-link test-place', `${failure.place.path.split('/').pop()}:${failure.place.line}`)
      link.title = `Go to ${failure.place.path}:${failure.place.line}`
      this.text.append(link)
    }
    if (isNew || was !== failure.output.length) {
      this.printed.replaceChildren(...failure.output.map((text) => {
        const made = element('div', 'run-line', text)
        if (!text) made.append(document.createElement('br'))
        return made
      }))
    }
    this.opens.hidden = !failure.output.length
    if (isNew || !failure.output.length) this.open(this.opened && failure.output.length > 0)
    this.again.title = failure.key ? `Run “${failure.key}” again` : 'Run the tests again'
    const { agent } = file.shown
    this.fix.hidden = !agent
    if (agent && this.fix.title !== agent.name) {
      const mark = document.createElement('img')
      mark.src = agent.icon
      mark.alt = ''
      this.fix.replaceChildren(mark, element('span', '', `Fix with ${agent.name}`))
      this.fix.title = agent.name
    }
    this.layout()
  }

  /** Fits the card to the editor, whose width, text size or splits changed. */
  layout() {
    const { editor } = this
    if (!editor.getModel()) return
    const info = editor.getLayoutInfo()
    const font = editor.getOption(monaco.editor.EditorOption.fontInfo)
    const lineHeight = editor.getOption(monaco.editor.EditorOption.lineHeight)
    const width = Math.max(info.width - info.contentLeft - 16, 120)
    const style = this.node.style
    style.setProperty('--run-font', font.fontFamily)
    style.setProperty('--run-size', `${font.fontSize}px`)
    style.setProperty('--run-line', `${lineHeight}px`)
    this.card.style.width = `${width}px`
    this.card.classList.toggle('run-narrow', width < 430)
    // Long words get the card's whole width, with the buttons below them.
    const side = 130 + (this.fix.hidden ? 0 : 70 + (this.file?.shown.agent?.name.length ?? 0) * 7) + (this.opens.hidden ? 0 : 60)
    const room = Math.floor((width - 40 - side) / font.typicalHalfwidthCharacterWidth)
    this.card.classList.toggle('run-tall', width < 430 || (this.failure?.message ?? '').split('\n').some((line) => line.length > room * 2) || room < 16)
    const most = Math.max(3, Math.min(mostRows, Math.floor((info.height * 0.6) / lineHeight) - 1))
    this.printed.style.maxHeight = `${most * lineHeight}px`
    this.shift(editor.getScrollLeft())
    this.place()
  }

  /** Under its line, wherever that is now, with room for all of it. */
  place() {
    if (!this.editor.getModel() || !this.failure) return
    const height = this.card.isConnected && this.card.offsetHeight > 0 ? this.card.offsetHeight : this.zone ? this.zone.view.heightInPx - above - below : 47
    const total = height + above + below, line = this.line()
    if (this.zone?.view.heightInPx === total && this.zone.view.afterLineNumber === line) return
    this.editor.changeViewZones((zones) => {
      if (this.zone) {
        this.zone.view.afterLineNumber = line
        this.zone.view.heightInPx = total
        zones.layoutZone(this.zone.id)
      } else {
        const view = { afterLineNumber: line, heightInPx: total, domNode: this.node }
        this.zone = { id: zones.addZone(view), view }
      }
    })
  }

  /** It stays where it is while long lines of code move sideways. */
  shift(left: number) {
    this.card.style.transform = left ? `translateX(${left}px)` : ''
  }

  /** Taken away, with the editor's model still there. */
  close() {
    if (this.node.contains(document.activeElement)) this.editor.focus()
    this.dispose()
  }

  dispose() {
    this.watch.disconnect()
    if (this.zone) this.editor.changeViewZones((zones) => zones.removeZone(this.zone!.id))
    this.zone = null
  }
}
