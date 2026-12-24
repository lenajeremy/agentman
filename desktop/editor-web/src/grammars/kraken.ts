// Copied from editors/vscode/syntaxes/kraken.tmLanguage.json in Kraken's repository.
import type { LanguageRegistration } from '@shikijs/core'

const kraken = {
  "scopeName": "source.kraken",
  "name": "kraken",
  "patterns": [
    {
      "include": "#comments"
    },
    {
      "include": "#strings"
    },
    {
      "include": "#declarations"
    },
    {
      "include": "#numbers"
    },
    {
      "include": "#keywords"
    },
    {
      "include": "#types"
    },
    {
      "include": "#calls"
    },
    {
      "include": "#fields"
    },
    {
      "include": "#operators"
    }
  ],
  "repository": {
    "comments": {
      "patterns": [
        {
          "name": "comment.line.double-slash.kraken",
          "match": "//.*$"
        },
        {
          "include": "#block-comment"
        }
      ]
    },
    "block-comment": {
      "name": "comment.block.kraken",
      "begin": "/\\*",
      "end": "\\*/",
      "patterns": [
        {
          "include": "#block-comment"
        }
      ]
    },
    "escape": {
      "patterns": [
        {
          "name": "constant.character.escape.kraken",
          "match": "\\\\(?:[nrt0\\\\\"']|u\\{[0-9A-Fa-f]{1,6}\\})"
        },
        {
          "name": "invalid.illegal.escape.kraken",
          "match": "\\\\."
        }
      ]
    },
    "strings": {
      "patterns": [
        {
          "name": "string.quoted.double.kraken",
          "begin": "\"",
          "end": "\"|$",
          "patterns": [
            {
              "include": "#escape"
            }
          ]
        },
        {
          "name": "string.quoted.single.kraken",
          "match": "'(?:\\\\(?:u\\{[0-9A-Fa-f]{1,6}\\}|.)|[^'\\\\])'"
        }
      ]
    },
    "declarations": {
      "patterns": [
        {
          "match": "\\b(?:(arena)\\s+)?(fn)\\s+([A-Za-z_]\\w*)",
          "captures": {
            "1": {
              "name": "storage.modifier.kraken"
            },
            "2": {
              "name": "storage.type.function.kraken"
            },
            "3": {
              "name": "entity.name.function.kraken"
            }
          }
        },
        {
          "match": "\\b(struct|enum)\\s+([A-Za-z_]\\w*)",
          "captures": {
            "1": {
              "name": "storage.type.kraken"
            },
            "2": {
              "name": "entity.name.type.kraken"
            }
          }
        }
      ]
    },
    "numbers": {
      "patterns": [
        {
          "name": "constant.numeric.kraken",
          "match": "\\b0(?:x[0-9A-Fa-f_]+?|b[01_]+|o[0-7_]+)(?:_?(?:int|isize|usize|float|[iu](?:8|16|32|64|128)|f(?:32|64)))?\\b"
        },
        {
          "name": "constant.numeric.kraken",
          "match": "(?<![\\w.])\\d[\\d_]*(?:\\.\\d[\\d_]*)?(?:[eE][+-]?\\d[\\d_]*)?(?:_?(?:int|isize|usize|float|[iu](?:8|16|32|64|128)|f(?:32|64)))?\\b"
        },
        {
          "name": "constant.numeric.kraken",
          "match": "(?<=\\.\\.)\\d[\\d_]*(?:_?(?:int|isize|usize|float|[iu](?:8|16|32|64|128)|f(?:32|64)))?\\b"
        }
      ]
    },
    "keywords": {
      "patterns": [
        {
          "name": "keyword.control.kraken",
          "match": "\\b(?:if|else|when|for|while|break|continue|return|fail|try|in)\\b"
        },
        {
          "name": "storage.type.kraken",
          "match": "\\b(?:struct|enum|fn|let)\\b"
        },
        {
          "name": "storage.modifier.kraken",
          "match": "\\b(?:mut|arena|fails)\\b"
        },
        {
          "name": "keyword.operator.word.kraken",
          "match": "\\b(?:new|as)\\b"
        },
        {
          "name": "constant.language.kraken",
          "match": "\\b(?:true|false|none)\\b"
        }
      ]
    },
    "types": {
      "patterns": [
        {
          "name": "support.type.primitive.kraken",
          "match": "\\b(?:int|i8|i16|i32|i64|i128|isize|u8|u16|u32|u64|u128|usize|float|f32|f64|char|bool|str|void)\\b(?!\\s*\\()"
        },
        {
          "name": "entity.name.type.kraken",
          "match": "\\b[A-Z]\\w*\\b"
        }
      ]
    },
    "calls": {
      "patterns": [
        {
          "name": "support.function.builtin.kraken",
          "match": "(?<!\\.)\\b(?:print|read_file|str)(?=\\s*\\()"
        },
        {
          "name": "entity.name.function.call.kraken",
          "match": "\\b[a-z_]\\w*(?=\\s*\\()"
        }
      ]
    },
    "fields": {
      "patterns": [
        {
          "match": "(?<!\\.)\\.\\s*([a-z_]\\w*)(?=\\s*\\()",
          "captures": {
            "1": {
              "name": "entity.name.function.member.kraken"
            }
          }
        },
        {
          "match": "(?<!\\.)\\.\\s*([a-z_]\\w*)",
          "captures": {
            "1": {
              "name": "variable.other.property.kraken"
            }
          }
        }
      ]
    },
    "operators": {
      "patterns": [
        {
          "name": "keyword.operator.kraken",
          "match": "->|\\.\\.|<<=?|>>=?|&&|\\|\\||[=!<>+\\-*/%&|^]=?|[~?]"
        }
      ]
    }
  }
} as unknown as LanguageRegistration

export default [kraken]
