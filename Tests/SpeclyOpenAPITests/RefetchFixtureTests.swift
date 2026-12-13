import Foundation
import SpeclyCore
import SpeclyOpenAPI
import SpeclyTestSupport
import Testing

// Runs fixtures/openapi/refetch/ (schema in its README) against a scripted fetcher. No expected value lives here.

/// Answers with the case's scripted replies in order and records every request.
private actor ScriptedFetcher: SpecFetcher {
    enum Reply {
        case response(FetchResponse)
        case failure
    }

    struct Failure: Error {}

    private var replies: [Reply]
    private(set) var sent: [FetchRequest] = []

    init(_ replies: [Reply]) { self.replies = replies }

    func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        sent.append(request)
        guard !replies.isEmpty else { throw Failure() }
        switch replies.removeFirst() {
        case .response(let response): return response
        case .failure: throw Failure()
        }
    }
}

@Test(arguments: OpenAPIFixtures.caseFiles("openapi/refetch"))
func refetchCases(_ file: String) async throws {
    let fixture = try OpenAPIFixtures.load(file)
    let previousBytes = try bytes(fixture["previous"])
    let previous = try SpecParser.parse(previousBytes)
    let clock = Date(timeIntervalSince1970: 1_800_000_000)
    let cases = fixture["cases"]?.arrayValue ?? []
    #expect(!cases.isEmpty, "\(file) has no cases")

    for item in cases {
        let name = item["name"]?.stringValue ?? "?"
        func fail(_ message: String) { Issue.record("\(file) [\(name)] \(message)") }

        var validators: SpecValidators?
        if let v = item["validators"]?.objectValue {
            let hash = v["contentHash"]?.stringValue
            validators = SpecValidators(
                etag: v["etag"]?.stringValue, lastModified: v["lastModified"]?.stringValue,
                contentHash: hash == "previous" ? SpecValidators.hash(previousBytes) : hash ?? "")
        }
        let headers = headerList(item["headers"])

        var replies: [ScriptedFetcher.Reply] = []
        for reply in item["replies"]?.arrayValue ?? [] {
            if reply["fail"] != nil {
                replies.append(.failure)
                continue
            }
            let body = try reply["body"].map { try bytes($0, previous: previousBytes) } ?? Data()
            replies.append(.response(FetchResponse(status: reply["status"]?.intValue ?? 200, headers: headerList(reply["headers"]), body: body)))
        }
        let fetcher = ScriptedFetcher(replies)
        let refetcher = SpecRefetcher(fetcher: fetcher, now: { clock })

        let source: SpecSource
        var tempFile: URL?
        if let fileNode = item["file"] {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("specly-refetch-\(UUID().uuidString)")
                .appendingPathComponent(item["fileName"]?.stringValue ?? "spec.yaml")
            if fileNode != .null {
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes(fileNode, previous: previousBytes).write(to: url)
                tempFile = url
            }
            source = .file(url)
        } else {
            source = .url(try #require(URL(string: item["url"]?.stringValue ?? "http://127.0.0.1:1/openapi.json")))
        }
        defer { if let tempFile { try? FileManager.default.removeItem(at: tempFile.deletingLastPathComponent()) } }

        let result = await refetcher.refetch(source, previous: previous, validators: validators, headers: headers)

        // The result as the README describes it.
        var actual = JSONObject()
        switch result {
        case let .unchanged(checkedAt, validators):
            actual["result"] = "unchanged"
            actual["validators"] = try OpenAPIFixtures.encode(validators)
            if checkedAt != clock { fail("checkedAt is not the clock's time") }
        case let .changed(spec, diff, checkedAt, validators):
            actual["result"] = "changed"
            actual["validators"] = try OpenAPIFixtures.encode(validators)
            actual["diff"] = try OpenAPIFixtures.encode(diff)
            actual["diffIsEmpty"] = .bool(diff.isEmpty)
            actual["title"] = .string(spec.spec.title)
            if checkedAt != clock { fail("checkedAt is not the clock's time") }
        case let .failed(failure):
            actual["result"] = "failed"
            actual["failure"] = ["kind": .string(failure.kind.rawValue), "reason": .string(failure.reason)]
            if failure.checkedAt != clock { fail("checkedAt is not the clock's time") }
        }
        if case .object(var v) = actual["validators"], v["contentHash"]?.stringValue == SpecValidators.hash(previousBytes) {
            v["contentHash"] = "previous"
            actual["validators"] = .object(v)
        }
        let sent = await fetcher.sent
        actual["sent"] = .array(sent.map { request in
            ["url": .string(request.url.absoluteString), "headers": .array(request.headers.map { ["name": .string($0.name), "value": .string($0.value)] })]
        })
        for problem in OpenAPIFixtures.mismatches(expected: item["expect"] ?? [:], actual: .object(actual)) { fail(problem) }
    }
}

/// A spec path under fixtures/openapi/, `{text: ...}` verbatim bytes, an inline document (written as JSON), or
/// `previous` for the previous copy's bytes.
private func bytes(_ node: JSONNode?, previous: Data = Data()) throws -> Data {
    switch node {
    case .string("previous"): return previous
    case .string(let path): return try Fixtures.data("openapi/\(path)")
    case .object(let object)? where object["text"] != nil: return Data((object["text"]?.stringValue ?? "").utf8)
    case let node?: return Data(node.jsonText().utf8)
    case nil: throw OpenAPIFixtures.Failure(description: "missing bytes")
    }
}

private func headerList(_ node: JSONNode?) -> [HTTPHeader] {
    (node?.arrayValue ?? []).compactMap { header in
        guard let name = header["name"]?.stringValue, let value = header["value"]?.stringValue else { return nil }
        return HTTPHeader(name, value)
    }
}
