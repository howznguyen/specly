import Foundation
import SpeclyOpenAPI
import SpeclyTestSupport
import Testing

// Runners for the language-neutral cases in fixtures/openapi/. No expected value lives here.

@Test func fixturesFolderIsFound() throws {
    #expect(FileManager.default.fileExists(atPath: Fixtures.url("README.md").path))
}

private func report(_ problems: [String], file: String, name: String) {
    for problem in problems {
        Issue.record("\(file) [\(name)] \(problem)")
    }
}

// MARK: Response validation (fixtures/openapi/*.yaml)

@Test(arguments: OpenAPIFixtures.caseFiles("openapi"))
func validationCases(_ file: String) throws {
    let fixture = try OpenAPIFixtures.load(file)
    let parsed = try OpenAPIFixtures.spec(fixture["spec"])
    let validator = ResponseValidator(parsed)
    let cases = fixture["cases"]?.arrayValue ?? []
    #expect(!cases.isEmpty, "\(file) has no cases")
    for item in cases {
        let name = item["name"]?.stringValue ?? "?"
        let actual: JSONNode
        if let pointer = item["schema"]?.stringValue {
            let findings = validator.validate(body: OpenAPIFixtures.body(item), schemaAt: pointer)
            actual = ["findings": try OpenAPIFixtures.encode(findings)]
        } else {
            guard let method = item["operation"]?["method"]?.stringValue.flatMap(HTTPMethod.init(rawValue:)),
                let path = item["operation"]?["path"]?.stringValue,
                let status = item["response"]?["status"]?.intValue
            else {
                Issue.record("\(file) [\(name)] needs `schema`, or `operation` and `response.status`")
                continue
            }
            let sample = ResponseSample(
                status: status, contentType: item["response"]?["contentType"]?.stringValue, body: OpenAPIFixtures.body(item))
            guard let result = validator.validate(sample, method: method, path: path) else {
                Issue.record("\(file) [\(name)] no operation \(method) \(path)")
                continue
            }
            actual = try OpenAPIFixtures.encode(result)
        }
        report(OpenAPIFixtures.mismatches(expected: item["expect"] ?? [:], actual: actual), file: file, name: name)
    }
}

// MARK: Parsing (fixtures/openapi/parse/)

@Test(arguments: OpenAPIFixtures.caseFiles("openapi/parse"))
func parseCases(_ file: String) throws {
    let fixture = try OpenAPIFixtures.load(file)
    let name = fixture["name"]?.stringValue ?? file
    do {
        let parsed = try OpenAPIFixtures.spec(fixture["spec"])
        if let code = fixture["expectError"]?.stringValue {
            Issue.record("\(file) [\(name)] expected error \(code), parsed fine")
            return
        }
        let actual = try OpenAPIFixtures.encode(parsed.spec)
        report(OpenAPIFixtures.mismatches(expected: fixture["expect"] ?? [:], actual: actual), file: file, name: name)
    } catch let error as SpecParseError {
        if fixture["expectError"]?.stringValue != error.code.rawValue {
            Issue.record("\(file) [\(name)] unexpected error \(error.code.rawValue): \(error.message)")
        }
    }
}

// MARK: Diff (fixtures/openapi/diff/)

@Test(arguments: OpenAPIFixtures.caseFiles("openapi/diff"))
func diffCases(_ file: String) throws {
    let fixture = try OpenAPIFixtures.load(file)
    let name = fixture["name"]?.stringValue ?? file
    let before = try OpenAPIFixtures.spec(fixture["before"])
    let after = try OpenAPIFixtures.spec(fixture["after"])
    let actual = try OpenAPIFixtures.encode(SpecDiffer.diff(from: before, to: after))
    report(OpenAPIFixtures.mismatches(expected: fixture["expect"] ?? [:], actual: actual), file: file, name: name)
}

// MARK: Example bodies (fixtures/openapi/examples/)

@Test(arguments: OpenAPIFixtures.caseFiles("openapi/examples"))
func exampleCases(_ file: String) throws {
    let fixture = try OpenAPIFixtures.load(file)
    let parsed = try OpenAPIFixtures.spec(fixture["spec"])
    let generator = ExampleGenerator(parsed)
    for item in fixture["cases"]?.arrayValue ?? [] {
        let name = item["name"]?.stringValue ?? "?"
        let produced: JSONNode?
        if let pointer = item["schema"]?.stringValue {
            let purpose = item["purpose"]?.stringValue.flatMap(ExampleGenerator.Purpose.init(rawValue:)) ?? .request
            produced = generator.example(schemaAt: pointer, purpose: purpose)
        } else if let method = item["operation"]?["method"]?.stringValue.flatMap(HTTPMethod.init(rawValue:)),
            let path = item["operation"]?["path"]?.stringValue, let operation = parsed.spec.operation(method: method, path: path)
        {
            produced = generator.requestBodyExample(for: operation, mediaType: item["mediaType"]?.stringValue)
        } else {
            Issue.record("\(file) [\(name)] needs `schema` or an existing `operation`")
            continue
        }
        // Exact, including key order: example output must be deterministic. `null` also stands for "no example".
        let expected = item["expect"] ?? .null
        let got = produced ?? .null
        if got.jsonText() != expected.jsonText() {
            Issue.record("\(file) [\(name)] expected \(expected.jsonText()), got \(got.jsonText())")
        }
    }
}

// MARK: Discovery (fixtures/openapi/discovery/)

/// Answers from the fixture's `server` map. URLs on an origin listed in `unreachable` throw; other unlisted URLs answer 404.
/// An answer's `delayMs` holds it back, so concurrent probes can finish out of order. Tracks the peak number in flight.
final class FixtureFetcher: SpecFetcher, @unchecked Sendable {
    struct Unreachable: Error, CustomStringConvertible {
        let description = "connection refused"
    }

    let server: JSONObject
    let unreachable: [String]
    private let lock = NSLock()
    private var inFlight = 0
    private(set) var peak = 0
    /// The `Authorization` header (or `nil`) each URL was requested with, last request wins.
    private(set) var authorization: [String: String?] = [:]

    init(server: JSONObject, unreachable: [String]) {
        self.server = server
        self.unreachable = unreachable
    }

    private func enter() {
        lock.lock()
        inFlight += 1
        peak = max(peak, inFlight)
        lock.unlock()
    }

    private func leave() {
        lock.lock()
        inFlight -= 1
        lock.unlock()
    }

    func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        enter()
        defer { leave() }
        let url = request.url.absoluteString
        lock.withLock { authorization[url] = .some(request.headers.first(named: "Authorization")) }
        let answer = server[url]
        let delay = answer?["delayMs"]?.intValue ?? 0
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000) }
        if unreachable.contains(where: { url.hasPrefix($0) }) { throw Unreachable() }
        guard let answer else { return FetchResponse(status: 404) }
        // `requires`: headers the request must carry exactly, else 401 with the answer's `challenge` (if any).
        for (name, value) in answer["requires"]?.objectValue ?? JSONObject() where request.headers.first(named: name) != value.stringValue {
            return FetchResponse(status: 401, headers: answer["challenge"]?.stringValue.map { [HTTPHeader("WWW-Authenticate", $0)] } ?? [])
        }
        // Headers in fixture order.
        let headers = (answer["headers"]?.objectValue ?? JSONObject()).map { HTTPHeader($0.key, $0.value.stringValue ?? $0.value.jsonText()) }
        var body: Data
        if let path = answer["bodyFile"]?.stringValue {
            body = try Fixtures.data("openapi/\(path)")
        } else {
            body = OpenAPIFixtures.body(answer)
        }
        if let size = answer["padTo"]?.intValue, body.count < size {
            body += Data(repeating: UInt8(ascii: " "), count: size - body.count)
        }
        return FetchResponse(status: answer["status"]?.intValue ?? 200, headers: headers, body: body)
    }
}

@Test(arguments: OpenAPIFixtures.caseFiles("openapi/discovery") + OpenAPIFixtures.caseFiles("openapi/security/spec-fetch"))
func discoveryCases(_ file: String) async throws {
    let fixture = try OpenAPIFixtures.load(file)
    let name = fixture["name"]?.stringValue ?? file
    guard let baseText = fixture["base"]?.stringValue, let base = URL(string: baseText) else {
        Issue.record("\(file) needs `base`")
        return
    }
    let fetcher = FixtureFetcher(
        server: fixture["server"]?.objectValue ?? JSONObject(),
        unreachable: fixture["unreachable"]?.arrayValue?.compactMap(\.stringValue) ?? [])
    let options = DiscoveryOptions(
        includeLocalDevPorts: fixture["options"]?["includeLocalDevPorts"]?.boolValue ?? true,
        maxConcurrentProbes: fixture["options"]?["maxConcurrentProbes"]?.intValue ?? 4)
    var credentials: [String: SpecCredentials] = [:]
    for (origin, value) in fixture["credentials"]?.objectValue ?? JSONObject() {
        credentials[origin] = specCredentials(value)
    }
    let discovery = SpecDiscovery(fetcher: fetcher, options: options, credentials: credentials)
    // `mode: fetchSpec`: fetch the base URL alone (auto-sync), not discovery.
    if fixture["mode"]?.stringValue == "fetchSpec" {
        let result = await discovery.fetchSpec(base)
        var actual = JSONObject()
        actual["outcome"] = .string(result.outcome.rawValue)
        actual["specURL"] = result.specURL.map { .string($0.absoluteString) }
        actual["title"] = result.spec.map { .string($0.spec.title) }
        actual["authURL"] = result.authRequired.map { .string($0.url.absoluteString) }
        actual["challenges"] = try OpenAPIFixtures.encode(result.authRequired?.challenges ?? [])
        actual["credentialsRejected"] = .bool(result.authRequired?.credentialsRejected ?? false)
        actual["attempts"] = try OpenAPIFixtures.encode(result.attempts)
        var sent = JSONObject()
        for (url, value) in fetcher.authorization { sent[url] = value.map(JSONNode.string) ?? .null }
        actual["requestAuthorization"] = .object(sent)
        report(OpenAPIFixtures.mismatches(expected: fixture["expect"] ?? [:], actual: .object(actual)), file: file, name: name)
        return
    }
    let result = await discovery.discover(from: base)
    var actual = JSONObject()
    actual["outcome"] = .string(result.outcome.rawValue)
    actual["specURL"] = result.specURL.map { .string($0.absoluteString) }
    actual["pageURL"] = result.pageURL.map { .string($0.absoluteString) }
    actual["authURL"] = result.authURL.map { .string($0.absoluteString) }
    actual["authScheme"] = result.authScheme.map(JSONNode.string)
    actual["title"] = result.spec.map { .string($0.spec.title) }
    actual["attempts"] = try OpenAPIFixtures.encode(result.attempts)
    actual["peakConcurrency"] = .int(fetcher.peak)
    actual["challenges"] = try OpenAPIFixtures.encode(result.challenges)
    actual["credentialsRejected"] = .bool(result.credentialsRejected)
    var sent = JSONObject()
    for (url, value) in fetcher.authorization { sent[url] = value.map(JSONNode.string) ?? .null }
    actual["requestAuthorization"] = .object(sent)
    report(OpenAPIFixtures.mismatches(expected: fixture["expect"] ?? [:], actual: .object(actual)), file: file, name: name)
}

/// `{type: basic, username, password}`, `{type: bearer, token}` or `{type: apiKey, header, value}`.
func specCredentials(_ node: JSONNode) -> SpecCredentials? {
    switch node["type"]?.stringValue {
    case "basic": .basic(username: node["username"]?.stringValue ?? "", password: node["password"]?.stringValue ?? "")
    case "bearer": .bearer(token: node["token"]?.stringValue ?? "")
    case "apiKey": .apiKey(header: node["header"]?.stringValue ?? "", value: node["value"]?.stringValue ?? "")
    default: nil
    }
}
