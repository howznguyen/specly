import Foundation

/// Formats and minifies JSON text without parsing it into values, so nothing about the text changes but whitespace.
///
/// - Key order and number text stay exactly as written (`1.0` stays `1.0`, big integers stay intact).
/// - `{{var}}` templates are kept as they are, also outside strings where they make the text invalid JSON
///   (`"id": {{id}}`). A template is `{{`, then text with no `{`, `}`, `"` or line break, then `}}`.
/// - Text it cannot read is still formatted as far as it goes: an unterminated string runs to the end, stray
///   closers never indent below zero, and any other run of characters is copied as one value.
/// - Idempotent: formatting formatted text gives the same text; the same for minifying.
public enum JSONText {
    /// Pretty-printed text: one member or item per line, `indent` spaces per level, `": "` after keys, empty
    /// objects and arrays as `{}` and `[]`. No trailing newline.
    public static func format(_ text: String, indent: Int = 2) -> String {
        write(tokens(Array(text.utf8)), pretty: true, indent: max(indent, 0))
    }

    /// The text with all whitespace between tokens removed (a single space is kept between two values that
    /// touch, such as `{{a}} {{b}}`).
    public static func minify(_ text: String) -> String {
        write(tokens(Array(text.utf8)), pretty: false, indent: 0)
    }

    /// `true` when the text is one valid JSON value (RFC 8259).
    public static func isValidJSON(_ text: String) -> Bool {
        (try? JSONReader.read(Data(text.utf8))) != nil
    }

    // MARK: Tokens

    private enum Kind: Equatable {
        case open(UInt8), close(UInt8), comma, colon, value
    }

    private struct Token {
        var kind: Kind
        var range: Range<Int>
    }

    private static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 }
    private static func isPunct(_ b: UInt8) -> Bool {
        b == UInt8(ascii: "{") || b == UInt8(ascii: "}") || b == UInt8(ascii: "[") || b == UInt8(ascii: "]")
            || b == UInt8(ascii: ",") || b == UInt8(ascii: ":") || b == UInt8(ascii: "\"")
    }

    /// The end of a `{{...}}` template starting at `i`, or nil.
    private static func templateEnd(_ bytes: [UInt8], _ i: Int) -> Int? {
        guard i + 1 < bytes.count, bytes[i] == UInt8(ascii: "{"), bytes[i + 1] == UInt8(ascii: "{") else { return nil }
        var j = i + 2
        while j + 1 < bytes.count {
            let b = bytes[j]
            if b == UInt8(ascii: "}") { return bytes[j + 1] == UInt8(ascii: "}") && j > i + 2 ? j + 2 : nil }
            if b == UInt8(ascii: "{") || b == UInt8(ascii: "\"") || b == 0x0A || b == 0x0D { return nil }
            j += 1
        }
        return nil
    }

    private static func tokens(_ bytes: [UInt8]) -> (bytes: [UInt8], tokens: [Token]) {
        var tokens: [Token] = []
        tokens.reserveCapacity(bytes.count / 4)
        var i = 0
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { i = 3 }
        while i < bytes.count {
            let b = bytes[i]
            if isSpace(b) { i += 1; continue }
            if let end = templateEnd(bytes, i) {
                // A template, then whatever value text touches it (`{{id}}0` stays one value).
                var j = end
                while j < bytes.count, !isSpace(bytes[j]), !isPunct(bytes[j]) || templateEnd(bytes, j) != nil {
                    j = templateEnd(bytes, j) ?? (j + 1)
                }
                tokens.append(Token(kind: .value, range: i..<j))
                i = j
                continue
            }
            switch b {
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                tokens.append(Token(kind: .open(b), range: i..<(i + 1))); i += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                tokens.append(Token(kind: .close(b), range: i..<(i + 1))); i += 1
            case UInt8(ascii: ","):
                tokens.append(Token(kind: .comma, range: i..<(i + 1))); i += 1
            case UInt8(ascii: ":"):
                tokens.append(Token(kind: .colon, range: i..<(i + 1))); i += 1
            case UInt8(ascii: "\""):
                var j = i + 1
                while j < bytes.count {
                    if bytes[j] == UInt8(ascii: "\\") { j += 2; continue }
                    if bytes[j] == UInt8(ascii: "\"") { j += 1; break }
                    j += 1
                }
                let end = min(j, bytes.count)
                tokens.append(Token(kind: .value, range: i..<end))
                i = end
            default:
                var j = i
                while j < bytes.count, !isSpace(bytes[j]), !isPunct(bytes[j]) || templateEnd(bytes, j) != nil {
                    j = templateEnd(bytes, j) ?? (j + 1)
                }
                tokens.append(Token(kind: .value, range: i..<j))
                i = j
            }
        }
        return (bytes, tokens)
    }

    // MARK: Writing

    private static func write(_ input: (bytes: [UInt8], tokens: [Token]), pretty: Bool, indent: Int) -> String {
        let (bytes, tokens) = input
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + bytes.count / 2)
        var depth = 0
        func newline() {
            guard pretty else { return }
            out.append(0x0A)
            out.append(contentsOf: repeatElement(0x20, count: depth * indent))
        }
        var previous: Kind?
        var index = 0
        while index < tokens.count {
            let token = tokens[index]
            switch token.kind {
            case .open(let b):
                if previous == .value || previous.map(isClose) == true { out.append(0x20) }
                let closer = b == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: "]")
                if index + 1 < tokens.count, tokens[index + 1].kind == .close(closer) {
                    out.append(b); out.append(closer)
                    previous = .close(closer)
                    index += 2
                    continue
                }
                out.append(b)
                depth += 1
                newline()
            case .close(let b):
                depth = max(depth - 1, 0)
                if previous.map(isOpen) != true { newline() }
                out.append(b)
            case .comma:
                out.append(UInt8(ascii: ","))
                newline()
            case .colon:
                out.append(UInt8(ascii: ":"))
                if pretty { out.append(0x20) }
            case .value:
                if previous == .value || previous.map(isClose) == true { out.append(0x20) }
                out.append(contentsOf: bytes[token.range])
            }
            previous = token.kind
            index += 1
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func isOpen(_ kind: Kind) -> Bool { if case .open = kind { return true } else { return false } }
    private static func isClose(_ kind: Kind) -> Bool { if case .close = kind { return true } else { return false } }
}
