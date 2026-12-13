/// One query parameter as a table row.
///
/// `name` and `value` are the text the user sees: percent-escapes decoded and `+` read as a space, `{{templates}}`
/// kept verbatim. `rawName` and `rawValue` are the spelling found in the URL; ``URLQuery/join(_:)`` writes them back
/// unchanged while the decoded text still matches, so an untouched row keeps the user's own encoding.
public struct QueryItem: Codable, Equatable, Hashable, Sendable {
    public var name: String
    /// Nil when the URL has no `=` (`?flag`); empty for `?flag=`.
    public var value: String?
    /// Disabled rows stay in the table but are left out of the URL.
    public var enabled: Bool
    /// The name as written in the URL (nil for a row typed in the table).
    public var rawName: String?
    /// The value as written in the URL.
    public var rawValue: String?

    public init(name: String, value: String?, enabled: Bool = true, rawName: String? = nil, rawValue: String? = nil) {
        self.name = name
        self.value = value
        self.enabled = enabled
        self.rawName = rawName
        self.rawValue = rawValue
    }

    /// A row as stored in a request's `query` list (a missing value becomes empty).
    public var parameter: Parameter { Parameter(name: name, value: value ?? "", enabled: enabled) }
}

/// A URL split around its query.
public struct URLParts: Codable, Equatable, Hashable, Sendable {
    /// Everything before the `?` (or the whole URL without query and fragment).
    public var base: String
    public var items: [QueryItem]
    /// The text after `#`, without the `#`; nil when there is none.
    public var fragment: String?
    /// The URL ends its base with a `?` that has no query after it (`https://x/?`). Kept so the text survives.
    public var emptyQueryMark: Bool

    public init(base: String, items: [QueryItem], fragment: String? = nil, emptyQueryMark: Bool = false) {
        self.base = base
        self.items = items
        self.fragment = fragment
        self.emptyQueryMark = emptyQueryMark
    }
}

/// Converts between a URL's text and query rows, both ways, without reshuffling or re-encoding what was not edited.
///
/// `{{name}}` templates are opaque everywhere: a `?`, `&`, `=` or `#` inside one is not a delimiter, and its text is
/// never percent-encoded or decoded. Pinned by `fixtures/keyvalue/url-query.yaml`.
public enum URLQuery {
    /// Splits `url` into base, query rows and fragment. Empty segments (`a=1&&b`) are kept as empty rows so the
    /// text round-trips.
    public static func split(_ url: String) -> URLParts {
        let scalars = Array(url.unicodeScalars)
        var question: Int?
        var hash: Int?
        forEachOutsideTemplates(scalars) { i, c in
            if c == "#" && hash == nil { hash = i; return false }
            if c == "?" && question == nil { question = i }
            return true
        }
        let end = hash ?? scalars.count
        let fragment = hash.map { text(scalars[($0 + 1)...]) }
        guard let q = question, q < end else {
            return URLParts(base: text(scalars[..<end]), items: [], fragment: fragment)
        }
        let base = text(scalars[..<q])
        let query = Array(scalars[(q + 1)..<end])
        if query.isEmpty { return URLParts(base: base, items: [], fragment: fragment, emptyQueryMark: true) }
        var items: [QueryItem] = []
        for segment in splitOutsideTemplates(query, on: "&") {
            items.append(item(fromRaw: segment))
        }
        return URLParts(base: base, items: items, fragment: fragment)
    }

    /// The URL text for `parts`. Enabled rows only, in order. A row whose decoded text still equals its raw spelling
    /// is written raw; otherwise its text is encoded with ``encode(_:)``.
    public static func join(_ parts: URLParts) -> String {
        let pairs = parts.items.filter(\.enabled).map(rawText(of:))
        var out = parts.base
        if !pairs.isEmpty {
            out += "?" + pairs.joined(separator: "&")
        } else if parts.emptyQueryMark {
            out += "?"
        }
        if let f = parts.fragment { out += "#" + f }
        return out
    }

    /// The URL text with `items` as its query (the base and fragment of `url` kept).
    public static func replacingQuery(of url: String, with items: [QueryItem]) -> String {
        var parts = split(url)
        parts.items = items
        if !items.contains(where: \.enabled) { parts.emptyQueryMark = false }
        return join(parts)
    }

    /// Rows after the user edited the URL text: the rows parsed from it, with `previous` disabled rows put back where
    /// they were (after the same number of enabled rows), so turning a row off and editing the URL does not lose it.
    public static func merge(parsed: [QueryItem], previous: [QueryItem]) -> [QueryItem] {
        var out = parsed
        var enabledSeen = 0
        var inserted = 0
        for row in previous {
            if row.enabled {
                enabledSeen += 1
                continue
            }
            // After the `enabledSeen`-th parsed row, plus the disabled rows already put back.
            let at = min(out.count, enabledSeen + inserted)
            out.insert(row, at: at)
            inserted += 1
        }
        return out
    }

    // MARK: Structured query rows

    /// Rows for a request's structured query list (`Request.query`), spelled exactly as a send encodes them: every
    /// byte outside RFC 3986 unreserved characters is `%XX` (`,` in a value becomes `%2C`, as OpenAPI requires without
    /// `allowReserved`). `{{templates}}` are kept verbatim; their values are encoded the same way when sent.
    /// Disabled rows are kept (and left out by ``join(_:)``).
    public static func structuredItems(_ rows: [Parameter]) -> [QueryItem] {
        rows.map { row in
            let rawName = encode(row.name, keeping: [])
            let rawValue = encode(row.value, keeping: [])
            return QueryItem(name: decode(rawName), value: decode(rawValue), enabled: row.enabled, rawName: rawName, rawValue: rawValue)
        }
    }

    /// The URL bar text of a request: its URL as typed (its own query spelled as the user wrote it), then the enabled
    /// rows of its structured query list in the strict spelling of ``structuredItems(_:)``, so the bar shows exactly
    /// what is sent. A trailing `?` or `&` of the URL is reused, as the send does.
    public static func barText(url: String, structured rows: [Parameter]) -> String {
        let extra = structuredItems(rows).filter(\.enabled)
        guard !extra.isEmpty else { return url }
        var parts = split(url)
        if let last = parts.items.last, last.name.isEmpty, last.value == nil { parts.items.removeLast() }
        parts.items += extra
        return join(parts)
    }

    /// The raw `name=value` (or `name`) text of a row.
    public static func rawText(of item: QueryItem) -> String {
        let name = item.rawName.flatMap { decode($0) == item.name ? $0 : nil } ?? encode(item.name)
        guard let value = item.value else { return name }
        let raw = item.rawValue.flatMap { decode($0) == value ? $0 : nil } ?? encode(value)
        return name + "=" + raw
    }

    /// A row from a raw `name=value` segment.
    static func item(fromRaw segment: [Unicode.Scalar]) -> QueryItem {
        var eq: Int?
        forEachOutsideTemplates(segment) { i, c in
            if c == "=" { eq = i; return false }
            return true
        }
        if let eq {
            let rawName = text(segment[..<eq])
            let rawValue = text(segment[(eq + 1)...])
            return QueryItem(name: decode(rawName), value: decode(rawValue), rawName: rawName, rawValue: rawValue)
        }
        let rawName = text(segment[...])
        return QueryItem(name: decode(rawName), value: nil, rawName: rawName)
    }

    // MARK: Encoding

    /// Characters a typed query name or value keeps as is: RFC 3986 unreserved plus the query-safe
    /// `! $ ' ( ) * , ; : @ / ?`. Everything else (space, `&`, `=`, `+`, `#`, `%`, non-ASCII, ...) is `%XX` of its
    /// UTF-8 bytes. `+` is encoded because decoding reads it as a space. `{{templates}}` are kept verbatim.
    public static func encode(_ s: String) -> String {
        encode(s, keeping: queryKeep)
    }

    /// Percent-decodes valid `%XX` sequences (as UTF-8; a sequence that is not valid UTF-8 stays as written) and reads
    /// `+` as a space, outside `{{templates}}`.
    public static func decode(_ s: String) -> String {
        decode(s, plusIsSpace: true)
    }

    static let queryKeep: Set<UInt8> = Set("!$'()*,;:@/?".utf8)

    /// Encodes outside templates: bytes that are unreserved or in `keeping` stay, others become `%XX`.
    static func encode(_ s: String, keeping: Set<UInt8>) -> String {
        var out = ""
        let scalars = Array(s.unicodeScalars)
        var i = 0
        while i < scalars.count {
            if let end = templateEnd(scalars, at: i) {
                out += text(scalars[i..<end])
                i = end
                continue
            }
            for b in String(scalars[i]).utf8 {
                if isUnreserved(b) || keeping.contains(b) {
                    out.append(Character(Unicode.Scalar(b)))
                } else {
                    out += "%" + String(b, radix: 16, uppercase: true).leftPadded(to: 2)
                }
            }
            i += 1
        }
        return out
    }

    static func decode(_ s: String, plusIsSpace: Bool) -> String {
        let scalars = Array(s.unicodeScalars)
        var out = ""
        var bytes: [UInt8] = []
        var pendingRaw = ""
        func flush() {
            guard !bytes.isEmpty else { return }
            let decoded = String(decoding: bytes, as: UTF8.self)
            // Not valid UTF-8 (decoding replaced bytes): keep the escapes as written.
            out += Array(decoded.utf8) == bytes ? decoded : pendingRaw
            bytes.removeAll()
            pendingRaw = ""
        }
        var i = 0
        while i < scalars.count {
            if let end = templateEnd(scalars, at: i) {
                flush()
                out += text(scalars[i..<end])
                i = end
                continue
            }
            let c = scalars[i]
            if c == "%", i + 2 < scalars.count, let hi = hexValue(scalars[i + 1]), let lo = hexValue(scalars[i + 2]) {
                bytes.append(hi << 4 | lo)
                pendingRaw += text(scalars[i...(i + 2)])
                i += 3
                continue
            }
            flush()
            out.unicodeScalars.append(plusIsSpace && c == "+" ? " " : c)
            i += 1
        }
        flush()
        return out
    }

    // MARK: Scanning

    static func isUnreserved(_ b: UInt8) -> Bool {
        switch b {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
             UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"):
            true
        default:
            false
        }
    }

    static func hexValue(_ c: Unicode.Scalar) -> UInt8? {
        switch c {
        case "0"..."9": UInt8(c.value - 48)
        case "a"..."f": UInt8(c.value - 87)
        case "A"..."F": UInt8(c.value - 55)
        default: nil
        }
    }

    /// When a `{{...}}` template starts at `i`, the index just past its `}}`.
    static func templateEnd(_ s: [Unicode.Scalar], at i: Int) -> Int? {
        guard i + 1 < s.count, s[i] == "{", s[i + 1] == "{" else { return nil }
        var j = i + 2
        while j + 1 < s.count {
            if s[j] == "}" && s[j + 1] == "}" { return j + 2 }
            j += 1
        }
        return nil
    }

    /// Calls `body` for each scalar outside templates until it returns false.
    static func forEachOutsideTemplates(_ s: [Unicode.Scalar], _ body: (Int, Unicode.Scalar) -> Bool) {
        var i = 0
        while i < s.count {
            if let end = templateEnd(s, at: i) { i = end; continue }
            if !body(i, s[i]) { return }
            i += 1
        }
    }

    static func splitOutsideTemplates(_ s: [Unicode.Scalar], on delimiter: Unicode.Scalar) -> [[Unicode.Scalar]] {
        var parts: [[Unicode.Scalar]] = []
        var start = 0
        forEachOutsideTemplates(s) { i, c in
            if c == delimiter {
                parts.append(Array(s[start..<i]))
                start = i + 1
            }
            return true
        }
        parts.append(Array(s[start...]))
        return parts
    }

    static func text<S: Sequence>(_ s: S) -> String where S.Element == Unicode.Scalar {
        var out = String.UnicodeScalarView()
        out.append(contentsOf: s)
        return String(out)
    }
}
