import Foundation
import SpeclyCore

/// Specly's own one-line text for a finding, built from its rule, expected and actual values
/// (never from the validator library's messages). Pinned by the validation fixtures.
enum FindingText {
    /// Longest value text shown before it is cut with `...`.
    static let maxValueLength = 60

    /// The message for a finding. `value` is the body value at the finding's pointer (used where `actual` is a type name).
    static func message(for finding: ValidationFinding, value: JSONNode?) -> String {
        let expected = finding.expected
        let actual = finding.actual
        switch finding.rule {
        case "type":
            let types = typeList(expected)
            let got = actual?.stringValue ?? value?.jsonTypeName ?? "nothing"
            if let value, isScalar(value), value != .null {
                return "expected \(types), got \(got) \(text(value))"
            }
            return "expected \(types), got \(got)"
        case "required":
            return "missing required property \(text(.string(lastToken(finding.pointer))))"
        case "additionalProperties":
            return "property \(text(.string(lastToken(finding.pointer)))) is not declared in the schema"
        case "enum":
            let options = expected?.arrayValue?.map(text).joined(separator: ", ") ?? ""
            return "expected one of \(options), got \(text(actual))"
        case "const":
            return "expected \(text(expected)), got \(text(actual))"
        case "format":
            return "expected a valid \(expected?.stringValue ?? "value"), got \(text(actual))"
        case "pattern":
            return "expected a string matching \(expected?.stringValue ?? ""), got \(text(actual))"
        case "minimum":
            return "expected at least \(text(expected)), got \(text(actual))"
        case "maximum":
            return "expected at most \(text(expected)), got \(text(actual))"
        case "exclusiveMinimum":
            return "expected more than \(text(expected)), got \(text(actual))"
        case "exclusiveMaximum":
            return "expected less than \(text(expected)), got \(text(actual))"
        case "multipleOf":
            return "expected a multiple of \(text(expected)), got \(text(actual))"
        case "minLength", "maxLength":
            let bound = finding.rule == "minLength" ? "at least" : "at most"
            let count = actual?.stringValue?.count ?? 0
            return "expected \(bound) \(counted(expected, "character")), got \(count)"
        case "minItems", "maxItems":
            let bound = finding.rule == "minItems" ? "at least" : "at most"
            return "expected \(bound) \(counted(expected, "item")), got \(actual?.arrayValue?.count ?? 0)"
        case "minProperties", "maxProperties":
            let bound = finding.rule == "minProperties" ? "at least" : "at most"
            return "expected \(bound) \(counted(expected, "property", plural: "properties")), got \(actual?.objectValue?.count ?? 0)"
        case "uniqueItems":
            return "expected unique items, got duplicates"
        case "oneOf", "anyOf":
            let branches = expected?.intValue ?? 0
            let matched = actual?.intValue ?? 0
            if matched > 1 {
                return "matches \(matched) of the \(branches) schemas in \(finding.rule), expected exactly one"
            }
            return "matches none of the \(branches) schemas in \(finding.rule)"
        case "not":
            return "must not match the schema in not"
        case "false":
            return "no value is allowed here, got \(text(actual))"
        case "undeclaredStatus":
            return "status \(text(actual)) is not declared (declared: \(list(expected)))"
        case "undeclaredContentType":
            if let type = actual?.stringValue {
                return "content type \(type) is not declared (declared: \(list(expected)))"
            }
            return "no Content-Type header (declared: \(list(expected)))"
        case "unresolvedRef":
            if let ref = expected?.stringValue {
                return "cannot check this value: the schema refers to \(text(.string(ref))), which is not available"
            }
            return "cannot check this value: a schema reference is not available"
        default:
            if let expected {
                return "does not satisfy \(finding.rule) \(text(expected)), got \(text(actual))"
            }
            return "does not satisfy \(finding.rule)"
        }
    }

    /// A value as JSON text, cut to ``maxValueLength`` characters.
    static func text(_ value: JSONNode?) -> String {
        guard let value else { return "nothing" }
        let full = value.jsonText()
        guard full.count > maxValueLength else { return full }
        return String(full.prefix(maxValueLength - 3)) + "..."
    }

    private static func isScalar(_ value: JSONNode) -> Bool {
        switch value {
        case .array, .object: false
        default: true
        }
    }

    private static func typeList(_ expected: JSONNode?) -> String {
        switch expected {
        case .string(let type): type
        case .array(let types): types.compactMap(\.stringValue).joined(separator: " or ")
        default: "another type"
        }
    }

    private static func list(_ values: JSONNode?) -> String {
        values?.arrayValue?.map { $0.stringValue ?? $0.jsonText() }.joined(separator: ", ") ?? ""
    }

    private static func counted(_ number: JSONNode?, _ singular: String, plural: String? = nil) -> String {
        let count = number?.intValue ?? 0
        return "\(count) \(count == 1 ? singular : (plural ?? singular + "s"))"
    }

    private static func lastToken(_ pointer: String) -> String {
        Pointer.tokens(pointer)?.last ?? pointer
    }
}
