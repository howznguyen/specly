import Foundation
import SpeclyCore

/// Converts the simple lines of a Postman script to ``CaptureRule``s by matching patterns. Nothing is ever run.
///
/// Only a top-level statement on a line of its own converts (outside any block, string or comment):
/// `pm.<environment|globals|collectionVariables|variables>.set('<name>', <value>)`, where the value is
/// `pm.response.json()` (or a top-level `const|let|var <alias> = pm.response.json()`) followed by `.name`, `[0]` or
/// `['name']` accessors, `pm.response.headers.get('<name>')`, `pm.response.code` or `pm.cookies.get('<name>')`.
/// Status-only tests are reported as covered and stay in the script. Rules in `fixtures/import/README.md`.
public enum PostmanScripts {
    /// The result for one script.
    public struct Result: Equatable, Sendable {
        /// Lines taken out: each capture line, and an alias line nothing kept still uses.
        public var converted: [ImportReport.ConvertedLine] = []
        /// Status-only tests, left in ``kept``.
        public var covered: [ImportReport.CoveredTest] = []
        /// The script without the converted lines, untouched otherwise. Empty when only blank lines are left.
        public var kept: [String] = []

        /// The rules in line order.
        public var captures: [CaptureRule] { converted.compactMap(\.capture) }
    }

    /// Converts `lines`. With `convert: false` (prerequest, folder and collection scripts) nothing converts and only
    /// status tests in a `test` script are reported.
    public static func convert(_ lines: [String], listen: Script.Listen, convert: Bool) -> Result {
        let scanned = Scanner.scan(lines)
        var result = Result()
        var removed = Set<Int>()

        // Aliases: `const json = pm.response.json();` at the top level, never assigned again.
        var aliases: [String: Int] = [:]
        if convert, listen == .test {
            for (i, line) in lines.enumerated() where scanned[i].topLevel {
                if let name = aliasDeclaration(line), aliases[name] == nil, !isReassigned(name, lines, except: i) {
                    aliases[name] = i
                }
            }
        }

        if convert, listen == .test {
            for (i, line) in lines.enumerated() where scanned[i].topLevel && !scanned[i].continuesPrevious {
                // The next code line must not carry the expression on (`.then()`, `+ x`, `(...)`).
                if let next = lines[(i + 1)...].first(where: { !$0.allSatisfy(\.isWhitespace) }),
                   let c = next.trimmingCharacters(in: .whitespaces).first, ".[(+-*/%?:&|=,`<>".contains(c),
                   !next.trimmingCharacters(in: .whitespaces).hasPrefix("//") {
                    continue
                }
                let active = aliases.filter { $0.value < i }
                guard let rule = setStatement(line, aliases: Set(active.keys)) else { continue }
                result.converted.append(.init(line: i + 1, text: line, capture: rule.rule, note: rule.note))
                removed.insert(i)
            }
            // An alias line goes too when nothing kept still mentions the alias.
            for (name, index) in aliases {
                let used = lines.indices.contains { j in j != index && !removed.contains(j) && mentions(lines[j], name) }
                if !used, result.converted.contains(where: { $0.capture != nil && $0.text.contains(name) }) {
                    result.converted.append(.init(line: index + 1, text: lines[index], capture: nil, note: nil))
                    removed.insert(index)
                }
            }
            result.converted.sort { $0.line < $1.line }
        }

        if listen == .test {
            for span in scanned.statements(lines) {
                let text = span.map { lines[$0] }.joined(separator: "\n")
                if let status = statusTest(text) {
                    result.covered.append(.init(line: span.lowerBound + 1, text: text, status: status))
                }
            }
        }

        let kept = lines.indices.filter { !removed.contains($0) }.map { lines[$0] }
        result.kept = kept.allSatisfy { $0.allSatisfy(\.isWhitespace) } ? [] : kept
        return result
    }

    // MARK: Statements

    struct SetRule {
        var rule: CaptureRule
        var note: String?
    }

    /// `pm.<target>.set('<name>', <value>)` with an optional `;`, alone on its line.
    static func setStatement(_ line: String, aliases: Set<String>) -> SetRule? {
        var p = Cursor(statement(line))
        guard p.eat("pm.") else { return nil }
        let targets: [(String, CaptureRule.Scope, String?)] = [
            ("environment", .environment, nil),
            ("globals", .environment, "pm.globals becomes the active environment (globals are imported as an environment)"),
            ("collectionVariables", .run,
             "pm.collectionVariables becomes a run value; in Postman an environment value of the same name would win, in Specly the run value wins"),
            ("variables", .run, nil),
        ]
        guard let target = targets.first(where: { p.eat($0.0 + ".set(") }) else { return nil }
        p.blank()
        guard let name = p.string(), isUsableName(name) else { return nil }
        p.blank()
        guard p.eat(",") else { return nil }
        p.blank()
        guard let source = value(&p, aliases: aliases) else { return nil }
        p.blank()
        guard p.eat(")"), p.atEnd else { return nil }
        return SetRule(rule: CaptureRule(name: name, source: source, scope: target.1), note: target.2)
    }

    /// The value of a `set`: a response part.
    static func value(_ p: inout Cursor, aliases: Set<String>) -> CaptureRule.Source? {
        if p.eat("pm.response.code") { return p.peekIdentifierChar ? nil : .status }
        if p.eat("pm.response.headers.get(") {
            p.blank()
            guard let name = p.string(), !name.isEmpty else { return nil }
            p.blank()
            return p.eat(")") ? .header(name) : nil
        }
        if p.eat("pm.cookies.get(") {
            p.blank()
            guard let name = p.string(), !name.isEmpty else { return nil }
            p.blank()
            return p.eat(")") ? .cookie(name) : nil
        }
        var root = false
        if p.eat("pm.response.json()") {
            root = true
        } else if let id = p.identifier(), aliases.contains(id) {
            root = true
        }
        guard root, let path = accessors(&p) else { return nil }
        return .body(path)
    }

    /// `.name`, `[0]`, `['name']` and `["name"]` accessors as a JSONPath (`$` for none). `.length` and anything
    /// else (calls, `?.`) do not convert.
    static func accessors(_ p: inout Cursor) -> String? {
        var path = "$"
        while true {
            let save = p
            p.blank()
            if p.eat(".") {
                p.blank()
                guard let id = p.identifier(), id != "length" else { return nil }
                path += id.allSatisfy({ $0 != "$" }) ? "." + id : "['" + escape(id) + "']"
            } else if p.eat("[") {
                p.blank()
                if let n = p.digits() {
                    path += "[\(n)]"
                } else if let s = p.string() {
                    path += "['" + escape(s) + "']"
                } else {
                    return nil
                }
                p.blank()
                guard p.eat("]") else { return nil }
            } else {
                p = save
                break
            }
        }
        guard (try? JSONQuery(path)) != nil else { return nil }
        return path
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
    }

    /// A Specly variable name: not empty, no `@` or `$` first, no braces or spaces.
    static func isUsableName(_ name: String) -> Bool {
        guard let first = name.first, first != SecretKey.reservedPrefix.first, first != "$" else { return false }
        return !name.contains { $0 == "{" || $0 == "}" || $0.isWhitespace }
    }

    /// `const|let|var <alias> = pm.response.json()` with an optional `;`, alone on its line.
    static func aliasDeclaration(_ line: String) -> String? {
        var p = Cursor(statement(line))
        guard p.eat("const ") || p.eat("let ") || p.eat("var ") else { return nil }
        p.blank()
        guard let id = p.identifier(), id != "pm" else { return nil }
        p.blank()
        guard p.eat("="), !p.eat("=") else { return nil }
        p.blank()
        guard p.eat("pm.response.json()") else { return nil }
        p.blank()
        return p.atEnd ? id : nil
    }

    /// `name = ...`, `name += ...` and the like anywhere but the declaration.
    static func isReassigned(_ name: String, _ lines: [String], except: Int) -> Bool {
        for (i, line) in lines.enumerated() where i != except {
            var rest = Substring(line)
            while let r = rest.range(of: name) {
                defer { rest = rest[r.upperBound...] }
                guard isWord(line: rest.base, r) else { continue }
                let after = rest[r.upperBound...].drop { $0 == " " || $0 == "\t" }
                if after.hasPrefix("=") && !after.hasPrefix("==") { return true }
                for op in ["+=", "-=", "*=", "/=", "||=", "&&=", "??=", "++", "--"] where after.hasPrefix(op) { return true }
                let before = rest.base[..<r.lowerBound].reversed().drop { $0 == " " || $0 == "\t" }
                if before.starts(with: "++".reversed()) || before.starts(with: "--".reversed()) { return true }
            }
        }
        return false
    }

    /// The line names `name` as a whole word.
    static func mentions(_ line: String, _ name: String) -> Bool {
        var rest = Substring(line)
        while let r = rest.range(of: name) {
            if isWord(line: rest.base, r) { return true }
            rest = rest[r.upperBound...]
        }
        return false
    }

    static func isWord(line: String, _ r: Range<String.Index>) -> Bool {
        func idChar(_ c: Character) -> Bool { c.isLetter || c.isNumber || c == "_" || c == "$" }
        if r.lowerBound > line.startIndex {
            let c = line[line.index(before: r.lowerBound)]
            if idChar(c) || c == "." { return false }
        }
        if r.upperBound < line.endIndex, idChar(line[r.upperBound]) { return false }
        return true
    }

    /// The line trimmed, without one trailing `;`.
    static func statement(_ line: String) -> Substring {
        var s = Substring(line.trimmingCharacters(in: .whitespaces))
        if s.hasSuffix(";") { s = s.dropLast() }
        return Substring(s.trimmingCharacters(in: .whitespaces))
    }

    // MARK: Status tests

    /// The status a status-only test checks: `pm.response.to.have.status(N)`, `pm.expect(pm.response.code).to.eql(N)`
    /// or `.to.equal(N)`, alone or as the only statements of `pm.test('<name>', function () { ... })` or an arrow
    /// function (with a block, or `() => <check>`). Several checks must name the same status.
    static func statusTest(_ text: String) -> Int? {
        var p = Cursor(Substring(text))
        p.space()
        var statuses: [Int] = []
        if p.eat("pm.test(") {
            p.space()
            guard p.string() != nil else { return nil }
            p.space()
            guard p.eat(",") else { return nil }
            p.space()
            if p.eat("function") {
                p.space()
                guard p.eat("("), p.spaced(")") else { return nil }
                guard p.spaced("{") else { return nil }
            } else {
                guard p.eat("("), p.spaced(")"), p.spaced("=>") else { return nil }
                p.space()
                if !p.eat("{") {
                    // `() => <check>`: one expression, no block.
                    guard let n = statusCheck(&p), p.spaced(")") else { return nil }
                    p.space()
                    _ = p.eat(";")
                    p.space()
                    return p.atEnd ? n : nil
                }
            }
            while true {
                p.space()
                if p.eat("}") { break }
                guard let n = statusCheck(&p) else { return nil }
                statuses.append(n)
                p.space()
                _ = p.eat(";")
            }
            guard p.spaced(")") else { return nil }
            p.space()
            _ = p.eat(";")
        } else {
            guard let n = statusCheck(&p) else { return nil }
            statuses.append(n)
            p.space()
            _ = p.eat(";")
        }
        p.space()
        guard p.atEnd, let first = statuses.first, statuses.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    static func statusCheck(_ p: inout Cursor) -> Int? {
        if p.eat("pm.response.to.have.status(") {
        } else if p.eat("pm.expect(") {
            guard p.spaced("pm.response.code"), p.spaced(")"), p.eat(".to.eql(") || p.eat(".to.equal(") else { return nil }
        } else {
            return nil
        }
        p.space()
        guard let n = p.digits(), (100...599).contains(n) else { return nil }
        return p.spaced(")") ? n : nil
    }

    // MARK: Scanning

    struct LineState {
        /// Starts and ends outside any bracket, string, template or comment.
        var topLevel = false
        /// The line before ends in an operator or `,`, so this line may continue its expression.
        var continuesPrevious = false
        var startDepth = 0
        var endDepth = 0
        var startsInside = false
        var endsInside = false
    }

    enum Scanner {
        /// Brackets, strings, template literals, comments and (roughly) regex literals, tracked across lines.
        static func scan(_ lines: [String]) -> [LineState] {
            var depth = 0
            var block = false   // inside /* */
            var template = false
            var out: [LineState] = []
            var lastCode: Character?
            for line in lines {
                var state = LineState(startDepth: depth, startsInside: block || template)
                if let c = lastCode, "=+-*/%,(.?:&|![{<>^~".contains(c) { state.continuesPrevious = true }
                let chars = Array(line)
                var i = 0
                var prev: Character? = lastCode
                while i < chars.count {
                    let c = chars[i]
                    let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
                    if block {
                        if c == "*", next == "/" { block = false; i += 2 } else { i += 1 }
                        continue
                    }
                    if template {
                        if c == "\\" { i += 2; continue }
                        if c == "`" { template = false; prev = "`" }
                        i += 1
                        continue
                    }
                    if c == "/", next == "/" { break }
                    if c == "/", next == "*" { block = true; i += 2; continue }
                    if c == "'" || c == "\"" {
                        i += 1
                        while i < chars.count, chars[i] != c { i += chars[i] == "\\" ? 2 : 1 }
                        i += 1
                        prev = c
                        continue
                    }
                    if c == "`" { template = true; i += 1; continue }
                    if c == "/", prev.map({ "(,=:[!&|?{};+-*%<>~^".contains($0) }) ?? true {
                        // A regex literal: skip to its closing `/` (outside a [...] class).
                        i += 1
                        var inClass = false
                        while i < chars.count {
                            let r = chars[i]
                            if r == "\\" { i += 2; continue }
                            if r == "[" { inClass = true } else if r == "]" { inClass = false } else if r == "/" && !inClass { break }
                            i += 1
                        }
                        i += 1
                        prev = "/"
                        continue
                    }
                    if "{([".contains(c) { depth += 1 }
                    if "})]".contains(c) { depth = max(0, depth - 1) }
                    if !c.isWhitespace { prev = c }
                    i += 1
                }
                // Blank and comment-only lines leave `prev` as it was.
                lastCode = prev
                state.endDepth = depth
                state.endsInside = block || template
                state.topLevel = state.startDepth == 0 && !state.startsInside && depth == 0 && !state.endsInside
                out.append(state)
            }
            return out
        }
    }
}

extension Array where Element == PostmanScripts.LineState {
    /// Top-level statements as line ranges: from a line that starts at the top level to the first line that ends there.
    func statements(_ lines: [String]) -> [ClosedRange<Int>] {
        var out: [ClosedRange<Int>] = []
        var start: Int?
        for (i, s) in enumerated() {
            if start == nil {
                guard s.startDepth == 0, !s.startsInside, !s.continuesPrevious,
                      !lines[i].trimmingCharacters(in: .whitespaces).isEmpty else { continue }
                start = i
            }
            if s.endDepth == 0, !s.endsInside, let st = start {
                out.append(st...i)
                start = nil
            }
        }
        return out
    }
}

/// A small reader over one statement's text.
struct Cursor {
    var s: Substring

    init(_ s: Substring) { self.s = s }

    var atEnd: Bool { s.isEmpty }
    var peekIdentifierChar: Bool { s.first.map { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" } ?? false }

    mutating func eat(_ text: String) -> Bool {
        guard s.hasPrefix(text) else { return false }
        s = s.dropFirst(text.count)
        return true
    }

    /// Spaces and tabs.
    mutating func blank() { s = s.drop { $0 == " " || $0 == "\t" } }

    /// Any whitespace, line breaks too.
    mutating func space() { s = s.drop(while: \.isWhitespace) }

    /// Whitespace, then `text`.
    mutating func spaced(_ text: String) -> Bool {
        space()
        return eat(text)
    }

    /// A JavaScript identifier.
    mutating func identifier() -> String? {
        guard let f = s.first, f.isLetter || f == "_" || f == "$" else { return nil }
        let id = s.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
        s = s.dropFirst(id.count)
        return String(id)
    }

    /// A non-negative integer.
    mutating func digits() -> Int? {
        let d = s.prefix { $0.isASCII && $0.isNumber }
        guard !d.isEmpty, d.count < 10, let n = Int(d) else { return nil }
        s = s.dropFirst(d.count)
        return n
    }

    /// A `'...'` or `"..."` string without escapes.
    mutating func string() -> String? {
        guard let q = s.first, q == "'" || q == "\"" else { return nil }
        let body = s.dropFirst().prefix { $0 != q && $0 != "\\" && $0 != "\n" }
        let rest = s.dropFirst(1 + body.count)
        guard rest.first == q else { return nil }
        s = rest.dropFirst()
        return String(body)
    }
}
