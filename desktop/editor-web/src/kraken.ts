// How Kraken is typed: what closes by itself, how a new line is indented, and
// a comment going on in the next line. From
// editors/vscode/language-configuration.json in Kraken's repository, but for
// three quotes, which quotes.ts closes.

import type * as monaco from 'monaco-editor'

// monaco.languages.IndentAction, which a test can't load.
const none = 0
const indent = 1

export const conf: monaco.languages.LanguageConfiguration = {
  comments: { lineComment: '//', blockComment: ['/*', '*/'] },
  brackets: [['{', '}'], ['[', ']'], ['(', ')']],
  autoClosingPairs: [
    { open: '{', close: '}' },
    { open: '[', close: ']' },
    { open: '(', close: ')' },
    { open: '"', close: '"', notIn: ['string', 'comment'] },
    { open: "'", close: "'", notIn: ['string', 'comment'] },
    { open: '/*', close: ' */', notIn: ['string'] },
  ],
  surroundingPairs: [
    { open: '{', close: '}' },
    { open: '[', close: ']' },
    { open: '(', close: ')' },
    { open: '"', close: '"' },
    { open: "'", close: "'" },
  ],
  indentationRules: {
    increaseIndentPattern:
      /^(?:[^"'/]|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)+'|\/\*(?:[^*/]|\*(?!\/)|\/(?!\*)|\/\*(?:[^*]|\*(?!\/))*\*\/)*\*\/|\/(?![/*]))*[{(\[](?:[^"'/{}()\[\]]|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)+'|\/\*(?:[^*/]|\*(?!\/)|\/(?!\*)|\/\*(?:[^*]|\*(?!\/))*\*\/)*\*\/|\/(?![/*]))*(?:\/\/.*|\/\*(?:[^*/]|\*(?!\/)|\/(?!\*)|\/\*(?:[^*]|\*(?!\/))*\*\/)*)?$/,
    decreaseIndentPattern: /^\s*[})\]]/,
  },
  onEnterRules: [
    { beforeText: /\S.*"""\s*$|f"""\s*$/, action: { indentAction: indent } },
    { beforeText: /^\s*\/\/\/.*\S/, afterText: /\S/, action: { indentAction: none, appendText: '/// ' } },
    { beforeText: /^\s*\/\/.*\S/, afterText: /\S/, action: { indentAction: none, appendText: '// ' } },
  ],
}
