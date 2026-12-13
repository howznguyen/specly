import Foundation
import Testing
import Yams
import SpeclyTestSupport
@testable import SpeclyCore

// Runs fixtures/captures/ (schema in its README). Expected values live in the fixture files.

/// Each key under `expect` must equal the same key of the actual result (canonical JSON).
private func compare(_ actual: [String: Any], expect: [String: Any], label: String) throws {
    for (key, expected) in expect {
        let a = try canonicalJSON(actual[key] ?? NSNull())
        let e = try canonicalJSON(expected)
        #expect(a == e, "\(label): \(key)\n  actual:   \(a)\n  expected: \(e)")
    }
}

private func jsonObject<T: Encodable>(_ value: T) throws -> Any {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: [.fragmentsAllowed])
}

private func rawCases(_ file: String) throws -> [[String: Any]] {
    let text = String(decoding: try Fixtures.data("captures/\(file)"), as: UTF8.self)
    let root = try #require(try Yams.load(yaml: text) as? [String: Any])
    return try #require(root["cases"] as? [[String: Any]])
}

struct CaptureApplyFile: Decodable {
    struct Response: Decodable {
        var status: Int
        var headers: [HTTPHeader]?
        var bodyText: String?
    }

    struct Case: Decodable {
        var name: String
        var response: Response
        var rules: [CaptureRule]
    }

    var cases: [Case]
}

@Test func captureApplyCases() throws {
    let file = try YAMLDecoder().decode(CaptureApplyFile.self, from: Fixtures.data("captures/apply.yaml"))
    let raw = try rawCases("apply.yaml")
    #expect(!file.cases.isEmpty)
    for (c, r) in zip(file.cases, raw) {
        let result = Captures.apply(c.rules, status: c.response.status, headers: c.response.headers ?? [],
                                    body: Data((c.response.bodyText ?? "").utf8))
        try compare(try #require(jsonObject(result) as? [String: Any]), expect: try #require(r["expect"] as? [String: Any]),
                    label: c.name)
        // The rules round-trip through their JSON shape.
        let again = try JSONDecoder().decode([CaptureRule].self, from: JSONEncoder().encode(c.rules))
        #expect(again == c.rules, "\(c.name): rules round-trip")
    }
}

struct CaptureStoreFile: Decodable {
    enum StoreSpec: Decodable {
        case readOnly
        case values([Entry])

        struct Entry: Decodable {
            var key: SecretKey
            var value: String
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let text = try? c.decode(String.self), text == "readOnly" { self = .readOnly; return }
            self = .values(try c.decode([Entry].self))
        }
    }

    struct Case: Decodable {
        var name: String
        var environment: Environment?
        var identity: String?
        var run: [String: RunVariables.Value]?
        var secretStore: StoreSpec?
        var values: [CapturedValue]
    }

    var collectionID: String
    var cases: [Case]
}

@Test func captureStoreCases() throws {
    let file = try YAMLDecoder().decode(CaptureStoreFile.self, from: Fixtures.data("captures/store.yaml"))
    let raw = try rawCases("store.yaml")
    #expect(!file.cases.isEmpty)
    for (c, r) in zip(file.cases, raw) {
        let memory = InMemorySecretStore()
        var written: [SecretKey: String] = [:]
        let store: SecretStore
        switch c.secretStore {
        case .readOnly?:
            store = EnvironmentSecretStore(environment: [:])
        case .values(let entries)?:
            for e in entries { try memory.setSecret(e.value, for: e.key) }
            store = memory
        case nil:
            store = memory
        }
        var run = RunVariables(values: c.run ?? [:])
        var environment = c.environment
        let stored = CaptureStore.store(c.values, run: &run, environment: &environment, identity: c.identity,
                                        secrets: store, collectionID: file.collectionID)

        // Store contents after, sorted by key text: every key the case names plus every key a value could use.
        for v in c.values {
            for key in [SecretKey(collection: file.collectionID, environment: c.environment?.name ?? "", name: v.name),
                        SecretKey.identity(collection: file.collectionID, environment: c.environment?.name ?? "",
                                           identity: c.identity ?? "", name: v.name)] {
                if let value = try? store.secret(for: key) { written[key] = value }
            }
        }
        let secrets: [[String: Any]] = try written.sorted { $0.key.description < $1.key.description }.map {
            ["key": try jsonObject($0.key), "value": $0.value]
        }
        let actual: [String: Any] = [
            "stored": try jsonObject(stored),
            "run": try jsonObject(run.values),
            "secretNames": run.secretNames.sorted(),
            "environment": try environment.map { try jsonObject($0) } ?? NSNull(),
            "secrets": secrets,
        ]
        try compare(actual, expect: try #require(r["expect"] as? [String: Any]), label: c.name)
        // Nothing secret is in the environment model.
        let modelText = try canonicalJSON(encoding: environment)
        for v in c.values where v.secret { #expect(!modelText.contains(v.value), "\(c.name): secret \(v.name) in the model") }
    }
}
