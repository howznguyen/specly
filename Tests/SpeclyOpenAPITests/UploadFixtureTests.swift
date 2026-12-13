import Foundation
import SpeclyCore
import SpeclyOpenAPI
import SpeclyTestSupport
import Testing

// Runner for fixtures/openapi/upload/ (see its README). Expected values live in the fixture files.

@Test(arguments: OpenAPIFixtures.caseFiles("openapi/upload"))
func uploadCases(_ file: String) throws {
    let fixture = try OpenAPIFixtures.load(file)
    let name = fixture["name"]?.stringValue ?? file
    let advisor = UploadAdvisor(try OpenAPIFixtures.spec(fixture["spec"]))
    var problems: [String] = []
    for item in fixture["operations"]?.arrayValue ?? [] {
        guard let method = item["method"]?.stringValue.flatMap(HTTPMethod.init(rawValue:)), let path = item["path"]?.stringValue else {
            problems.append("operations entry needs method and path")
            continue
        }
        let at = "/\(method.rawValue) \(path)"
        let templates = advisor.templates(method: method, path: path)
        if let expected = item["templates"] {
            problems += OpenAPIFixtures.mismatches(expected: expected, actual: try OpenAPIFixtures.encode(templates), at: "\(at)/templates")
        }
        if let expected = item["body"] {
            let actual = try templates.first.map { try OpenAPIFixtures.encode($0.body()) }
            problems += OpenAPIFixtures.mismatches(expected: expected, actual: actual, at: "\(at)/body")
        }
        for check in item["checks"]?.arrayValue ?? [] {
            let label = "\(at)/checks/\(check["name"]?.stringValue ?? "?")"
            let mediaType = check["mediaType"]?.stringValue
            guard let template = mediaType.map({ type in templates.first { $0.mediaType == type } }) ?? templates.first else {
                problems.append("\(label): no template for \(mediaType ?? "the operation")")
                continue
            }
            guard let bodyNode = check["body"] else {
                problems.append("\(label): needs `body`")
                continue
            }
            let body = try JSONDecoder().decode(Body.self, from: Data(bodyNode.jsonText().utf8))
            let findings = try OpenAPIFixtures.encode(UploadChecker.check(body, against: template))
            problems += OpenAPIFixtures.mismatches(expected: check["expect"] ?? [], actual: findings, at: label)
        }
    }
    for problem in problems {
        Issue.record("\(file) [\(name)] \(problem)")
    }
}
