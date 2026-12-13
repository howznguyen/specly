import Foundation
import Yams

/// A JSON value that keeps the key order of objects.
///
/// Specs and response bodies are read into this type. Key order matters for deterministic output
/// (example bodies, diffs, findings), so objects are stored as ``JSONObject``.
/// Numbers compare by value: `1` equals `1.0`.
public enum JSONNode: Sendable, Hashable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONNode])
    case object(JSONObject)

    /// The object's members, or `nil` when this is not an object.
    public var objectValue: JSONObject? {
        if case .object(let object) = self { return object }
        return nil
    }

    /// The array's items, or `nil` when this is not an array.
    public var arrayValue: [JSONNode]? {
        if case .array(let items) = self { return items }
        return nil
    }

    /// The string, or `nil` when this is not a string.
    public var stringValue: String? {
        if case .string(let value) = self { return value }
        return nil
    }

    /// The boolean, or `nil` when this is not a boolean.
    public var boolValue: Bool? {
        if case .bool(let value) = self { return value }
        return nil
    }

    /// The number as a `Double`, or `nil` when this is not a number.
    public var doubleValue: Double? {
        switch self {
        case .int(let value): Double(value)
        case .double(let value): value
        default: nil
        }
    }

    /// The number as an `Int` when it is integral, otherwise `nil`.
    public var intValue: Int? {
        switch self {
        case .int(let value): value
        case .double(let value) where value.rounded() == value && abs(value) < 9.0e15: Int(value)
        default: nil
        }
    }

    /// Member lookup for objects; `nil` for other kinds or a missing key.
    public subscript(key: String) -> JSONNode? {
        objectValue?[key]
    }

    /// The JSON Schema type name of this value: `null`, `boolean`, `integer`, `number`, `string`, `array` or `object`.
    public var jsonTypeName: String {
        switch self {
        case .null: "null"
        case .bool: "boolean"
        case .int: "integer"
        case .double(let value): value.rounded() == value ? "integer" : "number"
        case .string: "string"
        case .array: "array"
        case .object: "object"
        }
    }

    public static func == (lhs: JSONNode, rhs: JSONNode) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): true
        case (.bool(let a), .bool(let b)): a == b
        case (.string(let a), .string(let b)): a == b
        case (.array(let a), .array(let b)): a == b
        case (.object(let a), .object(let b)): a == b
        case (.int, .int), (.int, .double), (.double, .int), (.double, .double):
            lhs.doubleValue == rhs.doubleValue
        default: false
        }
    }

    public func hash(into hasher: inout Hasher) {
        switch self {
        case .null: hasher.combine(0)
        case .bool(let value): hasher.combine(value)
        case .int, .double: hasher.combine(doubleValue)
        case .string(let value): hasher.combine(value)
        case .array(let items): hasher.combine(items)
        case .object(let object): hasher.combine(object)
        }
    }
}

/// An ordered JSON object. Equality ignores key order, like JSON itself.
public struct JSONObject: Sendable, Hashable, Sequence {
    /// Keys in document order.
    public private(set) var keys: [String] = []
    private var storage: [String: JSONNode] = [:]

    /// An empty object.
    public init() {}

    /// An object with the given members in order. A repeated key keeps its first position and last value.
    public init(_ members: [(String, JSONNode)]) {
        for (key, value) in members { self[key] = value }
    }

    /// Number of members.
    public var count: Int { keys.count }

    /// `true` when the object has no members.
    public var isEmpty: Bool { keys.isEmpty }

    /// Reads, adds (at the end), replaces (in place) or removes (with `nil`) a member.
    public subscript(key: String) -> JSONNode? {
        get { storage[key] }
        set {
            if let newValue {
                if storage.updateValue(newValue, forKey: key) == nil { keys.append(key) }
            } else if storage.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }

    /// Members in document order.
    public var members: [(key: String, value: JSONNode)] {
        keys.compactMap { key in storage[key].map { (key, $0) } }
    }

    public func makeIterator() -> IndexingIterator<[(key: String, value: JSONNode)]> {
        members.makeIterator()
    }

    public static func == (lhs: JSONObject, rhs: JSONObject) -> Bool { lhs.storage == rhs.storage }
    public func hash(into hasher: inout Hasher) { hasher.combine(storage) }
}

extension JSONNode: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
    ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral, ExpressibleByFloatLiteral
{
    public init(stringLiteral value: String) { self = .string(value) }
    public init(integerLiteral value: Int) { self = .int(value) }
    public init(booleanLiteral value: Bool) { self = .bool(value) }
    public init(floatLiteral value: Double) { self = .double(value) }
    public init(arrayLiteral elements: JSONNode...) { self = .array(elements) }
    public init(dictionaryLiteral elements: (String, JSONNode)...) { self = .object(JSONObject(elements)) }
    public init(nilLiteral: ()) { self = .null }
}

// MARK: - Codable (plain JSON shape)

extension JSONNode: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONNode].self) {
            self = .array(value)
        } else {
            // Keyed decoding loses source order; sort keys so the result is at least stable.
            let dict = try container.decode([String: JSONNode].self)
            self = .object(JSONObject(dict.keys.sorted().compactMap { key in dict[key].map { (key, $0) } }))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let items): try container.encode(items)
        case .object(let object):
            var dict: [String: JSONNode] = [:]
            for (key, value) in object { dict[key] = value }
            try container.encode(dict)
        }
    }
}

// MARK: - Reading JSON and YAML

/// Why a document could not be read.
public struct DocumentReadError: Error, Sendable, Equatable, CustomStringConvertible {
    /// What went wrong, in one line (it names the line and column when they are known).
    public let message: String
    /// 1-based line of the problem, when known.
    public let line: Int?
    /// 1-based column of the problem on its line, counted in characters (grapheme clusters), when known.
    public let column: Int?
    /// Offset of the problem in UTF-8 bytes from the start of the text (0-based, a BOM counts), when known.
    public let offset: Int?
    public var description: String { message }

    package init(message: String, line: Int? = nil, column: Int? = nil, offset: Int? = nil) {
        self.message = message
        self.line = line
        self.column = column
        self.offset = offset
    }
}

extension JSONNode {
    /// Reads JSON text, keeping key order.
    public static func parseJSON(_ text: String) throws(DocumentReadError) -> JSONNode {
        try JSONReader.read(Data(text.utf8))
    }

    /// Reads JSON bytes (UTF-8), keeping key order.
    public static func parseJSON(_ data: Data) throws(DocumentReadError) -> JSONNode {
        try JSONReader.read(data)
    }

    /// Reads YAML text with YAML 1.2 core scalar rules: only `true`/`false` are booleans,
    /// dates stay strings, and mapping keys are always strings.
    public static func parseYAML(_ text: String) throws(DocumentReadError) -> JSONNode {
        let root: Node?
        do {
            root = try Yams.compose(yaml: text, YAMLCore.resolver)
        } catch {
            throw yamlFailure(error, text: text)
        }
        guard let root else { return .null }
        return try JSONNode(yaml: root, depth: 0)
    }

    /// Reads JSON or YAML. Text that starts with `{` or `[` is tried as JSON first.
    public static func parseDocument(_ data: Data) throws(DocumentReadError) -> JSONNode {
        guard var text = String(data: data, encoding: .utf8) else {
            throw DocumentReadError(message: "Document is not UTF-8 text")
        }
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let first = text.first { !$0.isWhitespace }
        if first == "{" || first == "[" {
            if let json = try? JSONReader.read(data) { return json }
        }
        return try parseYAML(text)
    }

    /// A YAML error with its position. Yams counts columns in Unicode scalars; ours are characters.
    private static func yamlFailure(_ error: Error, text: String) -> DocumentReadError {
        let mark: Mark?
        switch error as? YamlError {
        case .scanner(_, _, let m, _), .parser(_, _, let m, _), .composer(_, _, let m, _): mark = m
        default: mark = nil
        }
        guard let mark, let position = TextPosition(text: text, line: mark.line, scalarColumn: mark.column) else {
            return DocumentReadError(message: "Invalid YAML: \(error)")
        }
        return DocumentReadError(message: "Invalid YAML: \(error)", line: position.line, column: position.column, offset: position.offset)
    }

    private init(yaml node: Node, depth: Int) throws(DocumentReadError) {
        guard depth < 512 else { throw DocumentReadError(message: "YAML nesting is too deep") }
        switch node {
        case .scalar(let scalar):
            self = YAMLCore.scalar(scalar.string, tag: node.tag.rawValue)
        case .sequence(let sequence):
            var items: [JSONNode] = []
            for child in sequence { items.append(try JSONNode(yaml: child, depth: depth + 1)) }
            self = .array(items)
        case .mapping(let mapping):
            var object = JSONObject()
            for (key, value) in mapping {
                let name = key.scalar?.string ?? ""
                if name == "<<", key.tag.rawValue == Tag.Name.merge.rawValue {
                    // Merge keys: copy members that are not already set.
                    let merged = try JSONNode(yaml: value, depth: depth + 1)
                    let sources = merged.arrayValue ?? [merged]
                    for source in sources {
                        for (k, v) in source.objectValue ?? JSONObject() where object[k] == nil { object[k] = v }
                    }
                    continue
                }
                object[name] = try JSONNode(yaml: value, depth: depth + 1)
            }
            self = .object(object)
        case .alias:
            throw DocumentReadError(message: "Unresolved YAML alias")
        }
    }
}

// MARK: - Writing JSON

extension JSONNode {
    /// Compact JSON text with keys in document order. Non-finite numbers are written as `null`.
    public func jsonText(pretty: Bool = false) -> String {
        var out = ""
        write(into: &out, pretty: pretty, indent: 0)
        return out
    }

    private func write(into out: inout String, pretty: Bool, indent: Int) {
        switch self {
        case .null: out += "null"
        case .bool(let value): out += value ? "true" : "false"
        case .int(let value): out += String(value)
        case .double(let value):
            if !value.isFinite {
                out += "null"
            } else if value.rounded() == value && abs(value) < 1e15 {
                out += String(Int(value))
            } else {
                out += "\(value)"
            }
        case .string(let value): JSONNode.writeString(value, into: &out)
        case .array(let items):
            if items.isEmpty { out += "[]"; return }
            out += "["
            for (index, item) in items.enumerated() {
                if index > 0 { out += "," }
                if pretty { out += "\n" + String(repeating: "  ", count: indent + 1) }
                item.write(into: &out, pretty: pretty, indent: indent + 1)
            }
            if pretty { out += "\n" + String(repeating: "  ", count: indent) }
            out += "]"
        case .object(let object):
            if object.isEmpty { out += "{}"; return }
            out += "{"
            for (index, member) in object.members.enumerated() {
                if index > 0 { out += "," }
                if pretty { out += "\n" + String(repeating: "  ", count: indent + 1) }
                JSONNode.writeString(member.key, into: &out)
                out += pretty ? ": " : ":"
                member.value.write(into: &out, pretty: pretty, indent: indent + 1)
            }
            if pretty { out += "\n" + String(repeating: "  ", count: indent) }
            out += "}"
        }
    }

    private static func writeString(_ value: String, into out: inout String) {
        out += "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case let s where s.value < 0x20:
                out += String(format: "\\u%04x", s.value)
            default: out.unicodeScalars.append(scalar)
            }
        }
        out += "\""
    }
}
