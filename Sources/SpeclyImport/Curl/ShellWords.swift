import Foundation
/// Splits a POSIX shell command line into words, as `sh` would before running it (no expansion).
///
/// Understood: single quotes (literal), double quotes (`\"`, `\\`, `\$`, `` \` `` and backslash-newline escaped),
/// ANSI-C quotes `$'...'` (as written by browsers' "Copy as cURL (bash)": `\n`, `\t`, `\r`, `\\`, `\'`, `\"`, `\xHH`,
/// `\uHHHH`, `\NNN` octal, `\e`, `\a`, `\b`, `\f`, `\v`), a backslash outside quotes escaping the next character, and
/// backslash-newline (or backslash-CRLF) continuing the line. An unquoted `|`, `;`, `&&`, `||` or `&` ends the command:
/// the rest is returned in ``Result/rest``.
struct ShellWords {
    struct Word: Equatable {
        var text: String
        /// True when any part of the word was quoted or escaped (so `'|'` is not an operator).
        var quoted: Bool
    }

    struct Result {
        var words: [Word]
        /// Text after a command separator, trimmed; nil when the line holds one command.
        var rest: String?
        /// The quote character left open at the end of the text, if any.
        var unterminatedQuote: Character?
    }

    static func split(_ text: String) -> Result {
        let chars = Array(text)
        var words: [Word] = []
        var current = ""
        var inWord = false
        var quoted = false
        var i = 0

        func finish() {
            if inWord { words.append(Word(text: current, quoted: quoted)) }
            current = ""
            inWord = false
            quoted = false
        }

        while i < chars.count {
            let c = chars[i]
            switch c {
            case "'":
                inWord = true; quoted = true
                i += 1
                while i < chars.count, chars[i] != "'" { current.append(chars[i]); i += 1 }
                if i >= chars.count { finish(); return Result(words: words, rest: nil, unterminatedQuote: "'") }
                i += 1
            case "$" where i + 1 < chars.count && chars[i + 1] == "'":
                inWord = true; quoted = true
                i += 2
                var closed = false
                while i < chars.count {
                    let d = chars[i]
                    if d == "'" { closed = true; i += 1; break }
                    if d == "\\", i + 1 < chars.count {
                        i += 1
                        i = ansiEscape(chars, at: i, into: &current)
                        continue
                    }
                    current.append(d)
                    i += 1
                }
                if !closed { finish(); return Result(words: words, rest: nil, unterminatedQuote: "'") }
            case "\"":
                inWord = true; quoted = true
                i += 1
                var closed = false
                while i < chars.count {
                    let d = chars[i]
                    if d == "\"" { closed = true; i += 1; break }
                    if d == "\\", i + 1 < chars.count {
                        let e = chars[i + 1]
                        if e == "\n" || e == "\r\n" { i += 2; continue }
                        if ["\"", "\\", "$", "`"].contains(e) { current.append(e); i += 2; continue }
                    }
                    current.append(d)
                    i += 1
                }
                if !closed { finish(); return Result(words: words, rest: nil, unterminatedQuote: "\"") }
            case "\\":
                if i + 1 < chars.count {
                    // Treat backslash followed by optional horizontal spaces/tabs and a newline as line continuation.
                    var k = i + 1
                    while k < chars.count && (chars[k] == " " || chars[k] == "\t") { k += 1 }
                    if k < chars.count && (chars[k] == "\n" || chars[k] == "\r\n") {
                        i = k + 1
                        continue
                    }
                    let e = chars[i + 1]
                    current.append(e)
                    inWord = true; quoted = true
                    i += 2
                } else {
                    i += 1
                }
            case " ", "\t", "\n", "\r", "\r\n":
                finish()
                i += 1
            case "|", ";", "&":
                finish()
                let rest = String(chars[i...]).trimmingLeading(of: "|;&")
                return Result(words: words, rest: rest.isEmpty ? nil : rest, unterminatedQuote: nil)
            default:
                current.append(c)
                inWord = true
                i += 1
            }
        }
        finish()
        return Result(words: words, rest: nil, unterminatedQuote: nil)
    }

    /// Reads one escape after a backslash inside `$'...'`, starting at the character after the backslash.
    private static func ansiEscape(_ chars: [Character], at start: Int, into out: inout String) -> Int {
        var i = start
        let e = chars[i]
        func hex(_ maxDigits: Int) -> Int {
            var value = 0
            var n = 0
            while n < maxDigits, i < chars.count, let d = chars[i].hexDigitValue {
                value = value * 16 + d
                i += 1; n += 1
            }
            return n == 0 ? -1 : value
        }
        switch e {
        case "n": out.append("\n"); return i + 1
        case "t": out.append("\t"); return i + 1
        case "r": out.append("\r"); return i + 1
        case "a": out.append("\u{07}"); return i + 1
        case "b": out.append("\u{08}"); return i + 1
        case "e", "E": out.append("\u{1B}"); return i + 1
        case "f": out.append("\u{0C}"); return i + 1
        case "v": out.append("\u{0B}"); return i + 1
        case "\\", "'", "\"", "?": out.append(e); return i + 1
        case "x", "u", "U":
            i += 1
            let v = hex(e == "x" ? 2 : e == "u" ? 4 : 8)
            if v >= 0, let s = Unicode.Scalar(v) { out.unicodeScalars.append(s) } else { out.append("\\"); out.append(e) }
            return i
        case "0"..."7":
            var value = 0
            var n = 0
            while n < 3, i < chars.count, let d = chars[i].wholeNumberValue, d < 8 { value = value * 8 + d; i += 1; n += 1 }
            if let s = Unicode.Scalar(value) { out.unicodeScalars.append(s) }
            return i
        default:
            out.append("\\"); out.append(e)
            return i + 1
        }
    }
}

extension String {
    func trimmingLeading(of set: String) -> String {
        var s = Substring(self)
        while let f = s.first, set.contains(f) || f == " " || f == "\t" { s.removeFirst() }
        return String(s).trimmingTrailingWhitespace()
    }

    func trimmingTrailingWhitespace() -> String {
        var s = Substring(self)
        while let l = s.last, l.isWhitespace { s.removeLast() }
        return String(s)
    }
}

/// POSIX shell quoting for one word: left bare when it only holds characters no shell treats specially, else put in
/// single quotes with each `'` written as `'\''`.
enum ShellQuote {
    static let safe = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_./:@%+=,^")

    static func quote(_ word: String) -> String {
        if !word.isEmpty, word.allSatisfy({ safe.contains($0) }) { return word }
        return "'" + word.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
