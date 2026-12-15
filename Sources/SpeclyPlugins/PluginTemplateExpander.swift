import Foundation
import SpeclyCore

/// Expands dynamic template function calls like `{{uuid()}}` and `{{hmacSha256(secret, payload)}}`
/// across enabled built-in and QuickJS plugins while leaving ordinary `{{variable}}` placeholders untouched.
public enum PluginTemplateExpander {
    /// Evaluates every `{{funcName(...)}}` call found in `text` using enabled plugins in `registry`.
    ///
    /// - Ordinary variable placeholders such as `{{baseUrl}}` or `{{$timestamp}}` are left untouched.
    /// - Function names not provided by any enabled plugin are left untouched.
    /// - Arguments may be unquoted (`hello`), single-quoted (`'hello, world'`), or double-quoted (`"hello, world"`).
    /// - When `secretLookup` is supplied, `{{varName}}` inside an argument or an unquoted identifier matching
    ///   `secretLookup` is resolved before passing the argument to the function. Quoted literals are never looked up.
    public static func expand(
        _ text: String,
        registry: PluginRegistry,
        secretLookup: (@Sendable (String) -> String?)? = nil
    ) async -> String {
        guard text.contains("{{"), registry.hasEnabledTemplateFunctions else {
            return text
        }

        let chars = Array(text)
        let count = chars.count
        var output = ""
        output.reserveCapacity(text.count)
        var index = 0

        while index < count {
            if index + 1 < count, chars[index] == "{", chars[index + 1] == "{" {
                if let match = scanMustacheSpan(chars: chars, openIndex: index) {
                    let rawSpan = String(chars[index..<match.endIndex])
                    let inner = String(chars[(index + 2)..<match.closeStart])
                    if let call = parseFunctionCall(inner, secretLookup: secretLookup),
                       let evaluated = try? await registry.evaluateTemplateFunction(name: call.name, args: call.args) {
                        output.append(evaluated)
                    } else {
                        output.append(rawSpan)
                    }
                    index = match.endIndex
                    continue
                }
            }
            output.append(chars[index])
            index += 1
        }

        return output
    }

    /// Expands dynamic template functions across URL, headers, and body of a `ResolvedRequest`.
    public static func expandRequest(
        _ request: ResolvedRequest,
        registry: PluginRegistry,
        secretLookup: (@Sendable (String) -> String?)? = nil
    ) async -> ResolvedRequest {
        guard registry.hasEnabledTemplateFunctions else {
            return request
        }

        var copy = request
        if copy.url.contains("{{") {
            copy.url = await expand(copy.url, registry: registry, secretLookup: secretLookup)
        }
        var updatedHeaders: [HTTPHeader] = []
        updatedHeaders.reserveCapacity(copy.headers.count)
        for header in copy.headers {
            if header.value.contains("{{") {
                let expanded = await expand(header.value, registry: registry, secretLookup: secretLookup)
                updatedHeaders.append(HTTPHeader(header.name, expanded))
            } else {
                updatedHeaders.append(header)
            }
        }
        copy.headers = updatedHeaders
        copy.body = await expandBody(copy.body, registry: registry, secretLookup: secretLookup)
        return copy
    }

    /// Expands dynamic template functions across a `Body`.
    public static func expandBody(
        _ body: Body,
        registry: PluginRegistry,
        secretLookup: (@Sendable (String) -> String?)? = nil
    ) async -> Body {
        guard registry.hasEnabledTemplateFunctions else { return body }
        switch body {
        case .none, .file:
            return body
        case let .json(text):
            guard text.contains("{{") else { return body }
            return .json(await expand(text, registry: registry, secretLookup: secretLookup))
        case let .raw(content, contentType):
            guard content.contains("{{") else { return body }
            return .raw(content: await expand(content, registry: registry, secretLookup: secretLookup), contentType: contentType)
        case let .formURLEncoded(fields):
            var expandedFields: [SpeclyCore.Parameter] = []
            expandedFields.reserveCapacity(fields.count)
            for field in fields {
                if field.enabled && field.value.contains("{{") {
                    var copy = field
                    copy.value = await expand(field.value, registry: registry, secretLookup: secretLookup)
                    expandedFields.append(copy)
                } else {
                    expandedFields.append(field)
                }
            }
            return .formURLEncoded(expandedFields)
        case let .multipart(parts):
            var expandedParts: [MultipartPart] = []
            expandedParts.reserveCapacity(parts.count)
            for part in parts {
                if part.enabled, case let .text(text) = part.content, text.contains("{{") {
                    var copy = part
                    copy.content = .text(await expand(text, registry: registry, secretLookup: secretLookup))
                    expandedParts.append(copy)
                } else {
                    expandedParts.append(part)
                }
            }
            return .multipart(expandedParts)
        case let .graphql(query, variables, operationName):
            let q = query.contains("{{") ? await expand(query, registry: registry, secretLookup: secretLookup) : query
            let v: String?
            if let variables, variables.contains("{{") {
                v = await expand(variables, registry: registry, secretLookup: secretLookup)
            } else {
                v = variables
            }
            let op: String?
            if let operationName, operationName.contains("{{") {
                op = await expand(operationName, registry: registry, secretLookup: secretLookup)
            } else {
                op = operationName
            }
            return .graphql(query: q, variables: v, operationName: op)
        }
    }

    // MARK: - Parser

    private struct MustacheSpan {
        let closeStart: Int
        let endIndex: Int
    }

    /// Scans from `openIndex` (`{{`) to its matching `}}`, respecting quoted strings and nested `{{...}}`.
    private static func scanMustacheSpan(chars: [Character], openIndex: Int) -> MustacheSpan? {
        let count = chars.count
        var i = openIndex + 2
        var depth = 1
        var quote: Character? = nil
        var escaped = false

        while i < count {
            let c = chars[i]
            if let q = quote {
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == q {
                    quote = nil
                }
                i += 1
                continue
            }

            if c == "\"" || c == "'" {
                quote = c
                i += 1
                continue
            }

            if i + 1 < count, c == "{", chars[i + 1] == "{" {
                depth += 1
                i += 2
                continue
            }

            if i + 1 < count, c == "}", chars[i + 1] == "}" {
                depth -= 1
                if depth == 0 {
                    return MustacheSpan(closeStart: i, endIndex: i + 2)
                }
                i += 2
                continue
            }

            i += 1
        }
        return nil
    }

    private struct ParsedCall {
        let name: String
        let args: [String]
    }

    /// Parses `funcName(arg1, arg2)` from inside `{{ ... }}`. Returns `nil` for plain variables.
    private static func parseFunctionCall(
        _ inner: String,
        secretLookup: (@Sendable (String) -> String?)?
    ) -> ParsedCall? {
        let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(")"), let openParen = trimmed.firstIndex(of: "(") else {
            return nil
        }

        let name = String(trimmed[..<openParen]).trimmingCharacters(in: .whitespaces)
        guard isValidIdentifier(name) else {
            return nil
        }

        let argsStart = trimmed.index(after: openParen)
        let argsEnd = trimmed.index(before: trimmed.endIndex)
        let rawArgs = String(trimmed[argsStart..<argsEnd])
        let trimmedArgs = rawArgs.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedArgs.isEmpty {
            return ParsedCall(name: name, args: [])
        }

        guard let tokens = splitArguments(rawArgs) else {
            return nil
        }

        let resolved = tokens.map { token -> String in
            if token.isQuoted {
                return token.value
            }
            return resolveUnquotedArgument(token.value, secretLookup: secretLookup)
        }
        return ParsedCall(name: name, args: resolved)
    }

    private struct ArgToken {
        let value: String
        let isQuoted: Bool
    }

    private static func splitArguments(_ raw: String) -> [ArgToken]? {
        let chars = Array(raw)
        var tokens: [ArgToken] = []
        var current = ""
        var i = 0

        func flushToken(_ segment: String) -> ArgToken? {
            let trimmed = segment.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return ArgToken(value: "", isQuoted: false)
            }
            if (trimmed.hasPrefix("\"") && trimmed.hasSuffix("\""))
                || (trimmed.hasPrefix("'") && trimmed.hasSuffix("'")),
               trimmed.count >= 2 {
                let inner = String(trimmed.dropFirst().dropLast())
                return ArgToken(value: unescapeQuoted(inner), isQuoted: true)
            }
            return ArgToken(value: trimmed, isQuoted: false)
        }

        var quote: Character? = nil
        var escaped = false
        var braceDepth = 0

        while i < chars.count {
            let c = chars[i]
            if let q = quote {
                current.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == q {
                    quote = nil
                }
                i += 1
                continue
            }

            if c == "\"" || c == "'" {
                quote = c
                current.append(c)
                i += 1
                continue
            }

            if c == "{" {
                braceDepth += 1
                current.append(c)
                i += 1
                continue
            }

            if c == "}" {
                braceDepth = max(0, braceDepth - 1)
                current.append(c)
                i += 1
                continue
            }

            if c == "," && braceDepth == 0 {
                guard let token = flushToken(current) else { return nil }
                tokens.append(token)
                current = ""
                i += 1
                continue
            }

            current.append(c)
            i += 1
        }

        if quote != nil {
            return nil
        }

        guard let finalToken = flushToken(current) else { return nil }
        tokens.append(finalToken)
        return tokens
    }

    private static func resolveUnquotedArgument(
        _ raw: String,
        secretLookup: (@Sendable (String) -> String?)?
    ) -> String {
        guard let secretLookup else { return raw }

        // Support `{{secretName}}` embedded inside an argument.
        if raw.contains("{{") {
            var out = ""
            var rest = Substring(raw)
            while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
                out += rest[..<open.lowerBound]
                let key = rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
                if !key.isEmpty, let resolved = secretLookup(key) {
                    out += resolved
                } else {
                    out += rest[open.lowerBound..<close.upperBound]
                }
                rest = rest[close.upperBound...]
            }
            out += rest
            return out
        }

        // Support bare variable/secret identifier lookup (e.g. `hmacSha256(apiSecret, payload)`).
        if let resolved = secretLookup(raw) {
            return resolved
        }
        return raw
    }

    private static func unescapeQuoted(_ text: String) -> String {
        var out = ""
        var escaped = false
        for c in text {
            if escaped {
                switch c {
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                case "\\": out.append("\\")
                case "\"": out.append("\"")
                case "'": out.append("'")
                default: out.append(c)
                }
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else {
                out.append(c)
            }
        }
        if escaped { out.append("\\") }
        return out
    }

    private static func isValidIdentifier(_ value: String) -> Bool {
        guard let first = value.unicodeScalars.first else { return false }
        let validFirst = (first >= "a" && first <= "z") || (first >= "A" && first <= "Z") || first == "_"
        guard validFirst else { return false }
        return value.unicodeScalars.allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
        }
    }
}
