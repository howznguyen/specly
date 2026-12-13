import JSONSchema
import SpeclyCore

// Conversions between ``JSONNode`` (SpeclyCore) and swift-json-schema's `JSONValue`. They stay here so
// SpeclyCore does not depend on the validator library.
extension JSONNode {
    init(_ value: JSONValue) {
        switch value {
        case .null: self = .null
        case .boolean(let flag): self = .bool(flag)
        case .string(let text): self = .string(text)
        case .numberLiteral(let number):
            if number.isInteger, let int = try? number.integerValue() {
                self = .int(int)
            } else {
                self = .double((try? number.doubleValue()) ?? .nan)
            }
        case .array(let items): self = .array(items.map(JSONNode.init))
        case .object(let dict):
            var object = JSONObject()
            for (key, item) in dict { object[key] = JSONNode(item) }
            self = .object(object)
        }
    }

    /// This value as a swift-json-schema value (for validation). Non-finite numbers become `null`.
    var schemaValue: JSONValue {
        switch self {
        case .null: return .null
        case .bool(let value): return .boolean(value)
        case .int(let value): return .integer(value)
        case .double(let value): return value.isFinite ? .number(value) : .null
        case .string(let value): return .string(value)
        case .array(let items): return .array(items.map(\.schemaValue))
        case .object(let object):
            // Build the library's ordered dictionary without naming its type (it lives in a transitive dependency).
            guard case .object(var members) = JSONValue.object([:]) else { return .null }
            members.reserveCapacity(object.count)
            for (key, value) in object { members[key] = value.schemaValue }
            return .object(members)
        }
    }
}
