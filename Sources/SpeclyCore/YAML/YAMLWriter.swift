/// A small YAML document tree that the collection writer emits in a fixed, canonical style.
///
/// The writer is ours (not Yams' emitter) so the bytes on disk are fully specified:
/// two-space indent, block style, plain scalars when they read back as the same string,
/// double quotes otherwise, literal blocks for multi-line text. See `fixtures/collection/README.md`.
public indirect enum YAMLValue: Equatable, Sendable {
    case string(String)
    case bool(Bool)
    case int(Int)
    case sequence([YAMLValue])
    /// Keys in the order they are written.
    case mapping([(String, YAMLValue)])

    public static func == (lhs: YAMLValue, rhs: YAMLValue) -> Bool {
        switch (lhs, rhs) {
        case (.string(let a), .string(let b)): a == b
        case (.bool(let a), .bool(let b)): a == b
        case (.int(let a), .int(let b)): a == b
        case (.sequence(let a), .sequence(let b)): a == b
        case (.mapping(let a), .mapping(let b)): a.map(\.0) == b.map(\.0) && a.map(\.1) == b.map(\.1)
        default: false
        }
    }
}

/// Emits a ``YAMLValue`` as canonical YAML text.
public enum YAMLWriter {
    /// Returns the document text, ending in a single newline. The top level must be a mapping.
    public static func document(_ root: YAMLValue) -> String {
        var out = ""
        switch root {
        case .mapping(let pairs):
            if pairs.isEmpty { out = "{}\n" } else { emitMapping(pairs, indent: 0, into: &out) }
        default:
            emitValueAfterKey(root, indent: 0, into: &out, inSequence: false)
        }
        return out
    }

    private static func pad(_ n: Int) -> String { String(repeating: " ", count: n) }

    private static func emitMapping(_ pairs: [(String, YAMLValue)], indent: Int, into out: inout String, firstLinePrefixed: Bool = false) {
        for (i, (key, value)) in pairs.enumerated() {
            if !(firstLinePrefixed && i == 0) { out += pad(indent) }
            out += scalar(key) + ":"
            emitValueAfterKey(value, indent: indent, into: &out, inSequence: false)
        }
    }

    /// Writes what follows `key:` (or `-`), including the line break.
    private static func emitValueAfterKey(_ value: YAMLValue, indent: Int, into out: inout String, inSequence: Bool) {
        switch value {
        case .string(let s):
            if let block = literalBlock(s, indent: indent + 2) {
                out += " " + block
            } else {
                out += " " + scalar(s) + "\n"
            }
        case .bool(let b): out += " " + (b ? "true" : "false") + "\n"
        case .int(let i): out += " \(i)\n"
        case .sequence(let items):
            if items.isEmpty { out += " []\n"; return }
            out += "\n"
            emitSequence(items, indent: indent + 2, into: &out)
        case .mapping(let pairs):
            if pairs.isEmpty { out += " {}\n"; return }
            out += "\n"
            emitMapping(pairs, indent: indent + 2, into: &out)
        }
    }

    private static func emitSequence(_ items: [YAMLValue], indent: Int, into out: inout String) {
        for item in items {
            out += pad(indent) + "-"
            switch item {
            case .mapping(let pairs) where !pairs.isEmpty:
                out += " "
                emitMapping(pairs, indent: indent + 2, into: &out, firstLinePrefixed: true)
            case .sequence(let inner) where !inner.isEmpty:
                out += "\n"
                emitSequence(inner, indent: indent + 2, into: &out)
            default:
                emitValueAfterKey(item, indent: indent, into: &out, inSequence: true)
            }
        }
    }

    /// A literal block (`|`, `|-`, `|+`) for multi-line text, or nil when the text needs double quotes.
    private static func literalBlock(_ s: String, indent: Int) -> String? {
        guard s.contains("\n") else { return nil }
        // Characters a literal block cannot carry faithfully.
        for u in s.unicodeScalars {
            if u == "\n" { continue }
            if u.value < 0x20 || u.value == 0x7F || u == "\u{85}" || u == "\u{2028}" || u == "\u{2029}" || u == "\u{FEFF}" {
                return nil
            }
        }
        var body = s
        var trailing = 0
        while body.hasSuffix("\n") { body.removeLast(); trailing += 1 }
        guard !body.isEmpty else { return nil }
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        // A first line starting with a space would need an indentation indicator; quote instead.
        if let first = lines.first, first.hasPrefix(" ") || first.isEmpty { return nil }
        // Trailing spaces on the last content line survive, but whitespace-only lines before
        // a trailing break are ambiguous with `|+`; keep the rule simple and quote such text.
        if lines.contains(where: { !$0.isEmpty && $0.allSatisfy { $0 == " " } }) { return nil }
        let chomp: String
        switch trailing {
        case 0: chomp = "|-"
        case 1: chomp = "|"
        default: chomp = "|+"
        }
        var out = chomp + "\n"
        for line in lines {
            out += line.isEmpty ? "\n" : pad(indent) + line + "\n"
        }
        if trailing > 1 { out += String(repeating: "\n", count: trailing - 1) }
        return out
    }

    /// A scalar on one line: plain when safe, otherwise double-quoted.
    public static func scalar(_ s: String) -> String {
        isPlainSafe(s) ? s : doubleQuoted(s)
    }

    static let reservedWords: Set<String> = [
        "null", "Null", "NULL", "~", "true", "True", "TRUE", "false", "False", "FALSE",
        "yes", "Yes", "YES", "no", "No", "NO", "on", "On", "ON", "off", "Off", "OFF", "y", "Y", "n", "N",
        ".inf", ".Inf", ".INF", "-.inf", "+.inf", ".nan", ".NaN", ".NAN", "<<", "=",
    ]

    static func isPlainSafe(_ s: String) -> Bool {
        guard let first = s.unicodeScalars.first, let last = s.unicodeScalars.last else { return false }
        if reservedWords.contains(s) { return false }
        if first == " " || last == " " { return false }
        // Indicators that change meaning at the start of a plain scalar. Digits and signs are quoted
        // so nothing ever reads back as a number or timestamp.
        if "-?:,[]{}#&*!|>'\"%@`+.0123456789".unicodeScalars.contains(first) { return false }
        if last == ":" { return false }
        if s.contains(": ") || s.contains(" #") { return false }
        for u in s.unicodeScalars {
            if u.value < 0x20 || u.value == 0x7F || u.value == 0x85 || u == "\u{2028}" || u == "\u{2029}" || u == "\u{FEFF}" { return false }
            if u.value >= 0x80 && u.value <= 0x9F { return false }
        }
        return true
    }

    static func doubleQuoted(_ s: String) -> String {
        var out = "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case "\0": out += "\\0"
            case "\u{85}": out += "\\N"
            case "\u{2028}": out += "\\L"
            case "\u{2029}": out += "\\P"
            case "\u{FEFF}": out += "\\uFEFF"
            default:
                if u.value < 0x20 || u.value == 0x7F || (u.value >= 0x80 && u.value <= 0x9F) {
                    out += "\\x" + hex2(u.value)
                } else {
                    out.unicodeScalars.append(u)
                }
            }
        }
        return out + "\""
    }

    private static func hex2(_ v: UInt32) -> String {
        let digits = Array("0123456789ABCDEF")
        return String([digits[Int(v >> 4) & 0xF], digits[Int(v) & 0xF]])
    }
}
