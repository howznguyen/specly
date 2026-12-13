import Foundation

/// A JSONPath query (RFC 9535 subset) for exploring response bodies.
///
/// Supported: the root `$`; `.name` and `['name']` / `["name"]`; indexes `[0]` and `[-1]`; wildcards `[*]` and `.*`;
/// slices `[start:end:step]`; several selectors in one bracket (`[0,2]`); descendants `..name`, `..*`, `..[0]`;
/// filters `[?...]` with comparisons (`== != < <= > >=`) between literals (strings, numbers, `true`, `false`,
/// `null`) and singular queries (`@.price`, `$.limit`), existence tests (`[?@.isbn]`), `&&`, `||`, `!` and
/// parentheses. Function extensions (`length()`, `match()`, ...) are not supported and are a parse error.
///
/// ``JSONPath/tokens(_:)`` (the strict subset auth extraction uses) is separate and unchanged.
public struct JSONQuery: Sendable, Equatable {
    /// The query as written.
    public let text: String
    let segments: [Segment]

    /// Parses a query. Throws ``JSONQueryError`` with the character offset of the problem.
    public init(_ text: String) throws(JSONQueryError) {
        self.text = text
        var parser = QueryParser(text)
        segments = try parser.parseQuery()
    }

    /// Every match, in document order (RFC 9535 order: selectors left to right, descendants before deeper ones).
    public func matches(in root: JSONNode) -> [JSONQueryMatch] {
        Evaluator(root: root).run(segments, from: [Located(node: root, path: [])]).map {
            JSONQueryMatch(path: $0.path, value: $0.node)
        }
    }

    /// The matched values only.
    public func values(in root: JSONNode) -> [JSONNode] {
        Evaluator(root: root).run(segments, from: [Located(node: root, path: [])]).map(\.node)
    }
}

/// One query result.
public struct JSONQueryMatch: Sendable, Equatable {
    /// RFC 6901 pointer (`/store/book/0/title`; `""` for the root).
    public let pointer: String
    /// RFC 9535 normalized path (`$['store']['book'][0]['title']`).
    public let path: String
    public let value: JSONNode

    init(path elements: [PathElement], value: JSONNode) {
        var pointer = ""
        var path = "$"
        for element in elements {
            switch element {
            case .name(let name):
                pointer += "/" + name.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
                path += "['" + JSONQueryMatch.escape(name) + "']"
            case .index(let index):
                pointer += "/\(index)"
                path += "[\(index)]"
            }
        }
        self.pointer = pointer
        self.path = path
        self.value = value
    }

    /// Normalized path escaping: `'` and `\` escaped, `\b \f \n \r \t`, other controls as `\u00xx`.
    static func escape(_ name: String) -> String {
        var out = ""
        for scalar in name.unicodeScalars {
            switch scalar {
            case "'": out += "\\'"
            case "\\": out += "\\\\"
            case "\u{08}": out += "\\b"
            case "\u{0C}": out += "\\f"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case let s where s.value < 0x20: out += String(format: "\\u%04x", s.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out
    }
}

/// Why a query could not be parsed.
public struct JSONQueryError: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Code: String, Sendable, Codable {
        case emptyQuery, unexpectedCharacter, unexpectedEnd, unclosedBracket, unclosedString, badEscape, badIndex, badSlice,
            badFilter, unsupportedFunction
    }

    public let code: Code
    /// Offset of the problem in characters from the start of the query (0-based).
    public let offset: Int
    public let message: String
    public var description: String { message }
}

// MARK: - Syntax tree

enum PathElement: Sendable, Equatable {
    case name(String)
    case index(Int)
}

struct Segment: Sendable, Equatable {
    var descendant: Bool
    var selectors: [Selector]
}

enum Selector: Sendable, Equatable {
    case name(String)
    case wildcard
    case index(Int)
    case slice(start: Int?, end: Int?, step: Int?)
    case filter(LogicalExpr)
}

indirect enum LogicalExpr: Sendable, Equatable {
    case or([LogicalExpr])
    case and([LogicalExpr])
    case not(LogicalExpr)
    case exists(FilterQuery)
    case compare(FilterOperand, CompareOp, FilterOperand)
}

struct FilterQuery: Sendable, Equatable {
    /// `@` (current node) or `$` (root).
    var relative: Bool
    var segments: [Segment]
}

enum FilterOperand: Sendable, Equatable {
    case literal(JSONNode)
    /// A singular query (names and indexes only).
    case query(FilterQuery)
}

enum CompareOp: String, Sendable, Equatable {
    case eq = "==", ne = "!=", lt = "<", le = "<=", gt = ">", ge = ">="
}

// MARK: - Parser

private struct QueryParser {
    let chars: [Character]
    var i = 0
    static let maxInt = 9_007_199_254_740_991

    init(_ text: String) { chars = Array(text) }

    func fail(_ code: JSONQueryError.Code, _ message: String, at offset: Int? = nil) -> JSONQueryError {
        let at = offset ?? i
        return JSONQueryError(code: code, offset: at, message: "\(message) at offset \(at)")
    }

    var peek: Character? { i < chars.count ? chars[i] : nil }

    func peek(_ k: Int) -> Character? { i + k < chars.count ? chars[i + k] : nil }

    mutating func skipBlank() {
        while let c = peek, c == " " || c == "\t" || c == "\n" || c == "\r" { i += 1 }
    }

    mutating func parseQuery() throws(JSONQueryError) -> [Segment] {
        guard !chars.isEmpty else { throw fail(.emptyQuery, "The query is empty") }
        guard peek == "$" else { throw fail(.unexpectedCharacter, "A query starts with `$`") }
        i += 1
        let segments = try parseSegments()
        guard i == chars.count else { throw fail(.unexpectedCharacter, "Unexpected `\(chars[i])`") }
        return segments
    }

    /// Segments until something that cannot start one.
    mutating func parseSegments() throws(JSONQueryError) -> [Segment] {
        var segments: [Segment] = []
        while true {
            let save = i
            skipBlank()
            guard let c = peek else { i = save; return segments }
            if c == "." && peek(1) == "." {
                i += 2
                if peek == "[" {
                    segments.append(Segment(descendant: true, selectors: try parseBracket()))
                } else if peek == "*" {
                    i += 1
                    segments.append(Segment(descendant: true, selectors: [.wildcard]))
                } else {
                    segments.append(Segment(descendant: true, selectors: [.name(try parseMemberName())]))
                }
            } else if c == "." {
                i += 1
                if peek == "*" {
                    i += 1
                    segments.append(Segment(descendant: false, selectors: [.wildcard]))
                } else {
                    segments.append(Segment(descendant: false, selectors: [.name(try parseMemberName())]))
                }
            } else if c == "[" {
                segments.append(Segment(descendant: false, selectors: try parseBracket()))
            } else {
                i = save
                return segments
            }
        }
    }

    static func isNameFirst(_ c: Character) -> Bool {
        c == "_" || (c.isASCII && c.isLetter) || c.unicodeScalars.first.map { $0.value >= 0x80 } == true
    }

    static func isNameChar(_ c: Character) -> Bool { isNameFirst(c) || (c.isASCII && c.isNumber) }

    mutating func parseMemberName() throws(JSONQueryError) -> String {
        guard let c = peek else { throw fail(.unexpectedEnd, "A name is expected after `.`") }
        guard Self.isNameFirst(c) else { throw fail(.unexpectedCharacter, "A name is expected after `.`, got `\(c)`") }
        let start = i
        while let c = peek, Self.isNameChar(c) { i += 1 }
        return String(chars[start..<i])
    }

    mutating func parseBracket() throws(JSONQueryError) -> [Selector] {
        let open = i
        i += 1
        var selectors: [Selector] = []
        while true {
            skipBlank()
            guard peek != nil else { throw fail(.unclosedBracket, "`[` is not closed", at: open) }
            selectors.append(try parseSelector())
            skipBlank()
            guard let c = peek else { throw fail(.unclosedBracket, "`[` is not closed", at: open) }
            if c == "," { i += 1; continue }
            if c == "]" { i += 1; return selectors }
            throw fail(.unexpectedCharacter, "Expected `,` or `]`, got `\(c)`")
        }
    }

    mutating func parseSelector() throws(JSONQueryError) -> Selector {
        guard let c = peek else { throw fail(.unexpectedEnd, "A selector is expected") }
        switch c {
        case "'", "\"": return .name(try parseString())
        case "*": i += 1; return .wildcard
        case "?":
            i += 1
            skipBlank()
            return .filter(try parseOr())
        case ":": return try parseSlice(start: nil)
        default:
            guard c == "-" || (c.isASCII && c.isNumber) else {
                throw fail(.unexpectedCharacter, "Unexpected `\(c)` in brackets")
            }
            let start = try parseInt()
            skipBlank()
            if peek == ":" { return try parseSlice(start: start) }
            return .index(start)
        }
    }

    mutating func parseSlice(start: Int?) throws(JSONQueryError) -> Selector {
        i += 1  // the first ':'
        skipBlank()
        var end: Int?
        var step: Int?
        if let c = peek, c == "-" || (c.isASCII && c.isNumber) { end = try parseInt(); skipBlank() }
        if peek == ":" {
            i += 1
            skipBlank()
            if let c = peek, c == "-" || (c.isASCII && c.isNumber) { step = try parseInt() }
        }
        if let c = peek, c != "]" && c != "," && c != " " && c != "\t" && c != "\n" && c != "\r" {
            throw fail(.badSlice, "Unexpected `\(c)` in a slice")
        }
        return .slice(start: start, end: end, step: step)
    }

    /// An RFC 9535 integer: no leading zeros, no `-0`, within ±(2^53 - 1).
    mutating func parseInt() throws(JSONQueryError) -> Int {
        let start = i
        if peek == "-" { i += 1 }
        let digitsStart = i
        while let c = peek, c.isASCII, c.isNumber { i += 1 }
        let text = String(chars[start..<i])
        guard i > digitsStart else { throw fail(.badIndex, "Digits expected", at: start) }
        if chars[digitsStart] == "0" && (i - digitsStart > 1 || start != digitsStart) {
            throw fail(.badIndex, "`\(text)` is not a valid index (leading zero or -0)", at: start)
        }
        guard let value = Int(text), abs(value) <= Self.maxInt else {
            throw fail(.badIndex, "`\(text)` is out of range", at: start)
        }
        return value
    }

    mutating func parseString() throws(JSONQueryError) -> String {
        let quote = chars[i]
        let start = i
        i += 1
        var out = String.UnicodeScalarView()
        while let c = peek {
            i += 1
            if c == quote { return String(out) }
            if c == "\\" {
                guard let e = peek else { break }
                i += 1
                switch e {
                case "b": out.append("\u{08}")
                case "f": out.append("\u{0C}")
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                case "/": out.append("/")
                case "\\": out.append("\\")
                case "'" where quote == "'": out.append("'")
                case "\"" where quote == "\"": out.append("\"")
                case "u":
                    var scalar = try parseHex4()
                    if (0xD800..<0xDC00).contains(scalar) {
                        guard peek == "\\", peek(1) == "u" else { throw fail(.badEscape, "A lone surrogate in an escape") }
                        i += 2
                        let low = try parseHex4()
                        guard (0xDC00..<0xE000).contains(low) else { throw fail(.badEscape, "A bad surrogate pair") }
                        scalar = 0x10000 + ((scalar - 0xD800) << 10) + (low - 0xDC00)
                    } else if (0xDC00..<0xE000).contains(scalar) {
                        throw fail(.badEscape, "A lone surrogate in an escape")
                    }
                    guard let u = Unicode.Scalar(scalar) else { throw fail(.badEscape, "A bad unicode escape") }
                    out.append(u)
                default:
                    throw fail(.badEscape, "`\\\(e)` is not a valid escape", at: i - 2)
                }
                continue
            }
            if let s = c.unicodeScalars.first, s.value < 0x20 {
                throw fail(.unexpectedCharacter, "A control character in a string", at: i - 1)
            }
            out.append(contentsOf: c.unicodeScalars)
        }
        throw fail(.unclosedString, "The string is not closed", at: start)
    }

    mutating func parseHex4() throws(JSONQueryError) -> UInt32 {
        var value: UInt32 = 0
        for _ in 0..<4 {
            guard let c = peek, let digit = c.hexDigitValue, c.isASCII else { throw fail(.badEscape, "Four hex digits expected after `\\u`") }
            value = value * 16 + UInt32(digit)
            i += 1
        }
        return value
    }

    // Filters

    mutating func parseOr() throws(JSONQueryError) -> LogicalExpr {
        var parts = [try parseAnd()]
        while true {
            skipBlank()
            guard peek == "|", peek(1) == "|" else { break }
            i += 2
            skipBlank()
            parts.append(try parseAnd())
        }
        return parts.count == 1 ? parts[0] : .or(parts)
    }

    mutating func parseAnd() throws(JSONQueryError) -> LogicalExpr {
        var parts = [try parseBasic()]
        while true {
            skipBlank()
            guard peek == "&", peek(1) == "&" else { break }
            i += 2
            skipBlank()
            parts.append(try parseBasic())
        }
        return parts.count == 1 ? parts[0] : .and(parts)
    }

    mutating func parseBasic() throws(JSONQueryError) -> LogicalExpr {
        skipBlank()
        guard let c = peek else { throw fail(.unexpectedEnd, "A filter expression is expected") }
        if c == "!" && peek(1) != "=" {
            i += 1
            skipBlank()
            if peek == "(" { return .not(try parseParen()) }
            guard peek == "@" || peek == "$" else { throw fail(.badFilter, "`!` must be followed by a query or `(`") }
            return .not(.exists(try parseFilterQuery()))
        }
        if c == "(" { return try parseParen() }
        let start = i
        let left = try parseComparable()
        skipBlank()
        if let op = parseOp() {
            skipBlank()
            let rightStart = i
            let right = try parseComparable()
            if case .query(let q) = left, !q.isSingular { throw fail(.badFilter, "Only singular queries (names and indexes) can be compared", at: start) }
            if case .query(let q) = right, !q.isSingular { throw fail(.badFilter, "Only singular queries (names and indexes) can be compared", at: rightStart) }
            return .compare(left, op, right)
        }
        guard case .query(let query) = left else { throw fail(.badFilter, "A literal alone is not a test; compare it", at: start) }
        return .exists(query)
    }

    mutating func parseParen() throws(JSONQueryError) -> LogicalExpr {
        let open = i
        i += 1
        skipBlank()
        let inner = try parseOr()
        skipBlank()
        guard peek == ")" else { throw fail(peek == nil ? .unclosedBracket : .unexpectedCharacter, "`(` is not closed", at: open) }
        i += 1
        return inner
    }

    mutating func parseOp() -> CompareOp? {
        let two = peek.map { String($0) + (peek(1).map { String($0) } ?? "") } ?? ""
        for op in [CompareOp.eq, .ne, .le, .ge] where two == op.rawValue { i += 2; return op }
        if peek == "<" { i += 1; return .lt }
        if peek == ">" { i += 1; return .gt }
        return nil
    }

    mutating func parseComparable() throws(JSONQueryError) -> FilterOperand {
        guard let c = peek else { throw fail(.unexpectedEnd, "A value is expected") }
        switch c {
        case "@", "$": return .query(try parseFilterQuery())
        case "'", "\"": return .literal(.string(try parseString()))
        default:
            if c == "-" || (c.isASCII && c.isNumber) { return .literal(try parseNumber()) }
            for (word, value) in [("true", JSONNode.bool(true)), ("false", .bool(false)), ("null", .null)] where matches(word) {
                i += word.count
                return .literal(value)
            }
            if c.isASCII && c.isLetter {
                let start = i
                while let c = peek, c.isASCII && (c.isLetter || c.isNumber || c == "_") { i += 1 }
                if peek == "(" { throw fail(.unsupportedFunction, "Function `\(String(chars[start..<i]))()` is not supported", at: start) }
                throw fail(.badFilter, "Unknown word `\(String(chars[start..<i]))`", at: start)
            }
            throw fail(.unexpectedCharacter, "Unexpected `\(c)` in a filter")
        }
    }

    func matches(_ word: String) -> Bool {
        let w = Array(word)
        guard i + w.count <= chars.count, Array(chars[i..<i + w.count]) == w else { return false }
        if let next = peek(w.count), Self.isNameChar(next) { return false }
        return true
    }

    mutating func parseNumber() throws(JSONQueryError) -> JSONNode {
        let start = i
        if peek == "-" { i += 1 }
        let digits = i
        while let c = peek, c.isASCII, c.isNumber { i += 1 }
        guard i > digits else { throw fail(.badFilter, "A number is expected", at: start) }
        if chars[digits] == "0", i - digits > 1 { throw fail(.badFilter, "A number has a leading zero", at: start) }
        var integer = true
        if peek == ".", let next = peek(1), next.isASCII, next.isNumber {
            integer = false
            i += 1
            while let c = peek, c.isASCII, c.isNumber { i += 1 }
        }
        if peek == "e" || peek == "E" {
            integer = false
            i += 1
            if peek == "+" || peek == "-" { i += 1 }
            let exp = i
            while let c = peek, c.isASCII, c.isNumber { i += 1 }
            guard i > exp else { throw fail(.badFilter, "Digits expected in the exponent", at: start) }
        }
        let text = String(chars[start..<i])
        if integer, let value = Int(text) { return .int(value) }
        guard let value = Double(text) else { throw fail(.badFilter, "`\(text)` is not a number", at: start) }
        return .double(value)
    }

    mutating func parseFilterQuery() throws(JSONQueryError) -> FilterQuery {
        let relative = peek == "@"
        i += 1
        return FilterQuery(relative: relative, segments: try parseSegments())
    }
}

extension FilterQuery {
    /// Names and indexes only, no descendants: at most one result.
    var isSingular: Bool {
        segments.allSatisfy { segment in
            guard !segment.descendant, segment.selectors.count == 1 else { return false }
            switch segment.selectors[0] {
            case .name, .index: return true
            default: return false
            }
        }
    }
}

// MARK: - Evaluation

struct Located {
    var node: JSONNode
    var path: [PathElement]
}

private struct Evaluator {
    let root: JSONNode

    func run(_ segments: [Segment], from start: [Located]) -> [Located] {
        var current = start
        for segment in segments {
            var next: [Located] = []
            for item in current {
                if segment.descendant {
                    descend(item) { node in apply(segment.selectors, to: node, into: &next) }
                } else {
                    apply(segment.selectors, to: item, into: &next)
                }
            }
            current = next
        }
        return current
    }

    /// The node, then its descendants in document order (preorder).
    func descend(_ item: Located, _ visit: (Located) -> Void) {
        visit(item)
        switch item.node {
        case .array(let items):
            for (index, child) in items.enumerated() { descend(Located(node: child, path: item.path + [.index(index)]), visit) }
        case .object(let object):
            for (key, child) in object { descend(Located(node: child, path: item.path + [.name(key)]), visit) }
        default: break
        }
    }

    func apply(_ selectors: [Selector], to item: Located, into out: inout [Located]) {
        for selector in selectors {
            switch selector {
            case .name(let name):
                if let child = item.node.objectValue?[name] { out.append(Located(node: child, path: item.path + [.name(name)])) }
            case .wildcard:
                children(of: item) { out.append($0) }
            case .index(let index):
                guard let items = item.node.arrayValue else { continue }
                let i = index < 0 ? items.count + index : index
                if i >= 0 && i < items.count { out.append(Located(node: items[i], path: item.path + [.index(i)])) }
            case .slice(let start, let end, let step):
                guard let items = item.node.arrayValue else { continue }
                for i in Self.sliceIndexes(count: items.count, start: start, end: end, step: step ?? 1) {
                    out.append(Located(node: items[i], path: item.path + [.index(i)]))
                }
            case .filter(let expr):
                children(of: item) { child in if test(expr, child.node) { out.append(child) } }
            }
        }
    }

    func children(of item: Located, _ visit: (Located) -> Void) {
        switch item.node {
        case .array(let items):
            for (index, child) in items.enumerated() { visit(Located(node: child, path: item.path + [.index(index)])) }
        case .object(let object):
            for (key, child) in object { visit(Located(node: child, path: item.path + [.name(key)])) }
        default: break
        }
    }

    /// RFC 9535 slice semantics (section 2.3.4.2.2).
    static func sliceIndexes(count: Int, start: Int?, end: Int?, step: Int) -> [Int] {
        guard step != 0, count > 0 else { return [] }
        func normalize(_ i: Int) -> Int { i >= 0 ? i : count + i }
        if step > 0 {
            let lower = min(max(normalize(start ?? 0), 0), count)
            let upper = min(max(normalize(end ?? count), 0), count)
            return lower < upper ? Array(stride(from: lower, to: upper, by: step)) : []
        }
        let upper = min(max(normalize(start ?? count - 1), -1), count - 1)
        let lower = min(max(normalize(end ?? -count - 1), -1), count - 1)
        return upper > lower ? Array(stride(from: upper, to: lower, by: step)) : []
    }

    // Filters

    func test(_ expr: LogicalExpr, _ current: JSONNode) -> Bool {
        switch expr {
        case .or(let parts): return parts.contains { test($0, current) }
        case .and(let parts): return parts.allSatisfy { test($0, current) }
        case .not(let inner): return !test(inner, current)
        case .exists(let query): return !evaluate(query, current).isEmpty
        case .compare(let a, let op, let b): return compare(value(a, current), op, value(b, current))
        }
    }

    func evaluate(_ query: FilterQuery, _ current: JSONNode) -> [Located] {
        run(query.segments, from: [Located(node: query.relative ? current : root, path: [])])
    }

    /// A comparable's value, or nil for "Nothing" (an empty singular query).
    func value(_ comparable: FilterOperand, _ current: JSONNode) -> JSONNode? {
        switch comparable {
        case .literal(let node): return node
        case .query(let query): return evaluate(query, current).first?.node
        }
    }

    func compare(_ a: JSONNode?, _ op: CompareOp, _ b: JSONNode?) -> Bool {
        switch op {
        case .eq: return equal(a, b)
        case .ne: return !equal(a, b)
        case .lt: return less(a, b)
        case .le: return less(a, b) || equal(a, b)
        case .gt: return less(b, a)
        case .ge: return less(b, a) || equal(a, b)
        }
    }

    func equal(_ a: JSONNode?, _ b: JSONNode?) -> Bool {
        switch (a, b) {
        case (nil, nil): return true
        case (let a?, let b?): return a == b
        default: return false
        }
    }

    func less(_ a: JSONNode?, _ b: JSONNode?) -> Bool {
        if let x = a?.doubleValue, let y = b?.doubleValue { return x < y }
        if let x = a?.stringValue, let y = b?.stringValue {
            return x.unicodeScalars.lexicographicallyPrecedes(y.unicodeScalars)
        }
        return false
    }
}
