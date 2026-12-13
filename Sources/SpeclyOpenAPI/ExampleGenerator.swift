import Foundation
import SpeclyCore

/// Makes a sample value from a schema, to prefill request bodies built from a spec.
///
/// Output is deterministic: the same schema always gives the same value, with object keys in schema order.
/// Rules, first match wins:
/// 1. The schema's own `example`, else the first of `examples` (3.1), else `default`, else `const`, else the first `enum` value.
/// 2. `allOf`: the object examples of every part merged (later parts add keys). `oneOf` / `anyOf`: the first branch that is not `{type: null}`.
/// 3. By type (the first non-null one; with no `type`, `properties` means object and `items` means array):
///    - object: every property in order; for a request `readOnly` ones are left out, for a response `writeOnly` ones.
///    - array: the item example, repeated `minItems` times (at least once).
///    - string: by `format` (see ``ExampleGenerator/formatSamples``), else `"string"`, padded or cut to fit `minLength` / `maxLength`.
///    - integer / number: `minimum` (plus one if exclusive), else `maximum` if it is below zero, else `0`.
///    - boolean: `true`. null: `null`.
/// 4. A `$ref` loop stops: the looping property is left out, a looping array item gives `[]`, anything else `null`.
public struct ExampleGenerator: Sendable {
    /// What the example is for. It decides whether `readOnly` or `writeOnly` properties are left out.
    public enum Purpose: String, Sendable, Codable {
        case request, response
    }

    /// Sample strings per `format`.
    public static let formatSamples: [String: String] = [
        "date-time": "2026-01-01T00:00:00Z",
        "date": "2026-01-01",
        "time": "00:00:00Z",
        "email": "user@example.com",
        "idn-email": "user@example.com",
        "uri": "https://example.com",
        "url": "https://example.com",
        "iri": "https://example.com",
        "uri-reference": "/example",
        "hostname": "example.com",
        "ipv4": "192.0.2.1",
        "ipv6": "2001:db8::1",
        "uuid": "00000000-0000-4000-8000-000000000000",
        "byte": "U3BlY2x5",
        "binary": "",
        "password": "password",
        "duration": "P1D",
    ]

    private static let maxDepth = 16
    private let root: JSONNode

    public init(_ parsed: ParsedSpec) {
        root = SchemaDialect.validationDocument(parsed.document)
    }

    /// An example for the schema at a pointer (`#/components/schemas/User`). `nil` when nothing is there.
    public func example(schemaAt pointer: String, purpose: Purpose = .request) -> JSONNode? {
        guard let tokens = Pointer.tokens(pointer), let schema = root.value(at: tokens) else { return nil }
        var stack = [Pointer.fragment(tokens)]
        return value(for: schema, purpose: purpose, stack: &stack, depth: 0) ?? .null
    }

    /// An example request body for an operation: the media type's own `example` / `examples` first, then the schema.
    /// Picks `mediaType` when given, else the first JSON media type, else the first one.
    public func requestBodyExample(for operation: APIOperation, mediaType: String? = nil) -> JSONNode? {
        guard let body = operation.requestBody, !body.content.isEmpty else { return nil }
        let media = mediaType.flatMap { MediaTypeInfo.match($0, in: body.content) }
            ?? body.content.first { MediaTypeInfo.isJSON($0.mediaType) }
            ?? body.content[0]
        if let pointer = media.schema?.pointer, var tokens = Pointer.tokens(pointer), tokens.last == "schema" {
            tokens.removeLast()
            let entry = root.value(at: tokens)
            if let example = entry?["example"] { return example }
            if let first = entry?["examples"]?.objectValue?.members.first?.value {
                if let value = first["value"] { return value }
                if let ref = first["$ref"]?.stringValue, let value = root.value(at: ref)?["value"] { return value }
            }
        }
        if let pointer = media.schema?.pointer { return example(schemaAt: pointer, purpose: .request) }
        return nil
    }

    // MARK: Generation

    private func value(for node: JSONNode, purpose: Purpose, stack: inout [String], depth: Int) -> JSONNode? {
        guard depth < Self.maxDepth else { return nil }
        if case .bool(let allowed) = node { return allowed ? .null : nil }
        if let ref = node["$ref"]?.stringValue {
            guard let tokens = Pointer.tokens(ref), let target = root.value(at: tokens) else { return nil }
            let key = Pointer.fragment(tokens)
            guard !stack.contains(key) else { return nil }
            stack.append(key)
            defer { stack.removeLast() }
            return value(for: target, purpose: purpose, stack: &stack, depth: depth + 1)
        }
        guard let schema = node.objectValue else { return .null }

        if let example = schema["example"] { return example }
        if let first = schema["examples"]?.arrayValue?.first { return first }
        if let value = schema["default"] { return value }
        if let value = schema["const"] { return value }
        if let first = schema["enum"]?.arrayValue?.first(where: { $0 != .null }) ?? schema["enum"]?.arrayValue?.first {
            return first
        }

        if let parts = schema["allOf"]?.arrayValue, !parts.isEmpty {
            var merged = JSONObject()
            var fallback: JSONNode?
            for part in parts {
                guard let piece = value(for: part, purpose: purpose, stack: &stack, depth: depth + 1) else { continue }
                if let object = piece.objectValue {
                    for (key, item) in object { merged[key] = item }
                } else if fallback == nil {
                    fallback = piece
                }
            }
            // Properties next to `allOf` add to the merged object.
            if schema["properties"] != nil, let own = objectExample(schema, purpose: purpose, stack: &stack, depth: depth)?.objectValue {
                for (key, item) in own { merged[key] = item }
            }
            return merged.isEmpty ? (fallback ?? .object(merged)) : .object(merged)
        }
        for keyword in ["oneOf", "anyOf"] {
            if let branches = schema[keyword]?.arrayValue, !branches.isEmpty {
                let branch = branches.first { $0["type"]?.stringValue != "null" } ?? branches[0]
                return value(for: branch, purpose: purpose, stack: &stack, depth: depth + 1)
            }
        }

        switch primaryType(schema) {
        case "object": return objectExample(schema, purpose: purpose, stack: &stack, depth: depth)
        case "array":
            guard let items = schema["items"] else { return .array([]) }
            guard let item = value(for: items, purpose: purpose, stack: &stack, depth: depth + 1) else { return .array([]) }
            let count = max(schema["minItems"]?.intValue ?? 1, 1)
            return .array(Array(repeating: item, count: min(count, 16)))
        case "string": return .string(stringExample(schema))
        case "integer": return .int(Int(numberExample(schema, integer: true)))
        case "number":
            let number = numberExample(schema, integer: false)
            return number.rounded() == number ? .int(Int(number)) : .double(number)
        case "boolean": return .bool(true)
        default: return .null
        }
    }

    private func primaryType(_ schema: JSONObject) -> String? {
        switch schema["type"] {
        case .string(let type): return type
        case .array(let types): return types.compactMap(\.stringValue).first { $0 != "null" } ?? "null"
        default:
            if schema["properties"] != nil || schema["additionalProperties"] != nil { return "object" }
            if schema["items"] != nil { return "array" }
            return nil
        }
    }

    private func objectExample(_ schema: JSONObject, purpose: Purpose, stack: inout [String], depth: Int) -> JSONNode? {
        var object = JSONObject()
        for (name, property) in schema["properties"]?.objectValue ?? JSONObject() {
            let resolved = property["$ref"]?.stringValue.flatMap { root.value(at: $0) } ?? property
            if purpose == .request && resolved["readOnly"]?.boolValue == true { continue }
            if purpose == .response && resolved["writeOnly"]?.boolValue == true { continue }
            if let item = value(for: property, purpose: purpose, stack: &stack, depth: depth + 1) {
                object[name] = item
            }
        }
        return .object(object)
    }

    private func stringExample(_ schema: JSONObject) -> String {
        var text = schema["format"]?.stringValue.flatMap { Self.formatSamples[$0] } ?? "string"
        if let min = schema["minLength"]?.intValue, text.count < min {
            text += String(repeating: "x", count: min - text.count)
        }
        if let max = schema["maxLength"]?.intValue, text.count > max {
            text = String(text.prefix(max))
        }
        return text
    }

    private func numberExample(_ schema: JSONObject, integer: Bool) -> Double {
        // After conversion to 2020-12 an exclusive bound is a number in `exclusiveMinimum` / `exclusiveMaximum`.
        if let min = schema["minimum"]?.doubleValue { return integer ? min.rounded(.up) : min }
        if let min = schema["exclusiveMinimum"]?.doubleValue { return integer ? min.rounded(.down) + 1 : min + 1 }
        if let max = schema["maximum"]?.doubleValue, max < 0 { return integer ? max.rounded(.down) : max }
        if let max = schema["exclusiveMaximum"]?.doubleValue, max <= 0 { return integer ? max.rounded(.up) - 1 : max - 1 }
        return 0
    }
}
