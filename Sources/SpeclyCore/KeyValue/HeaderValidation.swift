/// A problem with one header row.
public struct HeaderIssue: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The name is empty.
        case emptyName
        /// The name has a character outside the RFC 9110 token set (`!#$%&'*+-.^_`|~`, digits, letters).
        case invalidNameCharacter
        /// The value has a CR or LF.
        case valueLineBreak
        /// The value has a NUL byte.
        case valueNUL
        /// The value has another control character (only horizontal tab is allowed).
        case valueControlCharacter
    }

    /// The row's index in the list given to ``HeaderValidation/issues(rows:)``; nil for a single check.
    public var row: Int?
    public var kind: Kind
    /// The offending character, when there is one (for example `"@"` or `"\r"`).
    public var character: String?
    public var message: String

    public init(row: Int?, kind: Kind, character: String? = nil, message: String) {
        self.row = row
        self.kind = kind
        self.character = character
        self.message = message
    }
}

/// Header name and value checks for the headers table. `{{templates}}` are skipped (their resolved text is checked
/// by the transport when sending). Pinned by `fixtures/keyvalue/headers.yaml`.
public enum HeaderValidation {
    /// The RFC 9110 `tchar` set besides digits and letters.
    static let tokenSymbols: Set<Unicode.Scalar> = Set("!#$%&'*+-.^_`|~".unicodeScalars)

    /// Whether `name` is a valid RFC 9110 field name (a non-empty token).
    public static func isToken(_ name: String) -> Bool {
        !name.isEmpty && name.unicodeScalars.allSatisfy(isTokenChar)
    }

    /// The issues of one header (in name, then value order; at most one per kind, naming the first bad character).
    /// - Parameter skippingTemplates: skip the text of `{{templates}}` (table rows before resolution). The transport
    ///   checks resolved headers with `false`, so every character counts.
    public static func issues(name: String, value: String, skippingTemplates: Bool = true) -> [HeaderIssue] {
        check(name: name, value: value, row: nil, skippingTemplates: skippingTemplates)
    }

    /// The issues of every enabled row, with each issue's row index.
    public static func issues(rows: [Parameter]) -> [HeaderIssue] {
        rows.enumerated().filter { $0.element.enabled }.flatMap { check(name: $0.element.name, value: $0.element.value, row: $0.offset) }
    }

    static func isTokenChar(_ c: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(c) || ("A"..."Z").contains(c) || ("0"..."9").contains(c) || tokenSymbols.contains(c)
    }

    static func check(name: String, value: String, row: Int?, skippingTemplates: Bool = true) -> [HeaderIssue] {
        var out: [HeaderIssue] = []
        let n = skippingTemplates ? outsideTemplates(name) : Array(name.unicodeScalars)
        if name.isEmpty {
            out.append(HeaderIssue(row: row, kind: .emptyName, message: "the header name is empty"))
        } else if let bad = n.first(where: { !isTokenChar($0) }) {
            out.append(HeaderIssue(row: row, kind: .invalidNameCharacter, character: String(bad),
                                   message: "'\(describe(bad))' is not allowed in a header name (letters, digits and !#$%&'*+-.^_`|~ only)"))
        }
        let v = skippingTemplates ? outsideTemplates(value) : Array(value.unicodeScalars)
        if let bad = v.first(where: { $0 == "\r" || $0 == "\n" }) {
            out.append(HeaderIssue(row: row, kind: .valueLineBreak, character: String(bad),
                                   message: "the value of '\(name)' has a line break (\(describe(bad)))"))
        }
        if v.contains("\0") {
            out.append(HeaderIssue(row: row, kind: .valueNUL, character: "\0", message: "the value of '\(name)' has a NUL byte"))
        }
        if let bad = v.first(where: { ($0.value < 0x20 && $0 != "\t" && $0 != "\r" && $0 != "\n" && $0 != "\0") || $0.value == 0x7F }) {
            out.append(HeaderIssue(row: row, kind: .valueControlCharacter, character: String(bad),
                                   message: "the value of '\(name)' has a control character (\(describe(bad)))"))
        }
        return out
    }

    static func describe(_ c: Unicode.Scalar) -> String {
        switch c {
        case "\r": "CR"
        case "\n": "LF"
        case "\0": "NUL"
        case " ": "space"
        case "\t": "tab"
        default: c.value < 0x20 || c.value == 0x7F ? "U+" + String(c.value, radix: 16, uppercase: true).leftPadded(to: 4) : String(c)
        }
    }

    static func outsideTemplates(_ s: String) -> [Unicode.Scalar] {
        let scalars = Array(s.unicodeScalars)
        var out: [Unicode.Scalar] = []
        URLQuery.forEachOutsideTemplates(scalars) { _, c in out.append(c); return true }
        return out
    }
}

/// Headers the transport writes or manages itself, so the headers table can mark them.
public enum TransportControl: String, Codable, Sendable, CaseIterable {
    /// `Host`: set from the URL; a row with this name is sent instead.
    case host
    /// `Content-Length`: computed from the body; a row with this name is sent as is, and the connection is then not reused.
    case contentLength
    /// `Transfer-Encoding`: never added (bodies have a known length); a row is sent as is, the body is not re-framed,
    /// and the connection is not reused. HTTP/2 drops it.
    case transferEncoding
    /// `Connection`: connections are kept open and reused; `close` makes this one close after the response. HTTP/2 drops it.
    case connection

    /// A short note for the UI.
    public var note: String {
        switch self {
        case .host: "Set from the URL. A Host row replaces it."
        case .contentLength: "Computed from the body. A row is sent as written and the connection is not reused."
        case .transferEncoding: "Not added (the body length is known). A row is sent as written; HTTP/2 drops it."
        case .connection: "Managed by the connection pool. 'close' closes the connection after the response; HTTP/2 drops it."
        }
    }
}

public enum HeaderRules {
    /// The transport's control over a header name (case-insensitive), or nil for an ordinary header.
    public static func transportControl(for name: String) -> TransportControl? {
        switch name.lowercased() {
        case "host": .host
        case "content-length": .contentLength
        case "transfer-encoding": .transferEncoding
        case "connection": .connection
        default: nil
        }
    }
}
