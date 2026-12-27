// Text over several lines in Kraken: `"""` typed closes itself, and Enter
// between the two puts the closing one on a line of its own, where Kraken
// needs it. Monaco's own closing pairs can't: they look at the two quotes
// typed before the third, and take it to end a text.

import * as monaco from 'monaco-editor'

const quotes = '"""'

/** What the editor has and its types leave out: called after each key typed. */
type Typed = { onDidType(then: (typed: string) => void): monaco.IDisposable }

export function closeBlocks(editor: monaco.editor.IStandaloneCodeEditor) {
  ;(editor as unknown as Typed).onDidType((typed) => {
    const model = editor.getModel()
    if ((typed !== '"' && typed !== '\n') || model?.getLanguageId() !== 'kraken') return
    if (editor.getOption(monaco.editor.EditorOption.autoClosingQuotes) === 'never') return
    const at = editor.getSelections()?.length === 1 ? editor.getPosition() : null
    if (!at) return
    const line = model.getLineContent(at.lineNumber)
    const before = line.slice(0, at.column - 1)
    const after = line.slice(at.column - 1)
    /** Whether the last `"""` up to here begins a text. */
    const opens = () => model.getValueInRange(new monaco.Range(1, 1, at.lineNumber, at.column)).split(quotes).length % 2 === 0
    const put = (text: string, over = 0) => {
      editor.executeEdits('quotes', [{ range: new monaco.Range(at.lineNumber, at.column, at.lineNumber, at.column + over), text }], [
        new monaco.Selection(at.lineNumber, at.column, at.lineNumber, at.column),
      ])
    }
    if (typed === '\n') {
      if (after.trim() === quotes && /"""\s*$/.test(model.getLineContent(at.lineNumber - 1)) && opens()) put('\n' + before)
    } else if (/(^|[^"])"""$/.test(before)) {
      if (!opens()) {
        // Closed by hand: the one put there to close it goes.
        if (after.startsWith(quotes)) put('', quotes.length)
      } else if (/^[\s)\]},;]*$/.test(after)) {
        put(quotes)
      }
    } else if (/(^|[^"])"{6}$/.test(before) && after.startsWith(quotes)) {
      put('', quotes.length)
    }
  })
}
