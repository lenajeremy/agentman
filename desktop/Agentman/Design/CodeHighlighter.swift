import AppKit
import SwiftUI

/// Light syntax colouring for code: comments, strings, numbers, keywords and
/// type names, by the file's extension. One pass of one expression, so a
/// string inside a comment stays a comment.
enum CodeHighlighter {
    enum Token { case comment, string, number, keyword, type, function, property }

    struct Language: Sendable, Equatable {
        var keywords: Set<String>
        var types: Set<String> = []
        var lineComment: [String] = ["//"]
        var blockComment = true
        var hashComment = false
        var backtick = false
        var codeExpressions = true
        /// Words that are only the language's own in their place, as patterns.
        var phrases: [String] = []
        /// Text written f"…{value}…", with code inside its braces, and text
        /// over several lines in three quotes.
        var formattedText = false
        /// Stable key for regex caching so tokens(in:language:) skips sorting
        /// keywords and rebuilding the pattern string on every call.
        var cacheKey: String = ""

        static func == (lhs: Language, rhs: Language) -> Bool {
            if !lhs.cacheKey.isEmpty && !rhs.cacheKey.isEmpty {
                return lhs.cacheKey == rhs.cacheKey
            }
            return lhs.keywords == rhs.keywords
                && lhs.types == rhs.types
                && lhs.lineComment == rhs.lineComment
                && lhs.blockComment == rhs.blockComment
                && lhs.hashComment == rhs.hashComment
                && lhs.backtick == rhs.backtick
                && lhs.codeExpressions == rhs.codeExpressions
                && lhs.phrases == rhs.phrases
                && lhs.formattedText == rhs.formattedText
        }
    }

    private static let cachedLanguages: [String: Language] = {
        var map: [String: Language] = [:]
        func add(_ exts: [String], _ lang: Language) {
            for ext in exts { map[ext] = lang }
        }
        add(["swift"], Language(keywords: words("""
            let var func struct class enum protocol extension import return if else guard switch case default for in while repeat
            break continue throw throws rethrows try catch do async await actor init deinit self Self super nil true false some any
            static private fileprivate public internal open final override mutating nonisolated where as is inout defer
            """), cacheKey: "swift"))
        add(["go"], Language(keywords: words("""
            package import func return if else for range switch case default break continue go defer select chan map struct
            interface type var const nil true false fallthrough goto
            """), types: words("""
            string bool byte rune error any comparable int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 uintptr
            float32 float64 complex64 complex128
            """), backtick: true, cacheKey: "go"))
        add(["ts", "tsx", "js", "jsx", "mjs", "cjs", "mts", "cts"], Language(keywords: words("""
            const let var function return if else for while do switch case default break continue new class extends super this
            import export from as async await try catch finally throw typeof instanceof in of null undefined true false void
            interface type enum implements public private protected readonly static yield delete
            """), types: words("""
            string number boolean unknown never any bigint symbol object
            """), backtick: true, cacheKey: "js"))
        add(["py"], Language(keywords: words("""
            def class return if elif else for while in not and or is import from as with try except finally raise pass break
            continue lambda yield global nonlocal None True False async await assert del
            """), lineComment: [], blockComment: false, hashComment: true, cacheKey: "py"))
        add(["rs"], Language(keywords: words("""
            fn let mut const static struct enum impl trait pub use mod crate self Self super return if else match for in while loop
            break continue move ref as where async await dyn unsafe true false type
            """), cacheKey: "rs"))
        add(["kr"], Language(keywords: words("""
            fn struct enum let mut pub const import as in if else when for while break continue return fails fail try self
            true false none
            """), types: words("""
            int i8 i16 i32 i64 i128 isize u8 u16 u32 u64 u128 usize float f32 f64 char bool str void
            """), phrases: [
                #"test(?=\s*")"#, #"from(?=\s*"|\s+(?!(?:as|in|else)\b)[A-Za-z_])"#, #"auto(?=\s+fn\b)"#,
                #"trait(?=\s+[A-Z])"#, #"impl(?=\s+[A-Za-z_][^:=(\n]*\bfor\b)"#,
            ], formattedText: true, cacheKey: "kr"))
        add(["java", "kt", "kts", "scala"], Language(keywords: words("""
            class interface object fun val var public private protected internal static final abstract override return if else when
            for while do switch case default break continue new this super import package try catch finally throw null true false
            void extends implements
            """), cacheKey: "java"))
        add(["c", "h", "cpp", "cc", "hpp", "m", "mm"], Language(keywords: words("""
            int char float double void long short unsigned signed const static struct union enum typedef return if else for while do
            switch case default break continue sizeof include define ifdef ifndef endif class public private protected namespace
            template typename new delete nullptr true false auto
            """), cacheKey: "c"))
        add(["rb"], Language(keywords: words("""
            def class module end return if elsif else unless while until for in do begin rescue ensure yield self nil true false and
            or not require
            """), lineComment: [], blockComment: false, hashComment: true, cacheKey: "rb"))
        add(["sh", "bash", "zsh"], Language(keywords: words("""
            if then else elif fi for in do done while until case esac function return export local set echo exit
            """), lineComment: [], blockComment: false, hashComment: true, cacheKey: "sh"))
        add(["yaml", "yml", "toml"], Language(keywords: words("true false null yes no"), lineComment: [], blockComment: false, hashComment: true, codeExpressions: false, cacheKey: "yaml"))
        add(["json"], Language(keywords: words("true false null"), lineComment: [], blockComment: false, codeExpressions: false, cacheKey: "json"))
        add(["css", "scss"], Language(keywords: words("important media import"), lineComment: [], blockComment: true, codeExpressions: false, cacheKey: "css"))
        add(["sql"], Language(keywords: words("""
            select from where insert into values update set delete create table index drop alter join left right inner outer on and
            or not null as order by group having limit primary key references
            """), lineComment: ["--"], blockComment: true, cacheKey: "sql"))
        return map
    }()

    private static let dockerLanguage = Language(
        keywords: words("FROM RUN COPY ADD CMD ENTRYPOINT ENV WORKDIR EXPOSE ARG"),
        lineComment: [], blockComment: false, hashComment: true, cacheKey: "docker"
    )

    static func language(for path: String) -> Language? {
        let ext = (path as NSString).pathExtension.lowercased()
        if let cached = cachedLanguages[ext] { return cached }
        let name = (path as NSString).lastPathComponent.lowercased()
        if name == "dockerfile" || name == "makefile" { return dockerLanguage }
        return nil
    }

    private static func words(_ text: String) -> Set<String> {
        Set(text.split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init))
    }

    /// Guarded by lock.
    nonisolated(unsafe) private static var expressions: [String: NSRegularExpression] = [:]
    private static let lock = NSLock()

    private static func expression(for language: Language) -> NSRegularExpression? {
        if !language.cacheKey.isEmpty {
            lock.lock()
            let hit = expressions[language.cacheKey]
            lock.unlock()
            if let hit { return hit }
        }
        var comment: [String] = language.lineComment.map { NSRegularExpression.escapedPattern(for: $0) + "[^\\n]*" }
        if language.hashComment { comment.append("#[^\\n]*") }
        if language.blockComment { comment.append("/\\*[\\s\\S]*?\\*/") }
        var strings = [#""(?:\\.|[^"\\\n])*""#, #"'(?:\\.|[^'\\\n])*'"#]
        if language.backtick { strings.append("`[^`]*`") }
        if language.formattedText {
            // A value can have text of its own: f"{ages["Ada"]}".
            strings = [#"(?:\bf)?"""[\s\S]*?(?:"""|\z)"#,
                       #"\bf"(?>\\.|\{\{|\{(?>[^{}"\n]|"(?:\\.|[^"\\\n])*+")*+\}|[^"\\\n])*+""#] + strings
        }
        let keywords = (language.keywords.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)) + language.phrases)
            .joined(separator: "|")
        let builtinTypes = language.types.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        var pattern = ""
        if !comment.isEmpty { pattern += "(?<comment>" + comment.joined(separator: "|") + ")|" }
        pattern += "(?<string>" + strings.joined(separator: "|") + ")"
        pattern += "|(?<number>\\b\\d[\\d_]*(?:\\.\\d+)?\\b)"
        if !keywords.isEmpty { pattern += "|(?<keyword>(?<!\\.)\\b(?:" + keywords + ")\\b)" }
        if language.codeExpressions {
            pattern += "|(?<function>(?<=\\.)[A-Za-z_][A-Za-z0-9_]*(?=\\()|\\b[a-z_][A-Za-z0-9_]*(?=\\())"
            pattern += "|(?<property>(?<=\\.)[a-z_][A-Za-z0-9_]*\\b)"
        }
        if !builtinTypes.isEmpty {
            pattern += "|(?<type>\\b[A-Z][A-Za-z0-9]+\\b|(?<!\\.)\\b(?:" + builtinTypes + ")\\b)"
        } else {
            pattern += "|(?<type>\\b[A-Z][A-Za-z0-9]+\\b)"
        }

        let key = language.cacheKey.isEmpty ? pattern : language.cacheKey
        lock.lock()
        defer { lock.unlock() }
        if let cached = expressions[key] { return cached }
        guard let made = try? NSRegularExpression(pattern: pattern) else { return nil }
        expressions[key] = made
        return made
    }

    private static let tokenGroups: [(String, Token)] = [
        ("comment", .comment), ("string", .string), ("number", .number),
        ("keyword", .keyword), ("function", .function), ("property", .property), ("type", .type),
    ]

    /// Where each kind of token is in text.
    static func tokens(in text: String, language: Language) -> [(NSRange, Token)] {
        let whole = NSRange(location: 0, length: (text as NSString).length)
        return tokens(in: text, range: whole, language: language)
    }

    private static func tokens(in text: String, range whole: NSRange, language: Language) -> [(NSRange, Token)] {
        guard let expression = expression(for: language) else { return [] }
        var found: [(NSRange, Token)] = []
        for match in expression.matches(in: text, range: whole) {
            for (name, token) in tokenGroups {
                let range = match.range(withName: name)
                if range.location != NSNotFound {
                    if token == .string, language.formattedText, (text as NSString).character(at: range.location) == 0x66 {
                        found += formatted(text, range, language)
                    } else {
                        found.append((range, token))
                    }
                    break
                }
            }
        }
        return found
    }

    /// f"total {sum:03}": the words as text, and what is in braces as code.
    private static func formatted(_ text: String, _ range: NSRange, _ language: Language) -> [(NSRange, Token)] {
        let units = text as NSString
        let (open, close, quote, slash): (unichar, unichar, unichar, unichar) = (0x7B, 0x7D, 0x22, 0x5C)
        var found: [(NSRange, Token)] = []
        var start = range.location, at = start
        let end = NSMaxRange(range)
        func next(_ index: Int) -> unichar { index + 1 < end ? units.character(at: index + 1) : 0 }
        while at < end {
            let unit = units.character(at: at)
            if unit == slash || unit == open && next(at) == open || unit == close && next(at) == close {
                at += 2
                continue
            }
            guard unit == open else {
                at += 1
                continue
            }
            // To the brace that closes it, over text and braces inside it.
            var depth = 0, quoted = false, stop = at
            while stop < end {
                let unit = units.character(at: stop)
                if quoted, unit == slash { stop += 1 } else if unit == quote { quoted.toggle() }
                else if !quoted, unit == open { depth += 1 }
                else if !quoted, unit == close {
                    depth -= 1
                    if depth == 0 { break }
                }
                stop += 1
            }
            guard stop < end else { break }
            found.append((NSRange(location: start, length: at - start), .string))
            found.append((NSRange(location: at, length: 1), .keyword))
            found += tokens(in: text, range: NSRange(location: at + 1, length: stop - at - 1), language: language)
            found.append((NSRange(location: stop, length: 1), .keyword))
            start = stop + 1
            at = start
        }
        found.append((NSRange(location: start, length: end - start), .string))
        return found
    }

    private static let commentColor = NSColor(Palette.codeComment)
    private static let stringColor = NSColor(Palette.codeString)
    private static let numberColor = NSColor(Palette.codeNumber)
    private static let keywordColor = NSColor(Palette.codeKeyword)
    private static let typeColor = NSColor(Palette.codeType)
    private static let functionColor = NSColor(Palette.codeFunction)
    private static let propertyColor = NSColor(Palette.codeProperty)

    static func color(_ token: Token) -> NSColor {
        switch token {
        case .comment: commentColor
        case .string: stringColor
        case .number: numberColor
        case .keyword: keywordColor
        case .type: typeColor
        case .function: functionColor
        case .property: propertyColor
        }
    }

    static func swiftUIColor(_ token: Token) -> Color {
        switch token {
        case .comment: Palette.codeComment
        case .string: Palette.codeString
        case .number: Palette.codeNumber
        case .keyword: Palette.codeKeyword
        case .type: Palette.codeType
        case .function: Palette.codeFunction
        case .property: Palette.codeProperty
        }
    }
}
