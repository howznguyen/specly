import Foundation
import SpeclyCore
import SpeclyOpenAPI
import SpeclyTestSupport
import Testing

// Runner for fixtures/openapi/parameters/ (see its README). Expected values live in the fixture files.

@Test(arguments: OpenAPIFixtures.caseFiles("openapi/parameters"))
func parameterCases(_ file: String) throws {
    let fixture = try OpenAPIFixtures.load(file)
    let parsed = try OpenAPIFixtures.spec(fixture["spec"])
    let checker = ParameterChecker(parsed)
    var problems: [String] = []

    func parameter(_ node: JSONNode?, _ label: String) -> APIParameter? {
        guard let node, let method = node["method"]?.stringValue.flatMap(HTTPMethod.init(rawValue:)),
              let path = node["path"]?.stringValue, let name = node["name"]?.stringValue, let location = node["in"]?.stringValue,
              let operation = parsed.spec.operations.first(where: { $0.method == method && $0.path == path }),
              let found = operation.parameters.first(where: { $0.name == name && $0.location.rawValue == location })
        else {
            problems.append("\(label): no such parameter \(node?.jsonText() ?? "")")
            return nil
        }
        return found
    }

    for (index, item) in (fixture["cases"]?.arrayValue ?? []).enumerated() {
        let label = "cases/\(index) \(item["name"]?.stringValue ?? "")"
        guard let parameter = parameter(item["parameter"], label) else { continue }
        // A YAML scalar value is read as its text (`1234` is "1234"); null means not given.
        let value = item["value"].flatMap { $0 == .null ? nil : ($0.scalarText ?? $0.jsonText()) }
        let actual = try OpenAPIFixtures.encode(checker.check(value, for: parameter))
        problems += OpenAPIFixtures.mismatches(expected: item["expect"] ?? [], actual: actual, at: label)
    }
    for (index, item) in (fixture["suggestions"]?.arrayValue ?? []).enumerated() {
        let label = "suggestions/\(index) \(item["name"]?.stringValue ?? "")"
        guard let parameter = parameter(item["parameter"], label) else { continue }
        let actual = try OpenAPIFixtures.encode(checker.suggestions(for: parameter))
        problems += OpenAPIFixtures.mismatches(expected: item["expect"] ?? [:], actual: actual, at: label)
    }
    for problem in problems {
        Issue.record("\(file) \(problem)")
    }
}
