/**
 * What a run printed, taken apart: where its links are, how tall it is, and
 * how long it took. Apart from the page, so it can be tested without one.
 */

export interface Span {
  t: string
  /** One of the terminal's 16 colours, or one of its own. */
  c?: number | string
  b?: boolean
  f?: boolean
}

export type Link = { start: number; end: number } & ({ url: string } | { path: string; line: number; column: number })

export interface Piece extends Span {
  link?: Link
}

const types = 'c|cc|cjs|cpp|css|cts|cxx|go|h|hh|hpp|html|java|js|json|jsx|kr|kt|lua|m|md|mjs|mm|mts|php|py|rb|rs|sh|sql|svelte|swift|toml|ts|tsx|txt|vue|yaml|yml|zsh|bash'
const place = new RegExp(`(?<![\\w./@-])((?:file://)?(?:\\.{0,2}/)?[\\w@.+\\-]+(?:/[\\w@.+\\-]+)*\\.(?:${types}))(?::(\\d+)(?::(\\d+))?|\\((\\d+)[,:](\\d+)\\))(?!\\w)`, 'g')
const python = /File "([^"<>]+)", line (\d+)/g
const page = /https?:\/\/[^\s"'<>`]+/g

/** The pages and the places in files a line names, first to last. */
export function links(text: string): Link[] {
  if (text.length > 2000) return []
  const found: Link[] = []
  const add = (link: Link) => {
    if (!found.some((other) => link.start < other.end && other.start < link.end)) found.push(link)
  }
  for (const match of text.matchAll(page)) {
    // The full stop after an address ends the sentence.
    let url = match[0].replace(/[.,;:!?]+$/, '')
    if (url.endsWith(')') && !url.includes('(')) url = url.slice(0, -1)
    add({ start: match.index, end: match.index + url.length, url })
  }
  for (const match of text.matchAll(python)) {
    add({ start: match.index + 6, end: match.index + 6 + match[1].length, path: match[1], line: Number(match[2]), column: 1 })
  }
  for (const match of text.matchAll(place)) {
    add({
      start: match.index, end: match.index + match[0].length, path: match[1].replace(/^file:\/\//, ''),
      line: Number(match[2] ?? match[4]), column: Number(match[3] ?? match[5] ?? 1),
    })
  }
  return found.sort((a, b) => a.start - b.start)
}

/** A line's spans, cut where its links start and end. */
export function pieces(line: Span[]): Piece[] {
  const all = links(line.map((span) => span.t).join(''))
  if (!all.length) return line
  const result: Piece[] = []
  let at = 0
  for (const span of line) {
    let from = 0
    while (from < span.t.length) {
      const here = at + from
      const link = all.find((l) => l.start <= here && here < l.end)
      const next = link ? link.end : Math.min(...all.filter((l) => l.start > here).map((l) => l.start), Infinity)
      const to = Math.min(span.t.length, next - at)
      result.push({ ...span, t: span.t.slice(from, to), ...(link ? { link } : {}) })
      from = to
    }
    at += span.t.length
  }
  return result
}

/** How many rows lines take, so many characters wide, counted up to `most`. */
export function rows(lines: Span[][], columns: number, most: number): number {
  let count = 0
  for (const line of lines) {
    let length = 0
    for (const span of line) length += span.t.length
    count += Math.max(1, Math.ceil(length / Math.max(columns, 1)))
    if (count >= most) return most
  }
  return count
}

/** Whether it opens with an error, as a compiler's does: the first is the one
 * to read, and the rest often come from it. A program that failed as it ran
 * says why at its end. */
export function opensWithError(lines: Span[][]): boolean {
  const first = lines[0]?.map((span) => span.t).join('') ?? ''
  return /^\s*(error\b|# [\w./-]+$|\S+?[:(]\d+([:,]\d+)?\)?:? (fatal )?error\b)/i.test(first)
}

/** "40 ms", "0.6 s", "42 s", "2 min 5 s". */
export function duration(seconds: number): string {
  if (seconds < 0.1) return `${Math.max(1, Math.round(seconds * 1000))} ms`
  if (seconds < 10) return `${(Math.floor(seconds * 10) / 10).toFixed(1)} s`
  if (seconds < 60) return `${Math.floor(seconds)} s`
  const minutes = Math.floor(seconds / 60)
  if (minutes < 60) return `${minutes} min ${Math.floor(seconds % 60)} s`
  return `${Math.floor(minutes / 60)} h ${minutes % 60} min`
}
