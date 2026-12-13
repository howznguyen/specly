import Foundation
import SpeclyCore
import SpeclyOpenAPI
import SpeclyTestSupport
import Testing

// Runs fixtures/openapi/rebase/ (schema in its README). No expected value lives here.

@Test(arguments: OpenAPIFixtures.caseFiles("openapi/rebase"))
func rebaseCases(_ file: String) throws {
    let fixture = try OpenAPIFixtures.load(file)
    let before = try OpenAPIFixtures.spec(fixture["before"])
    let after = try OpenAPIFixtures.spec(fixture["after"])
    let diff = SpecDiffer.diff(from: before, to: after)
    let cases = fixture["cases"]?.arrayValue ?? []
    #expect(!cases.isEmpty, "\(file) has no cases")
    for item in cases {
        let name = item["name"]?.stringValue ?? "?"
        func fail(_ message: String) { Issue.record("\(file) [\(name)] \(message)") }
        guard let method = item["operation"]?["method"]?.stringValue.flatMap(HTTPMethod.init(rawValue:)),
            let path = item["operation"]?["path"]?.stringValue,
            let old = before.spec.operation(method: method, path: path)
        else {
            fail("needs `operation` {method, path} of the before spec")
            continue
        }
        let operationDiff = diff.operation(method: method, oldPath: path)
        guard let new = after.spec.operation(method: method, path: operationDiff?.path ?? path) else {
            fail("the operation is not in the after spec")
            continue
        }
        let base = OperationRequest.generated(for: old, in: before)
        let saved: OperationRequest
        switch item["saved"] {
        case .string("generated"): saved = base
        case let node?: saved = try JSONDecoder().decode(OperationRequest.self, from: Data(node.jsonText().utf8))
        case nil:
            fail("needs `saved`")
            continue
        }
        let result = RequestRebaser.rebase(saved, from: old, in: before, to: new, in: after, diff: operationDiff)
        var actual = try OpenAPIFixtures.encode(result)
        if case .object(var object) = actual {
            object["base"] = try OpenAPIFixtures.encode(base)
            object["new"] = try OpenAPIFixtures.encode(OperationRequest.generated(for: new, in: after))
            object["isClean"] = .bool(result.isClean)
            actual = .object(object)
        }
        for problem in OpenAPIFixtures.mismatches(expected: item["expect"] ?? [:], actual: actual) { fail(problem) }

        // Rebasing again onto the same spec changes nothing.
        let again = RequestRebaser.rebase(result.request, from: new, in: after, to: new, in: after, diff: nil)
        if again.request != result.request || !again.changes.isEmpty || !again.conflicts.isEmpty {
            fail("a second rebase onto the same spec is not a no-op: \(again)")
        }
    }
}
