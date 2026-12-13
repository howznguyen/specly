/// The bulk-edit text of a key/value table, and parsers for pasted query strings and header blocks.
///
/// Format: one row per line, `name: value`. A line starting with `//` is a disabled row (`// name: value`). Blank
/// lines are ignored. The name ends at the first `": "` (colon and space), else at the first `:`; a line without a
/// colon is a name with an empty value. Names and values are trimmed of surrounding spaces and tabs.
/// ``print(_:)`` writes `name: value` (`name:` for an empty value), so `parse(print(rows)) == rows` for rows whose
/// names have no `": "`, no line breaks and no surrounding spaces, and `print(parse(text)) == text` for printed text.
/// Pinned by `fixtures/keyvalue/bulk-edit.yaml`.
public enum BulkEdit {
    /// Rows from bulk-edit text.
    public static func parse(_ text: String) -> [Parameter] {
        var rows: [Parameter] = []
        for rawLine in lines(text) {
            var line = trim(rawLine)
            if line.isEmpty { continue }
            var enabled = true
            if line.hasPrefix("//") {
                enabled = false
                line = trim(String(line.dropFirst(2)))
                if line.isEmpty { continue }
            }
            let (name, value) = splitPair(line)
            rows.append(Parameter(name: name, value: value, enabled: enabled))
        }
        return rows
    }

    /// Bulk-edit text for rows, one per line, no trailing newline.
    public static func print(_ rows: [Parameter]) -> String {
        rows.map { row in
            let pair = row.value.isEmpty ? row.name + ":" : row.name + ": " + row.value
            return row.enabled ? pair : "// " + pair
        }.joined(separator: "\n")
    }

    /// Rows from a pasted query string: `a=1&b=2`, with or without a leading `?`, or a whole URL (its query is used).
    /// Values are decoded as in ``URLQuery/decode(_:)``; `a` without `=` has an empty value; empty segments are skipped.
    public static func parseQueryString(_ text: String) -> [Parameter] {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.contains("://") || s.hasPrefix("/") {
            return URLQuery.split(s).items.filter { !($0.name.isEmpty && $0.value == nil) }.map(\.parameter)
        }
        if s.hasPrefix("?") { s.removeFirst() }
        if let hash = s.firstIndex(of: "#") { s = String(s[..<hash]) }
        return URLQuery.split("?" + s).items.filter { !($0.name.isEmpty && $0.value == nil) }.map(\.parameter)
    }

    /// Rows from a pasted header block: `Name: value` lines (a request line such as `GET / HTTP/1.1` and HTTP/2
    /// pseudo-headers such as `:authority` are skipped), or a curl command line whose `-H`/`--header` arguments are
    /// headers; curl's `-A`/`--user-agent`, `-e`/`--referer` and `-b`/`--cookie` (when not a file name) become
    /// `User-Agent`, `Referer` and `Cookie`. Other curl arguments are ignored. A curl header `X;` is `X` with an
    /// empty value; `X:` (curl removes the header) is skipped.
    public static func parseHeaderBlock(_ text: String) -> [Parameter] {
        let words = shellWords(text)
        if words.first == "curl" || words.contains(where: { ["-H", "--header"].contains($0) || $0.hasPrefix("-H") }) {
            return curlHeaders(words)
        }
        var rows: [Parameter] = []
        for rawLine in lines(text) {
            let line = trim(rawLine)
            if line.isEmpty || line.hasPrefix(":") || isRequestLine(line) { continue }
            guard let colon = line.firstIndex(of: ":") else { continue }
            rows.append(Parameter(name: trim(String(line[..<colon])), value: trim(String(line[line.index(after: colon)...]))))
        }
        return rows
    }

    // MARK: Internals

    static func curlHeaders(_ words: [String]) -> [Parameter] {
        var rows: [Parameter] = []
        func header(_ arg: String) {
            if let colon = arg.firstIndex(of: ":") {
                let name = trim(String(arg[..<colon]))
                let value = trim(String(arg[arg.index(after: colon)...]))
                if name.isEmpty || value.isEmpty { return }
                rows.append(Parameter(name: name, value: value))
            } else if arg.hasSuffix(";") {
                rows.append(Parameter(name: trim(String(arg.dropLast())), value: ""))
            }
        }
        var i = 0
        while i < words.count {
            let w = words[i]
            let next = i + 1 < words.count ? words[i + 1] : nil
            switch w {
            case "-H", "--header":
                if let next { header(next); i += 1 }
            case "-A", "--user-agent":
                if let next { rows.append(Parameter(name: "User-Agent", value: next)); i += 1 }
            case "-e", "--referer":
                if let next { rows.append(Parameter(name: "Referer", value: next)); i += 1 }
            case "-b", "--cookie":
                if let next {
                    if next.contains("=") { rows.append(Parameter(name: "Cookie", value: next)) }
                    i += 1
                }
            default:
                if w.hasPrefix("--header=") { header(String(w.dropFirst(9))) } else if w.hasPrefix("-H") && w.count > 2 { header(String(w.dropFirst(2))) }
            }
            i += 1
        }
        return rows
    }

    static func isRequestLine(_ line: String) -> Bool {
        let parts = line.split(separator: " ")
        return parts.count == 3 && parts[2].hasPrefix("HTTP/") && !parts[0].contains(":")
    }

    static func splitPair(_ line: String) -> (String, String) {
        if let r = line.range(of: ": ") {
            return (trim(String(line[..<r.lowerBound])), trim(String(line[r.upperBound...])))
        }
        if let colon = line.firstIndex(of: ":") {
            return (trim(String(line[..<colon])), trim(String(line[line.index(after: colon)...])))
        }
        return (line, "")
    }

    static func lines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    static func trim(_ s: String) -> String {
        var sub = Substring(s)
        while let f = sub.first, f == " " || f == "\t" || f == "\r" { sub.removeFirst() }
        while let l = sub.last, l == " " || l == "\t" || l == "\r" { sub.removeLast() }
        return String(sub)
    }

    /// Splits a shell command line into words: single quotes literal, double quotes with `\"` and `\\`, a backslash
    /// outside quotes escapes the next character, and backslash-newline continues the line.
    static func shellWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        var chars = Array(text)
        var i = 0
        chars.append(" ")
        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                if c == q {
                    quote = nil
                } else if q == "\"" && c == "\\" && i + 1 < chars.count && ["\"", "\\", "$", "`"].contains(chars[i + 1]) {
                    current.append(chars[i + 1])
                    i += 1
                } else {
                    current.append(c)
                }
            } else if c == "'" || c == "\"" {
                quote = c
                inWord = true
            } else if c == "\\" && i + 1 < chars.count {
                if chars[i + 1] != "\n" { current.append(chars[i + 1]); inWord = true }
                i += 1
            } else if c == " " || c == "\t" || c == "\n" || c == "\r" {
                if inWord { words.append(current); current = ""; inWord = false }
            } else {
                current.append(c)
                inWord = true
            }
            i += 1
        }
        return words
    }
}
