import Foundation
import SpeclyCore

/// Something about a parameter value that does not match the spec. Text is Specly's own wording.
public struct ParameterFinding: Sendable, Codable, Equatable {
    public enum Code: String, Sendable, Codable {
        case required, type, `enum`, pattern, minimum, maximum, exclusiveMinimum, exclusiveMaximum, multipleOf
        case minLength, maxLength, format, minItems, maxItems, uniqueItems
    }

    public var code: Code
    /// The array item the finding is about (0-based), or nil for the whole value.
    public var item: Int?
    /// What the spec asks for: a type name, the enum list, a bound, a pattern or a format name.
    public var expected: JSONNode?
    /// The value (or item) as given.
    public var actual: String?
    public var message: String

    public init(code: Code, item: Int? = nil, expected: JSONNode? = nil, actual: String? = nil, message: String) {
        self.code = code
        self.item = item
        self.expected = expected
        self.actual = actual
        self.message = message
    }
}

/// Values the spec offers for a parameter, as the editor shows them (strings as they are, arrays as the editor's
/// comma list, other values as compact JSON).
public struct ParameterSuggestions: Sendable, Codable, Equatable {
    public var enumValues: [String]
    public var defaultValue: String?
    /// `example` and `examples` of the parameter and its schema, and Swagger `x-example`, first seen first.
    public var examples: [String]

    public init(enumValues: [String] = [], defaultValue: String? = nil, examples: [String] = []) {
        self.enumValues = enumValues
        self.defaultValue = defaultValue
        self.examples = examples
    }
}

/// Checks parameter values (path, query, header, cookie) against the spec, and lists the values it suggests.
public struct ParameterChecker: Sendable {
    private let root: JSONNode
    private let format: SpecFormat
    private static let maxDepth = 16

    public init(_ parsed: ParsedSpec) {
        root = parsed.document.root
        format = parsed.spec.format
    }

    // MARK: Checks

    /// Findings for a value as the editor holds it after variable resolution; nil or empty means not given.
    /// A value that is not given is only checked for `required` (path parameters are always required).
    /// Arrays are split into items as the request serializer does (style, explode, Swagger `collectionFormat`)
    /// and each item is checked against `items`. Objects (`deepObject`, exploded form objects) are not checked.
    public func check(_ value: String?, for parameter: APIParameter) -> [ParameterFinding] {
        guard let value, !value.isEmpty else {
            if parameter.required || parameter.location == .path {
                return [ParameterFinding(code: .required, message: "a value is required")]
            }
            return []
        }
        guard let schema = schemaNode(for: parameter) else { return [] }
        let resolved = flatten(schema)
        if Self.types(of: resolved).first == "array" {
            let items = self.items(value, for: parameter)
            var findings = arrayFindings(items, schema: resolved)
            let itemSchema = resolved["items"].map(flatten) ?? .object(JSONObject())
            for (index, item) in items.enumerated() {
                findings += scalarFindings(item, schema: itemSchema).map { finding in
                    var finding = finding
                    finding.item = index
                    finding.message = "item \(index + 1): " + finding.message
                    return finding
                }
            }
            return findings
        }
        if Self.types(of: resolved).first == "object" { return [] }
        return scalarFindings(value, schema: resolved)
    }

    /// The items of an array value, split the way the request serializer splits it.
    func items(_ value: String, for parameter: APIParameter) -> [String] {
        let node = parameterNode(parameter)
        let style: ParameterStyle
        var explode: Bool
        if format == .swagger20 {
            let picked = ParameterStyle.swagger2(collectionFormat: node?["collectionFormat"]?.stringValue,
                                                 location: parameter.location.rawValue)
            style = picked?.style ?? .simple
            explode = picked?.explode ?? false
        } else {
            let fallback: ParameterStyle = parameter.location == .query || parameter.location == .cookie ? .form : .simple
            style = node?["style"]?.stringValue.flatMap(ParameterStyle.init(rawValue:)) ?? fallback
            explode = style.defaultExplode
            if let flag = node?["explode"]?.boolValue { explode = flag }
        }
        return ParameterSerializer.items(fromEditorText: value, style: style, explode: explode)
    }

    private func arrayFindings(_ items: [String], schema: JSONNode) -> [ParameterFinding] {
        var findings: [ParameterFinding] = []
        if let min = schema["minItems"]?.intValue, items.count < min {
            findings.append(ParameterFinding(
                code: .minItems, expected: .int(min), actual: String(items.count),
                message: "expected at least \(Self.counted(min, "item")), got \(items.count)"))
        }
        if let max = schema["maxItems"]?.intValue, items.count > max {
            findings.append(ParameterFinding(
                code: .maxItems, expected: .int(max), actual: String(items.count),
                message: "expected at most \(Self.counted(max, "item")), got \(items.count)"))
        }
        if schema["uniqueItems"]?.boolValue == true {
            var seen: Set<String> = []
            var reported: Set<String> = []
            for item in items where !seen.insert(item).inserted && reported.insert(item).inserted {
                findings.append(ParameterFinding(code: .uniqueItems, actual: item, message: "expected unique items, got \(Self.quote(item)) more than once"))
            }
        }
        return findings
    }

    private func scalarFindings(_ text: String, schema: JSONNode) -> [ParameterFinding] {
        // anyOf / oneOf: fine when a branch fits; otherwise the first branch's findings.
        for keyword in ["anyOf", "oneOf"] {
            if let branches = schema[keyword]?.arrayValue, !branches.isEmpty {
                var first: [ParameterFinding]?
                for branch in branches {
                    let findings = scalarFindings(text, schema: flatten(branch))
                    if findings.isEmpty { return [] }
                    if first == nil { first = findings }
                }
                return first ?? []
            }
        }
        let types = Self.types(of: schema).filter { $0 != "null" }
        // The value as a JSON value of the first type it reads as.
        var value: JSONNode = .string(text)
        if !types.isEmpty {
            var read: JSONNode?
            for type in types {
                if let node = Self.read(text, as: type) { read = node; break }
            }
            guard let read else {
                let expected: JSONNode = types.count == 1 ? .string(types[0]) : .array(types.map(JSONNode.string))
                return [ParameterFinding(
                    code: .type, expected: expected, actual: text,
                    message: "expected \(types.map(Self.typeWords).joined(separator: " or ")), got \(Self.quote(text))")]
            }
            value = read
        }
        var findings: [ParameterFinding] = []
        if let options = schema["enum"]?.arrayValue, !options.contains(where: { Self.matches($0, value, text) }) {
            let list = options.map(Self.display).joined(separator: ", ")
            findings.append(ParameterFinding(code: .enum, expected: .array(options), actual: text, message: "expected one of \(list), got \(Self.quote(text))"))
            return findings
        }
        if let number = value.doubleValue {
            findings += numberFindings(number, text: text, schema: schema)
        }
        if case .string(let string) = value {
            findings += stringFindings(string, schema: schema)
        }
        if let name = schema["format"]?.stringValue, let finding = Self.formatFinding(name, text: text, value: value) {
            findings.append(finding)
        }
        return findings
    }

    private func numberFindings(_ number: Double, text: String, schema: JSONNode) -> [ParameterFinding] {
        var findings: [ParameterFinding] = []
        // 3.0 / 2.0 write exclusive bounds as booleans next to minimum / maximum; 3.1 as numbers.
        let exclusiveMinFlag = schema["exclusiveMinimum"]?.boolValue == true
        let exclusiveMaxFlag = schema["exclusiveMaximum"]?.boolValue == true
        if let min = schema["minimum"] {
            if let bound = min.doubleValue {
                if exclusiveMinFlag, number <= bound {
                    findings.append(ParameterFinding(code: .exclusiveMinimum, expected: min, actual: text, message: "expected more than \(min.jsonText()), got \(text)"))
                } else if number < bound {
                    findings.append(ParameterFinding(code: .minimum, expected: min, actual: text, message: "expected at least \(min.jsonText()), got \(text)"))
                }
            }
        }
        if let max = schema["maximum"], let bound = max.doubleValue {
            if exclusiveMaxFlag, number >= bound {
                findings.append(ParameterFinding(code: .exclusiveMaximum, expected: max, actual: text, message: "expected less than \(max.jsonText()), got \(text)"))
            } else if number > bound {
                findings.append(ParameterFinding(code: .maximum, expected: max, actual: text, message: "expected at most \(max.jsonText()), got \(text)"))
            }
        }
        if let min = schema["exclusiveMinimum"], let bound = min.doubleValue, number <= bound {
            findings.append(ParameterFinding(code: .exclusiveMinimum, expected: min, actual: text, message: "expected more than \(min.jsonText()), got \(text)"))
        }
        if let max = schema["exclusiveMaximum"], let bound = max.doubleValue, number >= bound {
            findings.append(ParameterFinding(code: .exclusiveMaximum, expected: max, actual: text, message: "expected less than \(max.jsonText()), got \(text)"))
        }
        if let step = schema["multipleOf"], let divisor = step.doubleValue, divisor > 0 {
            let quotient = number / divisor
            if abs(quotient - quotient.rounded()) > 1e-9 {
                findings.append(ParameterFinding(code: .multipleOf, expected: step, actual: text, message: "expected a multiple of \(step.jsonText()), got \(text)"))
            }
        }
        return findings
    }

    private func stringFindings(_ string: String, schema: JSONNode) -> [ParameterFinding] {
        var findings: [ParameterFinding] = []
        // JSON Schema counts lengths in code points.
        let length = string.unicodeScalars.count
        if let min = schema["minLength"]?.intValue, length < min {
            findings.append(ParameterFinding(code: .minLength, expected: .int(min), actual: string, message: "expected at least \(Self.counted(min, "character")), got \(length)"))
        }
        if let max = schema["maxLength"]?.intValue, length > max {
            findings.append(ParameterFinding(code: .maxLength, expected: .int(max), actual: string, message: "expected at most \(Self.counted(max, "character")), got \(length)"))
        }
        if let pattern = schema["pattern"]?.stringValue, let regex = try? NSRegularExpression(pattern: pattern) {
            let range = NSRange(string.startIndex..., in: string)
            if regex.firstMatch(in: string, range: range) == nil {
                findings.append(ParameterFinding(code: .pattern, expected: .string(pattern), actual: string, message: "expected text matching \(pattern), got \(Self.quote(string))"))
            }
        }
        return findings
    }

    // MARK: Suggestions

    /// The values the spec offers for a parameter: its enum, default and examples.
    public func suggestions(for parameter: APIParameter) -> ParameterSuggestions {
        let node = parameterNode(parameter)
        let schema = schemaNode(for: parameter).map(flatten)
        let isArray = schema.map { Self.types(of: $0).first == "array" } ?? false
        var out = ParameterSuggestions()
        let enumNode = schema?["enum"] ?? (isArray ? schema?["items"].map(flatten)?["enum"] : nil)
        out.enumValues = Self.unique((enumNode?.arrayValue ?? []).map(Self.display))
        out.defaultValue = (schema?["default"] ?? node?["default"]).map(Self.display)
        var examples: [JSONNode] = []
        if let example = node?["example"] { examples.append(example) }
        for (_, entry) in node?["examples"]?.objectValue ?? JSONObject() {
            let resolved = entry["$ref"]?.stringValue.flatMap { root.value(at: $0) } ?? entry
            if let value = resolved["value"] { examples.append(value) }
        }
        if let example = node?["x-example"] { examples.append(example) }
        if let example = schema?["example"] { examples.append(example) }
        examples += schema?["examples"]?.arrayValue ?? []
        out.examples = Self.unique(examples.map(Self.display))
        return out
    }

    // MARK: Schema access

    private func parameterNode(_ parameter: APIParameter) -> JSONNode? {
        root.value(at: parameter.pointer)
    }

    /// The parameter's schema in the source document. Swagger 2.0 keeps the schema keywords on the parameter.
    private func schemaNode(for parameter: APIParameter) -> JSONNode? {
        if format == .swagger20 { return parameterNode(parameter) }
        guard let pointer = parameter.schema?.pointer else { return nil }
        return root.value(at: pointer)
    }

    /// Follows `$ref`s and merges `allOf` parts (later keywords win), so the checks read one object.
    private func flatten(_ node: JSONNode) -> JSONNode {
        var current = node
        for _ in 0..<Self.maxDepth {
            guard let ref = current["$ref"]?.stringValue else { break }
            guard let target = root.value(at: ref) else { return .object(JSONObject()) }
            current = target
        }
        guard var object = current.objectValue else { return current }
        if let parts = object["allOf"]?.arrayValue {
            object["allOf"] = nil
            var merged = JSONObject()
            for part in parts {
                for (key, value) in flatten(part).objectValue ?? JSONObject() { merged[key] = value }
            }
            for (key, value) in object { merged[key] = value }
            object = merged
        }
        return .object(object)
    }

    static func types(of schema: JSONNode) -> [String] {
        switch schema["type"] {
        case .string(let type): return [type]
        case .array(let types): return types.compactMap(\.stringValue)
        default:
            if schema["items"] != nil { return ["array"] }
            if schema["properties"] != nil { return ["object"] }
            return []
        }
    }

    // MARK: Reading values

    /// The text as a value of a JSON type, or nil when it does not read as one.
    static func read(_ text: String, as type: String) -> JSONNode? {
        switch type {
        case "string": return .string(text)
        case "integer":
            guard text.range(of: #"^-?(0|[1-9][0-9]*)$"#, options: .regularExpression) != nil else { return nil }
            if let value = Int(text) { return .int(value) }
            return Double(text).map(JSONNode.double)
        case "number":
            guard text.range(of: #"^-?(0|[1-9][0-9]*)(\.[0-9]+)?([eE][+-]?[0-9]+)?$"#, options: .regularExpression) != nil else { return nil }
            if let value = Int(text) { return .int(value) }
            return Double(text).map(JSONNode.double)
        case "boolean":
            return text == "true" ? .bool(true) : text == "false" ? .bool(false) : nil
        case "null":
            return text == "null" ? .null : nil
        default:
            return .string(text)
        }
    }

    /// An enum entry matches by value (`5` matches `5.0`), or as text for strings.
    private static func matches(_ option: JSONNode, _ value: JSONNode, _ text: String) -> Bool {
        if option == value { return true }
        return display(option) == text
    }

    // MARK: Formats

    static let int32Range = Int64(Int32.min)...Int64(Int32.max)

    static func formatFinding(_ name: String, text: String, value: JSONNode) -> ParameterFinding? {
        func finding(_ words: String) -> ParameterFinding {
            ParameterFinding(code: .format, expected: .string(name), actual: text, message: "expected \(words), got \(quote(text))")
        }
        switch name {
        case "int32":
            guard let number = Int64(text), int32Range.contains(number) else {
                return value.doubleValue == nil ? nil : finding("an int32 (-2147483648 to 2147483647)")
            }
            return nil
        case "int64":
            guard value.doubleValue != nil else { return nil }
            return Int64(text) == nil && text.range(of: #"^-?[0-9]+$"#, options: .regularExpression) != nil
                ? finding("an int64 (-9223372036854775808 to 9223372036854775807)") : nil
        case "date": return isDate(text) ? nil : finding("a date (YYYY-MM-DD)")
        case "date-time": return isDateTime(text) ? nil : finding("a date-time (RFC 3339, such as 2026-01-01T00:00:00Z)")
        case "time": return isTime(text) ? nil : finding("a time (RFC 3339, such as 00:00:00Z)")
        case "uuid":
            return text.range(of: #"^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$"#, options: .regularExpression) != nil
                ? nil : finding("a UUID")
        case "email", "idn-email":
            return text.range(of: #"^[^\s@]+@[^\s@]+$"#, options: .regularExpression) != nil && !text.hasSuffix(".")
                ? nil : finding("an email address")
        case "ipv4": return isIPv4(text) ? nil : finding("an IPv4 address")
        case "uri", "url":
            return text.range(of: #"^[A-Za-z][A-Za-z0-9+.-]*:[^\s]+$"#, options: .regularExpression) != nil ? nil : finding("an absolute URI")
        default:
            return nil
        }
    }

    static func isDate(_ text: String) -> Bool {
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]), (1...12).contains(month)
        else { return false }
        let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
        let days = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1]
        return (1...days).contains(day)
    }

    static func isTime(_ text: String) -> Bool {
        let pattern = #"^([01][0-9]|2[0-3]):([0-5][0-9]):([0-5][0-9]|60)(\.[0-9]+)?([Zz]|[+-]([01][0-9]|2[0-3]):[0-5][0-9])$"#
        return text.range(of: pattern, options: .regularExpression) != nil
    }

    static func isDateTime(_ text: String) -> Bool {
        guard let separator = text.firstIndex(where: { $0 == "T" || $0 == "t" }) else { return false }
        return isDate(String(text[..<separator])) && isTime(String(text[text.index(after: separator)...]))
    }

    static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }), let n = Int(part) else { return false }
            return n <= 255 && (part.count == 1 || part.first != "0")
        }
    }

    // MARK: Text

    private static func typeWords(_ type: String) -> String {
        switch type {
        case "integer": "an integer"
        case "number": "a number"
        case "boolean": "true or false"
        case "null": "null"
        case "array": "a list"
        case "object": "an object"
        default: "text"
        }
    }

    /// A value as the editor shows it: strings as they are, arrays as a comma list, others as compact JSON.
    static func display(_ node: JSONNode) -> String {
        switch node {
        case .string(let value): value
        case .array(let items): items.map(display).joined(separator: ",")
        default: node.jsonText()
        }
    }

    private static func quote(_ text: String) -> String {
        let cut = text.count > 60 ? String(text.prefix(57)) + "..." : text
        return "\"\(cut)\""
    }

    private static func counted(_ count: Int, _ word: String) -> String {
        "\(count) \(word)\(count == 1 ? "" : "s")"
    }

    private static func unique(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.filter { seen.insert($0).inserted }
    }
}
