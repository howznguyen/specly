import Foundation
import SpeclyOpenAPI
import Testing

/// Opt-in timing on a large public spec. Not a fixture: it measures, it does not pin behaviour.
/// Run with `SPECLY_BIG_SPEC=/path/to/api.github.com.json swift test --filter largeSpecBenchmark`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SPECLY_BIG_SPEC"] != nil))
func largeSpecBenchmark() throws {
    let path = ProcessInfo.processInfo.environment["SPECLY_BIG_SPEC"] ?? ""
    let data = try Data(contentsOf: URL(fileURLWithPath: path))
    let clock = ContinuousClock()
    func ms(_ duration: Duration) -> String {
        String(format: "%.1f ms", Double(duration.components.attoseconds) / 1e15 + Double(duration.components.seconds) * 1000)
    }

    var parsed: ParsedSpec?
    let parseTime = try clock.measure { parsed = try SpecParser.parse(data) }
    let spec = try #require(parsed)

    var validator: ResponseValidator?
    let prepareTime = clock.measure { validator = ResponseValidator(spec) }
    let check = try #require(validator)

    var generator: ExampleGenerator?
    let generatorTime = clock.measure { generator = ExampleGenerator(spec) }

    // A big, deeply nested response: GET /repos/{owner}/{repo} -> full-repository.
    let operation = try #require(spec.spec.operation(method: .get, path: "/repos/{owner}/{repo}"))
    let schemaPointer = try #require(operation.response(forStatus: 200)?.content.first?.schema?.pointer)
    var body = JSONNode.null
    let exampleTime = clock.measure { body = generator?.example(schemaAt: schemaPointer, purpose: .response) ?? .null }
    let bodyData = Data(body.jsonText().utf8)
    let sample = ResponseSample(status: 200, contentType: "application/json", body: bodyData)

    var first = ValidationReport()
    let firstValidate = clock.measure { first = check.validate(sample, for: operation) }
    let runs = 50
    let repeated = clock.measure { for _ in 0..<runs { _ = check.validate(sample, for: operation) } }

    var diff = SpecDiff()
    let diffTime = clock.measure { diff = SpecDiffer.diff(from: spec, to: spec) }

    print("""
        [large spec] \(path.split(separator: "/").last ?? "") \(data.count / 1024) KB, \(spec.spec.operations.count) operations, \(spec.spec.schemas.count) schemas, \(spec.spec.issues.count) issues
        [large spec] parse \(ms(parseTime)); validator prepare \(ms(prepareTime)); example generator prepare \(ms(generatorTime))
        [large spec] example body for full-repository \(ms(exampleTime)) (\(bodyData.count) bytes)
        [large spec] validate first (compiles schema) \(ms(firstValidate)); then \(ms(repeated / runs)) per response; findings \(first.findings.count)
        [large spec] diff of the spec with itself \(ms(diffTime)); empty \(diff.isEmpty)
        """)
    #expect(first.findings.isEmpty, "\(first.findings.prefix(5))")
    #expect(diff.isEmpty)
}
