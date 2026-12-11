import type { DiffRow } from "./diff";
import type { Palette } from "./theme";

export type CodeToken =
  | "comment"
  | "string"
  | "number"
  | "keyword"
  | "function"
  | "property"
  | "type";

export type CodeSpan = {
  text: string;
  token?: CodeToken;
  changed?: boolean;
  spotlight?: boolean;
};

type LanguageDef = {
  cacheKey: string;
  keywords: string[];
  types?: string[];
  lineComment?: string[];
  blockComment?: boolean;
  hashComment?: boolean;
  backtick?: boolean;
  codeExpressions?: boolean;
};

const words = (text: string): string[] =>
  text
    .trim()
    .split(/\s+/)
    .filter(Boolean);

const escapeRegex = (s: string): string => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

const LANGUAGES: Record<string, LanguageDef> = {};

function register(exts: string[], def: LanguageDef) {
  for (const ext of exts) {
    LANGUAGES[ext] = def;
  }
}

register(["swift"], {
  cacheKey: "swift",
  keywords: words(`
    let var func struct class enum protocol extension import return if else guard switch case default for in while repeat
    break continue throw throws rethrows try catch do async await actor init deinit self Self super nil true false some any
    static private fileprivate public internal open final override mutating nonisolated where as is inout defer
  `),
});

register(["go"], {
  cacheKey: "go",
  keywords: words(`
    package import func return if else for range switch case default break continue go defer select chan map struct
    interface type var const nil true false fallthrough goto
  `),
  types: words(`
    string bool byte rune error any comparable int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 uintptr
    float32 float64 complex64 complex128
  `),
  backtick: true,
});

register(["ts", "tsx", "js", "jsx", "mjs", "cjs", "mts", "cts"], {
  cacheKey: "js",
  keywords: words(`
    const let var function return if else for while do switch case default break continue new class extends super this
    import export from as async await try catch finally throw typeof instanceof in of null undefined true false void
    interface type enum implements public private protected readonly static yield delete
  `),
  types: words("string number boolean unknown never any bigint symbol object"),
  backtick: true,
});

register(["py"], {
  cacheKey: "py",
  keywords: words(`
    def class return if elif else for while in not and or is import from as with try except finally raise pass break
    continue lambda yield global nonlocal None True False async await assert del
  `),
  lineComment: [],
  blockComment: false,
  hashComment: true,
});

register(["rs"], {
  cacheKey: "rs",
  keywords: words(`
    fn let mut const static struct enum impl trait pub use mod crate self Self super return if else match for in while loop
    break continue move ref as where async await dyn unsafe true false type
  `),
});

register(["java", "kt", "kts", "scala"], {
  cacheKey: "java",
  keywords: words(`
    class interface object fun val var public private protected internal static final abstract override return if else when
    for while do switch case default break continue new this super import package try catch finally throw null true false
    void extends implements
  `),
});

register(["c", "h", "cpp", "cc", "hpp", "m", "mm"], {
  cacheKey: "c",
  keywords: words(`
    int char float double void long short unsigned signed const static struct union enum typedef return if else for while do
    switch case default break continue sizeof include define ifdef ifndef endif class public private protected namespace
    template typename new delete nullptr true false auto
  `),
});

register(["rb"], {
  cacheKey: "rb",
  keywords: words(`
    def class module end return if elsif else unless while until for in do begin rescue ensure yield self nil true false and
    or not require
  `),
  lineComment: [],
  blockComment: false,
  hashComment: true,
});

register(["sh", "bash", "zsh"], {
  cacheKey: "sh",
  keywords: words(
    "if then else elif fi for in do done while until case esac function return export local set echo exit",
  ),
  lineComment: [],
  blockComment: false,
  hashComment: true,
});

register(["yaml", "yml", "toml"], {
  cacheKey: "yaml",
  keywords: words("true false null yes no"),
  lineComment: [],
  blockComment: false,
  hashComment: true,
  codeExpressions: false,
});

register(["json"], {
  cacheKey: "json",
  keywords: words("true false null"),
  lineComment: [],
  blockComment: false,
  codeExpressions: false,
});

register(["css", "scss"], {
  cacheKey: "css",
  keywords: words("important media import"),
  codeExpressions: false,
});

register(["sql"], {
  cacheKey: "sql",
  keywords: words(`
    select from where insert into values update set delete create table index drop alter join left right inner outer on and
    or not null as order by group having limit primary key references
  `),
  lineComment: ["--"],
});

const DOCKER_LANGUAGE: LanguageDef = {
  cacheKey: "docker",
  keywords: words("FROM RUN COPY ADD CMD ENTRYPOINT ENV WORKDIR EXPOSE ARG"),
  lineComment: [],
  blockComment: false,
  hashComment: true,
  codeExpressions: false,
};

const regexCache = new Map<string, RegExp>();

export function languageForPath(path: string): LanguageDef | null {
  const base = path.split("/").pop()?.toLowerCase() ?? "";
  if (base === "dockerfile" || base === "makefile") return DOCKER_LANGUAGE;
  const dot = base.lastIndexOf(".");
  if (dot < 0) return null;
  const ext = base.slice(dot + 1);
  return LANGUAGES[ext] ?? null;
}

function expressionFor(lang: LanguageDef): RegExp {
  const cached = regexCache.get(lang.cacheKey);
  if (cached) return cached;

  const comments: string[] = [];
  for (const prefix of lang.lineComment ?? ["//"]) {
    comments.push(`${escapeRegex(prefix)}[^\\n]*`);
  }
  if (lang.hashComment) comments.push("#[^\\n]*");
  if (lang.blockComment !== false) comments.push("/\\*[\\s\\S]*?\\*/");

  const strings = ['"(?:\\\\.|[^"\\\\\\n])*"', "'(?:\\\\.|[^'\\\\\\n])*'"];
  if (lang.backtick) strings.push("`[^`]*`");

  const sortedKeywords = [...lang.keywords]
    .sort((a, b) => b.length - a.length)
    .map(escapeRegex)
    .join("|");
  const sortedTypes = [...(lang.types ?? [])]
    .sort((a, b) => b.length - a.length)
    .map(escapeRegex)
    .join("|");

  const parts: string[] = [];
  if (comments.length > 0) parts.push(`(?<comment>${comments.join("|")})`);
  parts.push(`(?<string>${strings.join("|")})`);
  parts.push("(?<number>\\b\\d[\\d_]*(?:\\.\\d+)?\\b)");
  if (sortedKeywords) {
    parts.push(`(?<keyword>(?<!\\.)\\b(?:${sortedKeywords})\\b)`);
  }
  if (lang.codeExpressions !== false) {
    parts.push("(?<function>(?<=\\.)[A-Za-z_][A-Za-z0-9_]*(?=\\()|\\b[a-z_][A-Za-z0-9_]*(?=\\())");
    parts.push("(?<property>(?<=\\.)[a-z_][A-Za-z0-9_]*\\b)");
  }
  if (sortedTypes) {
    parts.push(`(?<type>\\b[A-Z][A-Za-z0-9]+\\b|(?<!\\.)\\b(?:${sortedTypes})\\b)`);
  } else {
    parts.push("(?<type>\\b[A-Z][A-Za-z0-9]+\\b)");
  }

  const compiled = new RegExp(parts.join("|"), "g");
  regexCache.set(lang.cacheKey, compiled);
  return compiled;
}

const TOKEN_ORDER: CodeToken[] = [
  "comment",
  "string",
  "number",
  "keyword",
  "function",
  "property",
  "type",
];

/**
 * Splits a single line of code into styled spans combining syntax highlighting,
 * optional inline word-diff highlight range, and optional spotlight match.
 */
export function highlightCodeLine(
  text: string,
  path: string,
  opts?: {
    changed?: { start: number; end: number };
    spotlight?: string;
  },
): CodeSpan[] {
  if (!text) return [];
  const len = text.length;
  const lang = len <= 1500 ? languageForPath(path) : null;

  const tokenRanges: Array<{ start: number; end: number; token: CodeToken }> = [];
  if (lang) {
    const re = expressionFor(lang);
    re.lastIndex = 0;
    let m: RegExpExecArray | null;
    while ((m = re.exec(text)) !== null) {
      if (m[0].length === 0) {
        re.lastIndex++;
        continue;
      }
      const groups = m.groups;
      if (!groups) continue;
      for (const kind of TOKEN_ORDER) {
        if (groups[kind] !== undefined) {
          tokenRanges.push({ start: m.index, end: m.index + m[0].length, token: kind });
          break;
        }
      }
    }
  }

  let spotlightRange: { start: number; end: number } | null = null;
  if (opts?.spotlight) {
    const idx = text.toLowerCase().indexOf(opts.spotlight.toLowerCase());
    if (idx >= 0) {
      spotlightRange = { start: idx, end: idx + opts.spotlight.length };
    }
  }

  const changedRange =
    opts?.changed && opts.changed.start >= 0 && opts.changed.end > opts.changed.start
      ? { start: Math.min(opts.changed.start, len), end: Math.min(opts.changed.end, len) }
      : null;

  // Fast path: plain text with no syntax tokens, word diff, or spotlight.
  if (tokenRanges.length === 0 && !changedRange && !spotlightRange) {
    return [{ text }];
  }

  // Collect all unique split boundaries.
  const cuts = new Set<number>([0, len]);
  for (const r of tokenRanges) {
    cuts.add(r.start);
    cuts.add(r.end);
  }
  if (changedRange) {
    cuts.add(changedRange.start);
    cuts.add(changedRange.end);
  }
  if (spotlightRange) {
    cuts.add(spotlightRange.start);
    cuts.add(spotlightRange.end);
  }
  const sortedCuts = [...cuts].sort((a, b) => a - b);

  const out: CodeSpan[] = [];
  let tokenIdx = 0;
  for (let i = 0; i < sortedCuts.length - 1; i++) {
    const start = sortedCuts[i];
    const end = sortedCuts[i + 1];
    if (end <= start) continue;
    while (tokenIdx < tokenRanges.length && tokenRanges[tokenIdx].end <= start) {
      tokenIdx++;
    }
    const token =
      tokenIdx < tokenRanges.length && tokenRanges[tokenIdx].start <= start && tokenRanges[tokenIdx].end >= end
        ? tokenRanges[tokenIdx].token
        : undefined;
    const changed = Boolean(changedRange && start >= changedRange.start && end <= changedRange.end);
    const spotlight = Boolean(spotlightRange && start >= spotlightRange.start && end <= spotlightRange.end);
    const slice = text.slice(start, end);
    const prev = out[out.length - 1];
    if (prev && prev.token === token && Boolean(prev.changed) === changed && Boolean(prev.spotlight) === spotlight) {
      prev.text += slice;
    } else {
      const span: CodeSpan = { text: slice };
      if (token) span.token = token;
      if (changed) span.changed = true;
      if (spotlight) span.spotlight = true;
      out.push(span);
    }
  }
  return out;
}

const isWordChar = (ch: string): boolean => /[A-Za-z0-9_]/.test(ch);

function widenWordRange(start: number, end: number, text: string): { start: number; end: number } {
  if (end <= start) return { start, end };
  let s = start;
  let e = end;
  while (s > 0 && isWordChar(text[s - 1]) && isWordChar(text[s])) s--;
  while (e < text.length && isWordChar(text[e - 1]) && isWordChar(text[e])) e++;
  return { start: s, end: e };
}

/**
 * Computes word-level diff ranges between a paired removed line and added line
 * (matching desktop/Agentman/Design/DiffLayout.swift's changedWords).
 */
export function changedWordRanges(
  oldText: string,
  newText: string,
): [{ start: number; end: number } | null, { start: number; end: number } | null] {
  if (oldText.length > 1500 || newText.length > 1500) return [null, null];
  let prefix = 0;
  while (prefix < oldText.length && prefix < newText.length && oldText[prefix] === newText[prefix]) {
    prefix++;
  }
  let suffix = 0;
  while (
    suffix < oldText.length - prefix &&
    suffix < newText.length - prefix &&
    oldText[oldText.length - 1 - suffix] === newText[newText.length - 1 - suffix]
  ) {
    suffix++;
  }
  const shared = prefix + suffix;
  const maxLen = Math.max(oldText.length, newText.length, 1);
  if (shared === 0 || shared / maxLen < 0.3) return [null, null];
  const was = widenWordRange(prefix, oldText.length - suffix, oldText);
  const now = widenWordRange(prefix, newText.length - suffix, newText);
  return [was.end > was.start ? was : null, now.end > now.start ? now : null];
}

/** Pairs consecutive remove/add runs inside a hunk and returns per-row changed ranges. */
export function pairHunkChangedWords(
  rows: DiffRow[],
  transform?: (text: string) => string,
): Map<number, { start: number; end: number }> {
  const out = new Map<number, { start: number; end: number }>();
  let i = 0;
  while (i < rows.length) {
    if (rows[i].kind !== "remove") {
      i++;
      continue;
    }
    const removes: number[] = [];
    while (i < rows.length && rows[i].kind === "remove") {
      removes.push(i);
      i++;
    }
    const adds: number[] = [];
    while (i < rows.length && rows[i].kind === "add") {
      adds.push(i);
      i++;
    }
    const pairs = Math.min(removes.length, adds.length);
    for (let p = 0; p < pairs; p++) {
      const rIdx = removes[p];
      const aIdx = adds[p];
      const oldText = transform ? transform(rows[rIdx].text) : rows[rIdx].text;
      const newText = transform ? transform(rows[aIdx].text) : rows[aIdx].text;
      const [was, now] = changedWordRanges(oldText, newText);
      if (was) out.set(rIdx, was);
      if (now) out.set(aIdx, now);
    }
  }
  return out;
}

export function tokenColor(token: CodeToken, palette: Palette): string {
  switch (token) {
    case "comment":
      return palette.codeComment;
    case "string":
      return palette.codeString;
    case "number":
      return palette.codeNumber;
    case "keyword":
      return palette.codeKeyword;
    case "function":
      return palette.codeFunction;
    case "property":
      return palette.codeProperty;
    case "type":
      return palette.codeType;
  }
}
