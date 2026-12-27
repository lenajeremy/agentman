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
          "name": "comment.line.documentation.kraken",
          "match": "///.*$"
        },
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
    "formatted-value": {
      "contentName": "meta.embedded.line.kraken",
      "begin": "\\{",
      "beginCaptures": {
        "0": {
          "name": "punctuation.section.embedded.begin.kraken"
        }
      },
      "end": "\\}|$",
      "endCaptures": {
        "0": {
          "name": "punctuation.section.embedded.end.kraken"
        }
      },
      "patterns": [
        {
          "name": "constant.other.placeholder.kraken",
          "match": ":(?:\\.\\d+|0\\d+[xX]?|[xX])(?=\\})"
        },
        {
          "include": "#braces"
        },
        {
          "include": "#line-strings"
        },
        {
          "include": "$self"
        }
      ]
    },
    "braces": {
      "begin": "\\{",
      "end": "\\}|$",
      "patterns": [
        {
          "include": "#braces"
        },
        {
          "include": "$self"
        }
      ]
    },
    "strings": {
      "patterns": [
        {
          "name": "string.quoted.triple.formatted.kraken",
          "begin": "\\bf\"\"\"",
          "end": "\"\"\"",
          "patterns": [
            {
              "include": "#escape"
            },
            {
              "name": "constant.character.escape.kraken",
              "match": "\\{\\{|\\}\\}"
            },
            {
              "include": "#formatted-value"
            }
          ]
        },
        {
          "name": "string.quoted.triple.kraken",
          "begin": "\"\"\"",
          "end": "\"\"\"",
          "patterns": [
            {
              "include": "#escape"
            }
          ]
        },
        {
          "include": "#line-strings"
        }
      ]
    },
    "line-strings": {
      "patterns": [
        {
          "name": "string.quoted.double.formatted.kraken",
          "begin": "\\bf\"",
          "end": "\"|$",
          "patterns": [
            {
              "include": "#escape"
            },
            {
              "name": "constant.character.escape.kraken",
              "match": "\\{\\{|\\}\\}"
            },
            {
              "include": "#formatted-value"
            }
          ]
        },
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
          "match": "\\b(fn)\\s+([A-Za-z_]\\w*)",
          "captures": {
            "1": {
              "name": "storage.type.function.kraken"
            },
            "2": {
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
        },
        {
          "match": "^\\s*(?:(pub)\\s+)?(trait)\\s+([A-Za-z_]\\w*)(?=\\s*(?:[\\[{]|$))",
          "captures": {
            "1": {
              "name": "storage.modifier.kraken"
            },
            "2": {
              "name": "storage.type.kraken"
            },
            "3": {
              "name": "entity.name.type.kraken"
            }
          }
        },
        {
          "match": "^\\s*(impl)(?=\\s+[A-Za-z_][^:=(]*\\bfor\\b)",
          "captures": {
            "1": {
              "name": "storage.type.kraken"
            }
          }
        },
        {
          "match": "\\b(const)\\s+([A-Za-z_]\\w*)(?=\\s*(?::|=(?!=)))",
          "captures": {
            "1": {
              "name": "storage.type.kraken"
            },
            "2": {
              "name": "variable.other.constant.kraken"
            }
          }
        },
        {
          "match": "^\\s*(test)(?=\\s*\")",
          "captures": {
            "1": {
              "name": "storage.type.kraken"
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
          "match": "\\b(?:if|else|when|for|while|break|continue|return|fail|try|in|import|from(?=\\s*\"))\\b"
        },
        {
          "name": "storage.type.kraken",
          "match": "\\b(?:struct|enum|fn|let)\\b"
        },
        {
          "name": "storage.modifier.kraken",
          "match": "\\b(?:pub|mut|fails|auto(?=\\s+fn\\b)|from(?=\\s+(?!(?:as|in|else)\\b)[A-Za-z_]))\\b"
        },
        {
          "name": "variable.language.self.kraken",
          "match": "(?<!\\w)(?:(?<!\\.)|(?<=\\.\\.))self\\b"
        },
        {
          "name": "keyword.operator.word.kraken",
          "match": "\\b(?:as)\\b"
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
          "name": "variable.other.constant.kraken",
          "match": "\\b[A-Z][A-Z_][A-Z0-9_]*\\b(?!\\s*\\()"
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
          "match": "(?<!\\.)\\b(?:assert|print|read_file|replace|str)(?=\\s*\\()"
        },
        {
          "name": "entity.name.function.call.kraken",
          "match": "\\b[a-z_]\\w*(?=(?:\\[(?:[^\\[\\]()]|\\[(?:[^\\[\\]()]|\\[[^\\[\\]()]*\\])*\\])*\\])?\\s*\\()"
        }
      ]
    },
    "fields": {
      "patterns": [
        {
          "match": "(?<!\\.)\\.\\s*([a-z_]\\w*)(?=(?:\\[(?:[^\\[\\]()]|\\[(?:[^\\[\\]()]|\\[[^\\[\\]()]*\\])*\\])*\\])?\\s*\\()",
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
