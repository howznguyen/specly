import Foundation
import SpeclyOpenAPI
import SpeclyTestSupport

/// Shared helpers for the `fixtures/openapi/` runners. Expected values live in the fixture files;
/// these helpers only load them and compare (see `fixtures/openapi/README.md`, "Matching").
enum OpenAPIFixtures {
    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    /// Fixture files directly in a folder (relative to `fixtures/`), YAML and JSON, sorted.
    static func caseFiles(_ folder: String) -> [String] {
        let yaml = (try? Fixtures.files(in: folder, ext: "yaml")) ?? []
        let json = (try? Fixtures.files(in: folder, ext: "json")) ?? []
        return (yaml + json).map { "\(folder)/\($0.lastPathComponent)" }.sorted()
    }

    static func load(_ relativePath: String) throws -> JSONNode {
        try JSONNode.parseDocument(try Fixtures.data(relativePath))
    }

    /// A spec given as a path relative to `fixtures/openapi/` or inline.
    static func spec(_ node: JSONNode?) throws -> ParsedSpec {
        switch node {
        case .string(let path):
            return try SpecParser.parse(try Fixtures.data("openapi/\(path)"))
        case .object?:
            guard let node else { throw Failure(description: "missing spec") }
            return try SpecParser.parse(document: node)
        default:
            throw Failure(description: "`spec` must be a path or an inline object")
        }
    }

    /// The JSON shape of a model value, as the fixtures describe it.
    static func encode<T: Encodable>(_ value: T) throws -> JSONNode {
        try JSONNode.parseJSON(try JSONEncoder().encode(value))
    }

    /// Body bytes for a case: `bodyText` verbatim, else `body` written as JSON, else empty.
    static func body(_ node: JSONNode) -> Data {
        if let text = node["bodyText"]?.stringValue { return Data(text.utf8) }
        if let body = node["body"] { return Data(body.jsonText().utf8) }
        return Data()
    }

    /// Subset match. Every key in an expected object must match in the actual object (extra actual keys are fine);
    /// expected `null` means absent or null. Arrays must have the same length and match item by item.
    /// Scalars must be equal (numbers by value).
    static func mismatches(expected: JSONNode, actual: JSONNode?, at path: String = "") -> [String] {
        switch expected {
        case .null:
            if let actual, actual != .null { return ["\(path): expected absent, got \(actual.jsonText())"] }
            return []
        case .object(let object):
            guard let actualObject = actual?.objectValue else {
                return ["\(path): expected an object, got \(actual?.jsonText() ?? "nothing")"]
            }
            return object.flatMap { key, value in
                mismatches(expected: value, actual: actualObject[key], at: "\(path)/\(key)")
            }
        case .array(let items):
            guard let actualItems = actual?.arrayValue else {
                return ["\(path): expected an array, got \(actual?.jsonText() ?? "nothing")"]
            }
            guard items.count == actualItems.count else {
                return ["\(path): expected \(items.count) items, got \(actualItems.count): \(actual?.jsonText() ?? "")"]
            }
            return zip(items, actualItems).enumerated().flatMap { index, pair in
                mismatches(expected: pair.0, actual: pair.1, at: "\(path)/\(index)")
            }
        default:
            if actual != expected {
                return ["\(path): expected \(expected.jsonText()), got \(actual?.jsonText() ?? "nothing")"]
            }
            return []
        }
    }
}
