// Shiki's Markdown grammar, with a rule for Kraken's code blocks beside the
// ones it has for the languages it knows.
//
// The rule is built in, not injected (Shiki's `injectTo`): Shiki drops
// injected rules when it loads a grammar again, which it does whenever a
// language Markdown knows is loaded after it. The name and scope are its own
// because Shiki's Markdown can be there first, brought in by F#'s grammar.
import type { LanguageRegistration } from '@shikijs/core'
import shiki from '@shikijs/langs/markdown'
import kraken from './kraken'

const markdown = shiki.find((grammar) => grammar.name === 'markdown')!
const { fenced_code_block: blocks, fenced_code_block_markdown: inMarkdown } = markdown.repository as Record<string, any>

/** Like the grammar's own rules: ```kraken or ```kr, with or without words
 * after the name. */
const krakenBlock = {
  name: 'markup.fenced_code.block.markdown',
  begin: '(^|\\G)(\\s*)(`{3,}|~{3,})\\s*(?i:(kraken|kr)((\\s+|[,:?{])[^`]*)?$)',
  beginCaptures: {
    3: { name: 'punctuation.definition.markdown' },
    4: { name: 'fenced_code.block.language.markdown' },
    5: { name: 'fenced_code.block.language.attributes.markdown' },
  },
  // A closing fence may be longer than the one that opened the block, of
  // the same character.
  end: '(^|\\G)(\\2|\\s{0,3})(\\3(?:(?<=`)`*|(?<=~)~*))\\s*$',
  endCaptures: { 3: { name: 'punctuation.definition.markdown' } },
  patterns: [
    {
      // `while` ends the code at the closing fence even when a comment or a
      // string in it was left open.
      begin: '(^|\\G)(\\s*)(.*)',
      while: '(^|\\G)(?!\\s*([`~]{3,})\\s*$)',
      contentName: 'meta.embedded.block.kraken',
      patterns: [{ include: 'source.kraken' }],
    },
  ],
}

const withKraken = {
  ...markdown,
  name: 'agentman-markdown',
  scopeName: 'text.html.markdown.agentman',
  aliases: [],
  embeddedLangs: ['kraken'],
  repository: {
    ...markdown.repository,
    fenced_code_block: { ...blocks, patterns: [krakenBlock, ...blocks.patterns] },
    // A Markdown block in Markdown is this grammar again.
    fenced_code_block_markdown: JSON.parse(JSON.stringify(inMarkdown).replaceAll('"text.html.markdown"', '"$self"')),
  },
} as unknown as LanguageRegistration

export default [...kraken, withKraken]
