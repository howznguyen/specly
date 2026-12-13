import Foundation
import SpeclyCore

/// Converts OpenAPI 3.0 and Swagger 2.0 schemas (a JSON Schema draft-04 dialect with extras) to
/// JSON Schema 2020-12, so one validator handles every spec family.
///
/// Changes that affect validation:
/// - `nullable: true` (3.0) and `x-nullable: true` (2.0) add `null` to `type` and to `enum`.
///   On a schema without `type` (a `$ref`, `allOf`, ...) the schema is wrapped in `anyOf: [schema, {type: null}]`.
/// - Boolean `exclusiveMinimum` / `exclusiveMaximum` become the numeric 2020-12 form (taking the value of `minimum` / `maximum`).
/// - Siblings of `$ref` are dropped: 3.0 and 2.0 ignore them, 2020-12 would apply them.
/// - Swagger `type: file` is dropped (no JSON check is possible).
///
/// `discriminator`, `xml`, `example`, `readOnly`, `writeOnly` and `externalDocs` are annotations and stay as they are.
enum SchemaDialect {
    /// The document ready for a 2020-12 validator. 3.1 documents are returned unchanged.
    static func validationDocument(_ document: SpecDocument) -> JSONNode {
        document.format == .openapi31 ? document.root : upgrade(document.root)
    }

    static func upgrade(_ node: JSONNode) -> JSONNode {
        switch node {
        case .array(let items):
            return .array(items.map(upgrade))
        case .object(let source):
            var object = JSONObject()
            for (key, value) in source { object[key] = upgrade(value) }
            return .object(upgradeSchemaKeywords(object))
        default:
            return node
        }
    }

    private static func upgradeSchemaKeywords(_ input: JSONObject) -> JSONObject {
        var object = input
        let nullable = object["nullable"]?.boolValue == true || object["x-nullable"]?.boolValue == true
        if object["nullable"]?.boolValue != nil { object["nullable"] = nil }
        if object["x-nullable"]?.boolValue != nil { object["x-nullable"] = nil }

        if let ref = object["$ref"]?.stringValue {
            let bare = JSONNode.object(JSONObject([("$ref", .string(ref))]))
            return nullable ? JSONObject([("anyOf", [bare, ["type": "null"]])]) : JSONObject([("$ref", .string(ref))])
        }

        for (exclusive, bound) in [("exclusiveMinimum", "minimum"), ("exclusiveMaximum", "maximum")] {
            guard let flag = object[exclusive]?.boolValue else { continue }
            object[exclusive] = nil
            if flag, let value = object[bound] {
                object[bound] = nil
                object[exclusive] = value
            }
        }

        if object["type"]?.stringValue == "file" { object["type"] = nil }

        if nullable {
            switch object["type"] {
            case .string(let type):
                object["type"] = [.string(type), "null"]
            case .array(var types):
                if !types.contains("null") { types.append("null") }
                object["type"] = .array(types)
            default:
                if object["allOf"] != nil || object["oneOf"] != nil || object["anyOf"] != nil {
                    return JSONObject([("anyOf", [.object(object), ["type": "null"]])])
                }
            }
            if case .array(var values) = object["enum"], !values.contains(.null) {
                values.append(.null)
                object["enum"] = .array(values)
            }
        }
        return object
    }
}
