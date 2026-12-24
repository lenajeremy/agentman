import Foundation

/// What a program printed, as the lines a terminal would show: a progress
/// bar drawn over itself is one line, and colours are kept.
struct RunOutput: Equatable {
    struct Style: Equatable {
        /// One of the terminal's 16 colours, or one of its own.
        enum Ink: Equatable { case named(Int), own(UInt32) }

        var ink: Ink?
        var bold = false
        var faint = false
    }

    struct Span: Equatable {
        var text: String
        var style = Style()
    }

    /// At most this many lines are kept, the last ones. All of it is in the
    /// file's terminal.
    static let most = 400
    private static let widest = 2000

    /// Lines before the first one here are gone.
    private(set) var isCut = false

    private struct Cell { var character: Character; var style: Style }
    private enum Escape { case none, start, control, title, titleEnd, charset }

    private var rows: [[Cell]] = [[]]
    private var row = 0
    private var column = 0
    private var style = Style()
    private var escape = Escape.none
    private var parameters: [UInt8] = []
    /// The start of a character whose other bytes have yet to come.
    private var partial: [UInt8] = []

    static func == (a: RunOutput, b: RunOutput) -> Bool { a.lines == b.lines && a.isCut == b.isCut }

    /// Whether the last thing it printed was the start of a line, as a
    /// question is.
    var endsMidLine: Bool { column > 0 }

    /// The lines so far, without empty ones at either end.
    var lines: [[Span]] {
        var lines = rows.map { cells -> [Span] in
            var spans: [Span] = []
            var end = cells.count
            while end > 0, cells[end - 1].character == " " { end -= 1 }
            for cell in cells[..<end] {
                if spans.last?.style == cell.style { spans[spans.count - 1].text.append(cell.character) } else {
                    spans.append(Span(text: String(cell.character), style: cell.style))
                }
            }
            return spans
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        while lines.first?.isEmpty == true { lines.removeFirst() }
        return lines
    }

    /// More came than is worth reading: what is next starts afresh.
    mutating func skip() {
        self = RunOutput()
        isCut = true
    }

    /// As plain text.
    var text: String { lines.map { $0.map(\.text).joined() }.joined(separator: "\n") }

    mutating func read(_ bytes: some Sequence<UInt8>) {
        for byte in bytes { read(byte) }
    }

    private mutating func read(_ byte: UInt8) {
        switch escape {
        case .start:
            switch byte {
            case UInt8(ascii: "["): escape = .control; parameters = []
            case UInt8(ascii: "]"), UInt8(ascii: "P"), UInt8(ascii: "_"): escape = .title
            case UInt8(ascii: "("), UInt8(ascii: ")"): escape = .charset
            default: escape = .none
            }
        case .charset: escape = .none
        case .title: if byte == 0x07 { escape = .none } else if byte == 0x1B { escape = .titleEnd }
        case .titleEnd: escape = byte == UInt8(ascii: "\\") ? .none : .title
        case .control:
            if (0x40...0x7E).contains(byte) {
                escape = .none
                control(byte)
            } else if parameters.count < 64 {
                parameters.append(byte)
            }
        case .none:
            switch byte {
            case 0x1B: escape = .start
            case 0x0A: newLine()
            case 0x0D: column = 0
            case 0x08: column = max(0, column - 1)
            case 0x09: repeat { put(" ") } while column % 8 != 0 && column < Self.widest
            case 0x00..<0x20, 0x7F: break
            case 0x20..<0x7F: put(Character(UnicodeScalar(byte)))
            default: more(byte)
            }
        }
    }

    /// A character of more than one byte, a byte at a time.
    private mutating func more(_ byte: UInt8) {
        if byte & 0xC0 != 0x80 { partial = [] }
        partial.append(byte)
        let length = partial[0] >= 0xF0 ? 4 : partial[0] >= 0xE0 ? 3 : partial[0] >= 0xC0 ? 2 : 1
        guard partial.count >= length else { return }
        for character in String(decoding: partial, as: UTF8.self) {
            // An accent or an emoji's second half belongs to the one before.
            if let scalar = character.unicodeScalars.first, scalar.properties.isGraphemeExtend || scalar.value == 0x200D || scalar.properties.isEmojiModifier,
               column > 0, column <= rows[row].count {
                rows[row][column - 1].character = Character(String(rows[row][column - 1].character) + String(character))
            } else {
                put(character)
            }
        }
        partial = []
    }

    private mutating func put(_ character: Character) {
        guard column < Self.widest else { return }
        while rows[row].count < column { rows[row].append(Cell(character: " ", style: Style())) }
        let cell = Cell(character: character, style: style)
        if column < rows[row].count { rows[row][column] = cell } else { rows[row].append(cell) }
        column += 1
    }

    private mutating func newLine() {
        // A terminal's lines end with a return as well, which set the column.
        column = 0
        row += 1
        if row == rows.count { rows.append([]) }
        // Dropped many at a time: one by one would move the rest each line.
        if rows.count > Self.most + 100 {
            let extra = rows.count - Self.most
            rows.removeFirst(extra)
            row -= extra
            isCut = true
        }
    }

    private mutating func control(_ letter: UInt8) {
        // Private ones, "?25l", hide the cursor and the like.
        guard parameters.first.map({ (0x30...0x3B).contains($0) }) ?? true else { return }
        let numbers = String(decoding: parameters, as: UTF8.self).split(omittingEmptySubsequences: false) { $0 == ";" || $0 == ":" }.map { Int($0) ?? 0 }
        let count = min(max(numbers.first ?? 1, 1), Self.widest)
        switch letter {
        case UInt8(ascii: "m"): colour(numbers)
        case UInt8(ascii: "K"):
            switch numbers.first ?? 0 {
            case 0: if column < rows[row].count { rows[row].removeSubrange(column...) }
            case 2: rows[row] = []
            default: for at in 0..<min(column + 1, rows[row].count) { rows[row][at] = Cell(character: " ", style: Style()) }
            }
        case UInt8(ascii: "J"):
            if (numbers.first ?? 0) >= 2 {
                rows = [[]]
                (row, column, isCut) = (0, 0, false)
            } else if numbers.first ?? 0 == 0 {
                if column < rows[row].count { rows[row].removeSubrange(column...) }
                rows.removeSubrange((row + 1)...)
            }
        case UInt8(ascii: "A"): row = max(0, row - count)
        case UInt8(ascii: "F"): (row, column) = (max(0, row - count), 0)
        case UInt8(ascii: "B"), UInt8(ascii: "E"):
            row = min(rows.count - 1, row + count)
            if letter == UInt8(ascii: "E") { column = 0 }
        case UInt8(ascii: "C"): column = min(Self.widest, column + count)
        case UInt8(ascii: "D"): column = max(0, column - count)
        case UInt8(ascii: "G"): column = count - 1
        default: break
        }
    }

    private mutating func colour(_ numbers: [Int]) {
        var at = 0
        while at < max(numbers.count, 1) {
            let number = numbers.isEmpty ? 0 : numbers[at]
            switch number {
            case 0: style = Style()
            case 1: style.bold = true
            case 2: style.faint = true
            case 22: (style.bold, style.faint) = (false, false)
            case 30...37: style.ink = .named(number - 30)
            case 90...97: style.ink = .named(number - 82)
            case 39: style.ink = nil
            case 38, 48:
                // "38;5;n" or "38;2;r;g;b"; 48 is the ground's, passed over.
                let own = Array(numbers[(at + 1)...])
                var ink: Style.Ink?
                if own.first == 5, own.count >= 2 {
                    ink = Self.indexed(own[1])
                    at += 2
                } else if own.first == 2, own.count >= 4 {
                    ink = .own(own[1...3].reduce(0) { $0 << 8 | UInt32(min(max($1, 0), 255)) })
                    at += 4
                }
                if number == 38, let ink { style.ink = ink }
            default: break
            }
            at += 1
        }
    }

    /// One of a terminal's 256 colours.
    private static func indexed(_ index: Int) -> Style.Ink {
        switch index {
        case ..<16: return .named(max(index, 0))
        case 16..<232:
            let steps: [UInt32] = [0, 95, 135, 175, 215, 255]
            let cube = index - 16
            return .own(steps[cube / 36] << 16 | steps[cube / 6 % 6] << 8 | steps[cube % 6])
        default:
            let grey = UInt32(8 + 10 * (min(index, 255) - 232))
            return .own(grey << 16 | grey << 8 | grey)
        }
    }
}
