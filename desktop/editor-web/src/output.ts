import * as monaco from 'monaco-editor'
import { duration, opensWithError, pieces, rows, type Link, type Span } from './outputlines'

/**
 * Running the file: a ▶ in the margin beside its `main`, and what it printed
 * in a card under the last line, in every split that shows the file.
 */

export interface Output {
  /** Another run has another. */
  run: string
  name: string
  state: 'running' | 'passed' | 'failed' | 'stopped'
  code?: number
  /** Why it failed, when the shell's own words don't say it well. */
  note?: string
  stopping: boolean
  /** It waits at the end of a line it began, as a program that asks does. */
  asks: boolean
  /** Its first lines are gone from here. */
  cut: boolean
  elapsed: number
  lines: Span[][]
}

interface Shown {
  id: string
  running: boolean
  output: Output | null
  /** When the output came, to count on from. */
  at: number
  decorations: string[]
  /** The line its ▶ is on. */
  line: number | null
  /** Shows a run that is still going a moment after it began. */
  later: ReturnType<typeof setTimeout> | undefined
}

type Editor = monaco.editor.IStandaloneCodeEditor
type Post = (message: Record<string, unknown>) => void

/** So many lines at most; more of them scroll. */
const mostRows = 12
/** Seconds a run goes on for before it is shown as running. */
const soon = 0.3
const above = 9
const below = 4

const files = new Map<monaco.editor.ITextModel, Shown>()
const cards = new Map<Editor, Card>()
const editors = new Set<Editor>()
let post: Post = () => {}

const icons = {
  again: 'M240,56v48a8,8,0,0,1-8,8H184a8,8,0,0,1,0-16H211.4L184.81,71.64l-.25-.24a80,80,0,1,0-1.67,114.78,8,8,0,0,1,11,11.63A95.44,95.44,0,0,1,128,224h-1.32A96,96,0,1,1,195.75,60L224,85.8V56a8,8,0,1,1,16,0Z',
  terminal: 'M128,128a8,8,0,0,1-3,6.25l-40,32a8,8,0,1,1-10-12.5L107.19,128,75,102.25a8,8,0,1,1,10-12.5l40,32A8,8,0,0,1,128,128Zm48,24H136a8,8,0,0,0,0,16h40a8,8,0,0,0,0-16Zm56-96V200a16,16,0,0,1-16,16H40a16,16,0,0,1-16-16V56A16,16,0,0,1,40,40H216A16,16,0,0,1,232,56ZM216,200V56H40V200H216Z',
  close: 'M205.66,194.34a8,8,0,0,1-11.32,11.32L128,139.31,61.66,205.66a8,8,0,0,1-11.32-11.32L116.69,128,50.34,61.66A8,8,0,0,1,61.66,50.34L128,116.69l66.34-66.35a8,8,0,0,1,11.32,11.32L139.31,128Z',
}

/** The colours, as the app has them. */
export function setColors(run: Record<string, string>, ansi: string[]) {
  for (const [name, color] of Object.entries(run)) document.body.style.setProperty(`--run-${name}`, color)
  ansi.forEach((color, index) => document.body.style.setProperty(`--ansi-${index}`, color))
}

/** Where a file's ▶ goes, if it has one, and what its last run printed. */
export function set(model: monaco.editor.ITextModel, id: string, line: number | null, running: boolean, output: Output | null) {
  const before = files.get(model)
  clearTimeout(before?.later)
  const shown: Shown = { id, line, running, output, at: performance.now(), decorations: before?.decorations ?? [], later: undefined }
  files.set(model, shown)
  // Most are over in a blink: ■ comes, and the last run's output goes, once
  // this one has something to show for itself.
  const early = running && !output?.stopping && (output?.elapsed ?? 0) < soon
  const waits = early && !output?.lines.length
  if (early) {
    shown.later = setTimeout(() => {
      if (files.get(model) === shown) set(model, id, line, running, output && { ...output, elapsed: output.elapsed + (performance.now() - shown.at) / 1000 })
    }, soon * 1000)
  }
  mark(model, shown, running && !early)
  for (const editor of editors) {
    if (editor.getModel() !== model) continue
    makeRoom(editor, line)
    if (waits) cards.get(editor)?.wait()
    else sync(editor)
  }
}

function mark(model: monaco.editor.ITextModel, shown: Shown, running: boolean) {
  const { line } = shown
  shown.decorations = model.deltaDecorations(shown.decorations, line === null || line > model.getLineCount() ? [] : [{
    range: new monaco.Range(line, 1, line, 1),
    options: {
      // Left of the line's number; a column of its own would move the code
      // of every file. A long number leaves it less room.
      marginClassName: `run-mark ${running ? 'run-stop' : 'run-play'}${line > 99 ? ' run-close-by' : ''}`,
      lineNumberHoverMessage: { value: running ? 'Stop' : 'Run This File' },
      stickiness: monaco.editor.TrackedRangeStickiness.NeverGrowsWhenTypingAtEdges,
    },
  }])
}

/** Room for the ▶ and a number of four digits or more. */
function makeRoom(editor: Editor, line: number | null) {
  const model = editor.getModel()
  const lines = model?.getLineCount() ?? 0
  editor.updateOptions({ lineNumbersMinChars: Math.max(line ?? 0, (model && others.get(model)) ?? 0) > 999 ? String(lines).length + 2 : 5 })
}

/** The last line with a mark that isn't this file's ▶: a test's. */
const others = new WeakMap<monaco.editor.ITextModel, number>()

export function needRoom(model: monaco.editor.ITextModel, line: number) {
  if ((others.get(model) ?? 0) === line) return
  others.set(model, line)
  for (const editor of editors) if (editor.getModel() === model) makeRoom(editor, files.get(model)?.line ?? null)
}

/** The file was closed. */
export function detach(model: monaco.editor.ITextModel) {
  clearTimeout(files.get(model)?.later)
  files.delete(model)
}

export function install(editor: Editor, send: Post) {
  post = send
  editors.add(editor)
  // Before the editor has it, which would pick the whole line.
  for (const type of ['pointerdown', 'mousedown'] as const) {
    editor.getContainerDomNode().addEventListener(type, (e) => {
      if (!(e.target as Element).closest?.('.run-mark')) return
      e.stopPropagation()
      e.preventDefault()
      const model = editor.getModel()
      const shown = model ? files.get(model) : undefined
      if (type === 'mousedown' && e.button === 0 && !e.ctrlKey && shown) post({ type: 'run', id: shown.id, action: shown.running ? 'stop' : 'run' })
    }, true)
  }
  editor.onDidChangeModel(() => {
    cards.get(editor)?.dispose()
    cards.delete(editor)
    const model = editor.getModel()
    makeRoom(editor, (model && files.get(model)?.line) ?? null)
    sync(editor, false)
  })
  editor.onDidChangeModelContent(() => cards.get(editor)?.follow())
  editor.onDidLayoutChange(() => cards.get(editor)?.layout())
  editor.onDidChangeConfiguration((e) => {
    if (e.hasChanged(monaco.editor.EditorOption.fontInfo) || e.hasChanged(monaco.editor.EditorOption.lineHeight)) cards.get(editor)?.layout()
  })
  editor.onDidScrollChange((e) => {
    if (e.scrollLeftChanged) cards.get(editor)?.shift(e.scrollLeft)
  })
  editor.onDidDispose(() => {
    cards.get(editor)?.dispose()
    cards.delete(editor)
    editors.delete(editor)
  })
}

/** Shows what there is for the file an editor has, or takes it away. A run
 * it didn't show before is moved to, unless only the file is new to it. */
function sync(editor: Editor, moves = true) {
  const model = editor.getModel()
  const shown = model ? files.get(model) : undefined
  let card = cards.get(editor)
  if (!shown?.output) {
    card?.close()
    cards.delete(editor)
    return
  }
  if (!card) cards.set(editor, card = new Card(editor))
  card.show(shown, shown.output, moves)
}

export function element(tag: string, className: string, text?: string) {
  const made = document.createElement(tag)
  made.className = className
  if (text !== undefined) made.textContent = text
  return made
}

export function icon(name: keyof typeof icons) {
  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg')
  svg.setAttribute('viewBox', '0 0 256 256')
  svg.setAttribute('aria-hidden', 'true')
  const path = document.createElementNS('http://www.w3.org/2000/svg', 'path')
  path.setAttribute('d', icons[name])
  svg.append(path)
  return svg
}

/** What a run printed, under the code of one editor. */
class Card {
  private node = element('div', 'run-zone')
  private card = element('div', 'run-card')
  private text = element('div', 'run-text')
  private side = element('div', 'run-side')
  private state = element('span', 'run-state')
  private time = element('span', 'run-time')
  private toTerminal = this.button('terminal', 'run-terminal')
  private again = this.button('run', 'run-again')
  private stop = this.button('stop', 'run-stop-button')
  private clear = this.button('clear', 'run-close')
  private zone: { id: string; view: monaco.editor.IViewZone & { afterLineNumber: number; heightInPx: number } } | null = null
  private id = ''
  private output: Output | null = null
  /** Each line as it was last drawn, to draw again only the ones that changed. */
  private drawn: string[] = []
  private clock: ReturnType<typeof setInterval> | undefined
  private asking: ReturnType<typeof setTimeout> | undefined
  private started = 0
  /** When it last had more to show. Until it has its size, it stays in view. */
  private changed = 0
  /** More than a line or two, with its buttons above rather than beside. A
   * run doesn't go back from that. */
  private tall = false
  private watch = new ResizeObserver(() => this.measure())
  /** Where the code was before it was moved to show this. */
  private back: { from: number; to: number } | null = null
  private wheeled = 0
  /** Where its text is scrolled to: its end, which it follows, or a place. It
   * is lost while the card is off screen, and put back after. */
  private scrolled: 'end' | number = 'end'

  constructor(private editor: Editor) {
    this.text.tabIndex = -1
    this.stop.append(element('i', ''), element('span', '', 'Stop'))
    this.again.append(icon('again'), element('span', '', 'Run Again'))
    this.toTerminal.append(icon('terminal'), element('span', ''))
    this.clear.append(icon('close'))
    this.clear.title = 'Close the output'
    this.clear.setAttribute('aria-label', 'Close the output')
    this.side.append(this.state, this.time, this.toTerminal, this.stop, this.again, this.clear)
    this.card.append(this.text, this.side)
    this.node.append(this.card)

    // The editor would take these for its text.
    for (const type of ['mousedown', 'pointerdown', 'dblclick', 'contextmenu'] as const) {
      this.node.addEventListener(type, (e) => e.stopPropagation())
    }
    this.node.addEventListener('mousedown', (e) => {
      // A button leaves the keyboard where it was; the text takes it, to be copied.
      if (!(e.target as HTMLElement).closest('.run-text')) e.preventDefault()
    })
    this.node.addEventListener('keydown', (e) => this.key(e))
    this.node.addEventListener('wheel', (e) => this.wheel(e), { passive: false })
    this.text.addEventListener('click', (e) => {
      const link = (e.target as HTMLElement).closest<HTMLElement>('[data-link]')
      if (link && getSelection()?.isCollapsed !== false) this.send('open', JSON.parse(link.dataset.link!) as Link)
    })
    this.text.addEventListener('scroll', () => {
      const { text } = this
      if (text.clientHeight) this.scrolled = text.scrollTop + text.clientHeight >= text.scrollHeight - 4 ? 'end' : text.scrollTop
    })
    this.watch.observe(this.card)
  }

  private button(action: string, className: string) {
    const made = element('button', className)
    made.addEventListener('click', () => {
      if (action === 'clear') this.goBack()
      this.send(action)
    })
    return made
  }

  private send(action: string, more: object = {}) {
    post({ type: 'run', id: this.id, action, ...more })
  }

  /** Run again: what the last run printed stays a moment, dimmed. */
  wait() {
    this.card.classList.add('run-before')
  }

  show(shown: Shown, output: Output, moves: boolean) {
    const isNew = this.output?.run !== output.run
    const wasRunning = this.output?.run === output.run && this.output.state === 'running'
    this.id = shown.id
    this.output = output
    this.started = shown.at - output.elapsed * 1000
    if (isNew) this.tall = false
    if (isNew || wasRunning) this.changed = performance.now()
    const running = output.state === 'running'

    this.card.className = `run-card run-${output.state}`
    this.state.textContent = output.state === 'failed'
      ? (output.code ?? -1) < 0 || output.note ? 'Couldn’t start' : `Failed with code ${output.code}`
      : output.state === 'stopped' ? 'Stopped' : output.stopping ? 'Stopping…' : ''
    this.stop.hidden = !running
    this.stop.toggleAttribute('disabled', output.stopping)
    this.again.hidden = this.clear.hidden = running
    // What it asks is answered there, and the rest of a lot is read there.
    this.toTerminal.hidden = !running && !output.cut
    this.stop.title = `Stop ${output.name}`
    this.again.title = `Run ${output.name} again (⌘R)`

    clearInterval(this.clock)
    this.tick()
    if (running) this.clock = setInterval(() => this.tick(), 100)

    // A program that asks something waits in the middle of a line, and is
    // answered in the terminal.
    clearTimeout(this.asking)
    const asks = (on: boolean) => {
      this.toTerminal.classList.toggle('run-asks', on)
      this.toTerminal.title = on ? 'Answer it in the terminal' : 'Show in the terminal'
      this.toTerminal.setAttribute('aria-label', this.toTerminal.title)
      this.toTerminal.lastElementChild!.textContent = on ? 'Type in Terminal' : ''
    }
    if (!running || !output.asks || !wasRunning) asks(false)
    if (running && output.asks) this.asking = setTimeout(() => asks(true), 700)

    const endedNow = !running && (isNew || wasRunning)
    if (isNew) this.scrolled = 'end'
    if (this.scrolled === 'end' && endedNow && output.state === 'failed' && opensWithError(output.lines)) this.scrolled = 0
    const { scrolled } = this
    this.draw(output)
    this.layout()
    this.scrolled = scrolled
    this.scroll()
    if (isNew && moves) this.bringIntoView()
  }

  private tick() {
    const { output } = this
    if (!output) return
    const seconds = output.state === 'running' ? (performance.now() - this.started) / 1000 : output.elapsed
    const label = duration(seconds)
    if (this.time.textContent !== label) this.time.textContent = label
    this.card.classList.toggle('run-early', output.state === 'running' && !output.stopping && seconds < soon)
  }

  private draw(output: Output) {
    const lines: { key: string; make: () => HTMLElement }[] = []
    const say = (className: string, text: string) => lines.push({ key: `${className} ${text}`, make: () => element('div', `run-line ${className}`, text) })
    if (output.cut) say('run-quiet', 'Only the end of it is here. The terminal has more.')
    // Its note says what the shell's one line does, better.
    if (!output.note || output.lines.length > 1) {
      for (const line of output.lines) lines.push({ key: JSON.stringify(line), make: () => this.line(line) })
    }
    if (output.note) say('run-note', output.note)
    if (!lines.length) say('run-quiet', output.state === 'running' ? 'Running…' : 'Nothing was printed.')
    lines.forEach(({ key, make }, at) => {
      if (this.drawn[at] === key) return
      const old = this.text.children[at]
      if (old) old.replaceWith(make())
      else this.text.append(make())
    })
    while (this.text.children.length > lines.length) this.text.lastElementChild!.remove()
    this.drawn = lines.map((line) => line.key)
  }

  private line(spans: Span[]) {
    const line = element('div', 'run-line')
    for (const piece of pieces(spans)) {
      const span = element('span', piece.link ? 'run-link' : '', piece.t)
      if (piece.link) {
        const { start: _, end: __, ...target } = piece.link
        span.dataset.link = JSON.stringify(target)
        span.title = 'url' in target ? 'Open in your browser' : 'Go to this line'
      }
      if (piece.c !== undefined) span.style.color = typeof piece.c === 'number' ? `var(--ansi-${piece.c})` : piece.c
      if (piece.b) span.style.fontWeight = '600'
      if (piece.f) span.style.opacity = '0.65'
      line.append(span)
    }
    // An empty line is as tall as the rest, and copied as one.
    if (!spans.length) line.append(document.createElement('br'))
    return line
  }

  /** Fits the card to the editor, whose width, text size or splits changed. */
  layout() {
    const { editor, output } = this
    if (!output || !editor.getModel()) return
    const info = editor.getLayoutInfo()
    const font = editor.getOption(monaco.editor.EditorOption.fontInfo)
    const lineHeight = editor.getOption(monaco.editor.EditorOption.lineHeight)
    const width = Math.max(info.width - info.contentLeft - 16, 120)
    const style = this.node.style
    style.setProperty('--run-font', font.fontFamily)
    style.setProperty('--run-size', `${font.fontSize}px`)
    style.setProperty('--run-line', `${lineHeight}px`)
    this.card.style.width = `${width}px`
    const narrow = width < 430
    const character = font.typicalHalfwidthCharacterWidth
    // The room its buttons take beside the text: with the state, the time.
    const side = (this.state.textContent?.length ?? 0) * 7 + (output.state === 'running' ? 170 : 210)
    if (narrow || rows(output.lines, Math.floor((width - 40 - side) / character), 3) > 2) this.tall = true
    this.card.classList.toggle('run-narrow', narrow)
    this.card.classList.toggle('run-tall', this.tall)
    // Never most of the editor: the code is what it is about.
    const most = Math.max(3, Math.min(mostRows, Math.floor((info.height * 0.6) / lineHeight) - 1))
    this.text.style.maxHeight = `${most * lineHeight}px`
    this.shift(editor.getScrollLeft())
    // A guess, until the card is on screen and can be measured.
    const text = lineHeight * rows(output.lines, Math.floor((width - 26 - (this.tall ? 0 : side)) / character), most)
    this.place(this.height() ?? (this.tall ? text + 30 : Math.max(text, 26)) + 21)
  }

  private scroll() {
    const { text, scrolled } = this
    if (text.clientHeight) text.scrollTop = scrolled === 'end' ? text.scrollHeight : scrolled
  }

  /** The card's own height, while it is on screen. */
  private height(): number | null {
    return this.card.isConnected && this.card.offsetHeight > 0 ? this.card.offsetHeight : null
  }

  private measure() {
    const height = this.height()
    if (height === null) return
    this.place(height)
    this.scroll()
  }

  private place(height: number) {
    const model = this.editor.getModel()
    if (!model) return
    const total = height + above + below
    const last = model.getLineCount()
    if (this.zone && this.zone.view.heightInPx === total && this.zone.view.afterLineNumber === last) return
    const wasSeen = this.zone !== null && this.bottom() <= this.viewBottom() + 2
    this.editor.changeViewZones((zones) => {
      if (this.zone) {
        this.zone.view.afterLineNumber = last
        this.zone.view.heightInPx = total
        zones.layoutZone(this.zone.id)
      } else {
        const view = { afterLineNumber: last, heightInPx: total, domNode: this.node, showInHiddenAreas: true }
        this.zone = { id: zones.addZone(view), view }
      }
    })
    // Its end stays in view as it grows.
    if (wasSeen && (this.output?.state === 'running' || performance.now() - this.changed < 1000)) this.reveal()
  }

  /** Lines were added or taken away: it stays under the last. */
  follow() {
    if (this.zone && this.zone.view.afterLineNumber !== this.editor.getModel()?.getLineCount()) {
      this.place(this.zone.view.heightInPx - above - below)
    }
  }

  /** It stays where it is while long lines of code move sideways. */
  shift(left: number) {
    this.card.style.transform = left ? `translateX(${left}px)` : ''
  }

  // MARK: - In view

  private bottom() {
    return this.editor.getContentHeight()
  }

  private viewBottom() {
    return this.editor.getScrollTop() + this.editor.getLayoutInfo().height
  }

  private bringIntoView() {
    const from = this.editor.getScrollTop()
    if (this.bottom() <= this.viewBottom() + 2) return
    // Run again from down here, × still goes back to where it first was.
    const first = this.back && Math.abs(this.back.to - from) < 4 ? this.back.from : from
    this.reveal()
    this.back = { from: first, to: this.editor.getScrollTop() }
  }

  private reveal() {
    const { editor } = this
    const wasAt = editor.getScrollTop()
    editor.setScrollTop(this.bottom() - editor.getLayoutInfo().height, monaco.editor.ScrollType.Immediate)
    if (this.back && Math.abs(this.back.to - wasAt) < 4) this.back.to = editor.getScrollTop()
  }

  /** Back to the code that was in view, unless it was scrolled since. */
  private goBack() {
    const { back, editor } = this
    this.back = null
    if (back && Math.abs(editor.getScrollTop() - back.to) < 4) editor.setScrollTop(back.from, monaco.editor.ScrollType.Immediate)
    if (this.node.contains(document.activeElement)) editor.focus()
  }

  // MARK: - Keys and scrolling

  private key(e: KeyboardEvent) {
    e.stopPropagation()
    if (e.key === 'Escape') {
      e.preventDefault()
      if (this.output?.state === 'running') return this.editor.focus()
      this.goBack()
      this.send('clear')
    } else if (e.key.toLowerCase() === 'a' && e.metaKey) {
      e.preventDefault()
      getSelection()?.selectAllChildren(this.text)
    }
  }

  private wheel(e: WheelEvent) {
    const { text } = this
    if (Math.abs(e.deltaX) > Math.abs(e.deltaY) || text.scrollHeight <= text.clientHeight + 1 || !text.contains(e.target as Node)) return
    const room = e.deltaY < 0 ? text.scrollTop > 0 : text.scrollTop + text.clientHeight < text.scrollHeight - 1
    if (room) this.wheeled = e.timeStamp
    // The end of a flick that reached the end doesn't go on to move the code.
    else if (e.timeStamp - this.wheeled < 150) {
      this.wheeled = e.timeStamp
      e.preventDefault()
    } else return
    e.stopPropagation()
  }

  /** Taken away, with the editor's model still there. */
  close() {
    this.goBack()
    this.dispose()
  }

  dispose() {
    clearInterval(this.clock)
    clearTimeout(this.asking)
    this.watch.disconnect()
    if (this.zone) this.editor.changeViewZones((zones) => zones.removeZone(this.zone!.id))
    this.zone = null
  }
}
