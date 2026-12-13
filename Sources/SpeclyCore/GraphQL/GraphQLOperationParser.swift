import Foundation

/// The root kind of a GraphQL operation.
public enum GraphQLOperationKind: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case query
    case mutation
    case subscription
}

/// A variable declaration from a GraphQL operation header, e.g. `$id: ID! = "1"`.
public struct GraphQLVariableDeclaration: Equatable, Hashable, Sendable {
    /// Variable name without the leading `$`.
    public var name: String
    /// Raw GraphQL type expression (e.g. `ID!`, `[String!]`).
    public var typeName: String
    /// Optional raw default value text (e.g. `"1"`, `10`, `false`).
    public var defaultValue: String?

    public init(name: String, typeName: String, defaultValue: String? = nil) {
        self.name = name
        self.typeName = typeName
        self.defaultValue = defaultValue
    }
}

/// A top-level GraphQL operation extracted from a document.
public struct GraphQLOperation: Equatable, Hashable, Sendable {
    public var kind: GraphQLOperationKind
    /// The operation's name, or `nil` for an anonymous or shorthand operation.
    public var name: String?
    /// Variable declarations in document order.
    public var variables: [GraphQLVariableDeclaration]

    public init(kind: GraphQLOperationKind, name: String? = nil, variables: [GraphQLVariableDeclaration] = []) {
        self.kind = kind
        self.name = name
        self.variables = variables
    }
}

/// Lightweight parser that extracts top-level operations and `$variable` declarations from GraphQL text.
///
/// Ignores comments (`# ...`), single-line strings (`"..."`), block strings (`"""..."""`),
/// and `fragment` definitions so keywords or `$` inside them never produce false matches.
public enum GraphQLOperationParser {
    /// Extracts all top-level operations in document order.
    public static func parse(_ document: String) -> [GraphQLOperation] {
        let tokens = tokenize(document)
        var ops: [GraphQLOperation] = []
        var i = 0

        while i < tokens.count {
            switch tokens[i] {
            case .name("fragment"):
                i += 1
                // Skip fragment header until its selection set `{ ... }`, then skip the balanced block.
                while i < tokens.count, tokens[i] != .punct("{") { i += 1 }
                if i < tokens.count, tokens[i] == .punct("{") {
                    i = skipBalanced(tokens, from: i, open: "{", close: "}")
                }

            case .name("query"), .name("mutation"), .name("subscription"):
                let kind: GraphQLOperationKind
                switch tokens[i] {
                case .name("mutation"): kind = .mutation
                case .name("subscription"): kind = .subscription
                default: kind = .query
                }
                i += 1

                var opName: String?
                if i < tokens.count, case .name(let candidate) = tokens[i] {
                    opName = candidate
                    i += 1
                }

                var variables: [GraphQLVariableDeclaration] = []
                if i < tokens.count, tokens[i] == .punct("(") {
                    let (parsedVars, nextIndex) = parseVariables(tokens, from: i)
                    variables = parsedVars
                    i = nextIndex
                }

                // Skip any directives before the selection set.
                while i < tokens.count, tokens[i] != .punct("{") {
                    if tokens[i] == .punct("(") {
                        i = skipBalanced(tokens, from: i, open: "(", close: ")")
                    } else {
                        i += 1
                    }
                }
                if i < tokens.count, tokens[i] == .punct("{") {
                    i = skipBalanced(tokens, from: i, open: "{", close: "}")
                }

                ops.append(GraphQLOperation(kind: kind, name: opName, variables: variables))

            case .punct("{"):
                // Shorthand anonymous query `{ ... }`.
                i = skipBalanced(tokens, from: i, open: "{", close: "}")
                ops.append(GraphQLOperation(kind: .query, name: nil, variables: []))

            default:
                i += 1
            }
        }

        return ops
    }

    /// Names of all named operations in document order.
    public static func operationNames(in document: String) -> [String] {
        parse(document).compactMap(\.name)
    }

    /// Variable declarations for the matching named operation (or all operations if `operationName` is nil or unmatched).
    public static func variableDeclarations(in document: String, operationName: String? = nil) -> [GraphQLVariableDeclaration] {
        let ops = parse(document)
        if let target = operationName, !target.isEmpty,
           let match = ops.first(where: { $0.name == target }) {
            return match.variables
        }
        var seen = Set<String>()
        var result: [GraphQLVariableDeclaration] = []
        for op in ops {
            for variable in op.variables where seen.insert(variable.name).inserted {
                result.append(variable)
            }
        }
        return result
    }

    /// Variable names (without `$`) declared in the document (or for a specific operation).
    public static func variableNames(in document: String, operationName: String? = nil) -> [String] {
        variableDeclarations(in: document, operationName: operationName).map(\.name)
    }

    // MARK: - Lexer & Helpers

    private enum Token: Equatable {
        case name(String)
        case punct(Character)
        case literal(String)
    }

    private static func tokenize(_ source: String) -> [Token] {
        let chars = Array(source)
        let count = chars.count
        var i = 0
        var out: [Token] = []

        while i < count {
            let c = chars[i]

            // Whitespace and insignificant commas.
            if c.isWhitespace || c == "," || c == "\u{FEFF}" {
                i += 1
                continue
            }

            // Line comment `# ...`
            if c == "#" {
                i += 1
                while i < count && chars[i] != "\n" && chars[i] != "\r" { i += 1 }
                continue
            }

            // String or block string literal.
            if c == "\"" {
                if i + 2 < count && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                    let start = i
                    i += 3
                    while i < count {
                        if chars[i] == "\\" && i + 3 < count && chars[i + 1] == "\"" && chars[i + 2] == "\"" && chars[i + 3] == "\"" {
                            i += 4
                            continue
                        }
                        if i + 2 < count && chars[i] == "\"" && chars[i + 1] == "\"" && chars[i + 2] == "\"" {
                            i += 3
                            break
                        }
                        i += 1
                    }
                    out.append(.literal(String(chars[start..<i])))
                } else {
                    let start = i
                    i += 1
                    while i < count {
                        if chars[i] == "\\" && i + 1 < count {
                            i += 2
                            continue
                        }
                        if chars[i] == "\"" || chars[i] == "\n" || chars[i] == "\r" {
                            if chars[i] == "\"" { i += 1 }
                            break
                        }
                        i += 1
                    }
                    out.append(.literal(String(chars[start..<i])))
                }
                continue
            }

            // Name / identifier (`[_A-Za-z][_0-9A-Za-z]*`).
            if isNameStart(c) {
                let start = i
                i += 1
                while i < count && isNameContinue(chars[i]) { i += 1 }
                out.append(.name(String(chars[start..<i])))
                continue
            }

            // Numbers (for default values like `= -42` or `= 3.14`).
            if c.isNumber || (c == "-" && i + 1 < count && chars[i + 1].isNumber) {
                let start = i
                i += 1
                while i < count && (chars[i].isNumber || chars[i] == "." || chars[i] == "e" || chars[i] == "E" || chars[i] == "+" || chars[i] == "-") {
                    i += 1
                }
                out.append(.literal(String(chars[start..<i])))
                continue
            }

            // Spread `...`
            if c == "." && i + 2 < count && chars[i + 1] == "." && chars[i + 2] == "." {
                out.append(.literal("..."))
                i += 3
                continue
            }

            // Single-character punctuation.
            out.append(.punct(c))
            i += 1
        }

        return out
    }

    private static func isNameStart(_ c: Character) -> Bool {
        c == "_" || (c.isASCII && c.isLetter)
    }

    private static func isNameContinue(_ c: Character) -> Bool {
        c == "_" || (c.isASCII && (c.isLetter || c.isNumber))
    }

    private static func skipBalanced(_ tokens: [Token], from start: Int, open: Character, close: Character) -> Int {
        var depth = 0
        var i = start
        while i < tokens.count {
            if tokens[i] == .punct(open) {
                depth += 1
            } else if tokens[i] == .punct(close) {
                depth -= 1
                if depth == 0 { return i + 1 }
            }
            i += 1
        }
        return i
    }

    private static func parseVariables(_ tokens: [Token], from openParen: Int) -> ([GraphQLVariableDeclaration], Int) {
        let end = skipBalanced(tokens, from: openParen, open: "(", close: ")")
        let sliceEnd = max(openParen + 1, end - 1)
        var vars: [GraphQLVariableDeclaration] = []
        var i = openParen + 1

        while i < sliceEnd {
            guard tokens[i] == .punct("$"), i + 1 < sliceEnd, case .name(let varName) = tokens[i + 1] else {
                i += 1
                continue
            }
            i += 2

            guard i < sliceEnd, tokens[i] == .punct(":") else { continue }
            i += 1

            // Read type expression (e.g. `ID!`, `[String!]!`).
            let (typeName, afterType) = readTypeExpression(tokens, from: i, limit: sliceEnd)
            i = afterType

            // Optional `= defaultValue`.
            var defaultValue: String?
            if i < sliceEnd, tokens[i] == .punct("=") {
                i += 1
                let (val, afterDefault) = readDefaultValue(tokens, from: i, limit: sliceEnd)
                defaultValue = val
                i = afterDefault
            }

            // Skip any variable directives (`@dir(...)`) until next `$` or end.
            while i < sliceEnd, tokens[i] != .punct("$") {
                if tokens[i] == .punct("(") {
                    i = skipBalanced(tokens, from: i, open: "(", close: ")")
                } else {
                    i += 1
                }
            }

            if !typeName.isEmpty {
                vars.append(GraphQLVariableDeclaration(name: varName, typeName: typeName, defaultValue: defaultValue))
            }
        }

        return (vars, end)
    }

    private static func readTypeExpression(_ tokens: [Token], from start: Int, limit: Int) -> (String, Int) {
        var i = start
        var out = ""
        if i < limit, tokens[i] == .punct("[") {
            out.append("[")
            let (inner, afterInner) = readTypeExpression(tokens, from: i + 1, limit: limit)
            out += inner
            i = afterInner
            if i < limit, tokens[i] == .punct("]") {
                out.append("]")
                i += 1
            }
        } else if i < limit, case .name(let base) = tokens[i] {
            out += base
            i += 1
        }
        if i < limit, tokens[i] == .punct("!") {
            out.append("!")
            i += 1
        }
        return (out, i)
    }

    private static func readDefaultValue(_ tokens: [Token], from start: Int, limit: Int) -> (String?, Int) {
        guard start < limit else { return (nil, start) }
        switch tokens[start] {
        case .punct("["):
            let next = min(limit, skipBalanced(tokens, from: start, open: "[", close: "]"))
            return (renderTokens(tokens[start..<next]), next)
        case .punct("{"):
            let next = min(limit, skipBalanced(tokens, from: start, open: "{", close: "}"))
            return (renderTokens(tokens[start..<next]), next)
        case .name(let s), .literal(let s):
            return (s, start + 1)
        case .punct(let c):
            return (String(c), start + 1)
        }
    }

    private static func renderTokens(_ slice: ArraySlice<Token>) -> String {
        var parts: [String] = []
        for token in slice {
            switch token {
            case .name(let s), .literal(let s): parts.append(s)
            case .punct(let c): parts.append(String(c))
            }
        }
        return parts.joined(separator: " ")
    }
}
