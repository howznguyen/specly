import Testing
import Foundation
import Yams
import SpeclyTestSupport
@testable import SpeclyCore

// Runs fixtures/collection/resolve/ (templates), fixtures/collection/resolve-request/ (whole requests)
// and fixtures/core-api/ (JSON shapes).

struct DynamicSpec: Decodable {
    var now: Double
    var uuids: [String]

    var values: DynamicValues {
        .fixed(now: Date(timeIntervalSince1970: now), uuids: uuids.compactMap(UUID.init(uuidString:)))
    }
}

struct IssueSpec: Decodable, Equatable {
    var kind: String
    var name: String
    var location: String
}

func issueSpecs(_ e: ResolutionError) -> [IssueSpec] {
    e.issues.map { IssueSpec(kind: $0.kind.rawValue, name: $0.name, location: $0.location) }
}

struct TemplateFile: Decodable {
    struct ScopeSpec: Decodable {
        var label: String
        var values: [String: String]?
        var secrets: [String]?
    }

    struct Case: Decodable {
        var template: String
        var location: String?
        var value: String?
        var error: [IssueSpec]?
    }

    var collection: String
    var environment: String
    var scopes: [ScopeSpec]
    /// Values in the secret store, by variable name.
    var secretStore: [String: String]?
    /// When set, secrets come from an `EnvironmentSecretStore` over these process variables instead.
    var processEnvironment: [String: String]?
    var processEnvironmentPrefix: String?
    var dynamic: DynamicSpec
    var cases: [Case]
}

@Suite("collection: variable resolution")
struct TemplateCases {
    static var files: [String] {
        ((try? Fixtures.files(in: "collection/resolve", ext: "yaml")) ?? []).map(\.lastPathComponent)
    }

    @Test(arguments: files)
    func templatesResolve(_ file: String) throws {
        let spec = try YAMLDecoder().decode(TemplateFile.self, from: Fixtures.data("collection/resolve/\(file)"))
        func key(_ name: String) -> SecretKey { SecretKey(collection: spec.collection, environment: spec.environment, name: name) }
        let store: SecretStore = spec.processEnvironment.map {
            EnvironmentSecretStore(environment: $0, prefix: spec.processEnvironmentPrefix ?? "")
        } ?? InMemorySecretStore(Dictionary(uniqueKeysWithValues: (spec.secretStore ?? [:]).map { (key($0.key), $0.value) }))
        let scopes = spec.scopes.map { s in
            var values: [String: VariableResolver.Scope.Value] = (s.values ?? [:]).mapValues { .plain($0) }
            for name in s.secrets ?? [] { values[name] = .secret(key(name)) }
            return VariableResolver.Scope(label: s.label, values: values)
        }
        let resolver = VariableResolver(scopes: scopes, secrets: store, dynamic: spec.dynamic.values)
        for c in spec.cases {
            do {
                let v = try resolver.resolve(c.template, location: c.location ?? "value")
                #expect(c.error == nil, "\(c.template) should fail")
                #expect(v == c.value, "\(c.template)")
            } catch let e as ResolutionError {
                #expect(c.error != nil, "\(c.template) failed: \(e)")
                if let expected = c.error { #expect(issueSpecs(e) == expected, "\(c.template)") }
            }
        }
    }
}

struct RequestCaseFile: Decodable {
    var description: String?
    /// Collection folder, relative to fixtures/collection/.
    var collection: String
    var request: String
    var environment: String?
    /// The collection part of the secret keys in `secrets` (required with `secrets`).
    var secretKeyCollection: String?
    var secrets: [String: String]?
    /// Run as this identity of the environment.
    var identity: String?
    /// Run values (captured at run time), by name.
    var run: [String: String]?
    /// Resolve with session auth deferred; `expectSessionAuth` is the deferred auth's type (absent: none deferred).
    var deferSessionAuth: Bool?
    var expectSessionAuth: String?
    var dynamic: DynamicSpec
    var expect: ResolvedRequest?
    var error: [IssueSpec]?
}

@Suite("collection: request resolution")
struct RequestCases {
    static var files: [String] {
        ((try? Fixtures.files(in: "collection/resolve-request", ext: "yaml")) ?? []).map(\.lastPathComponent)
    }

    @Test(arguments: files)
    func requestResolves(_ file: String) throws {
        let spec = try YAMLDecoder().decode(RequestCaseFile.self, from: Fixtures.data("collection/resolve-request/\(file)"))
        let collection = try CollectionReader().read(at: Fixtures.url("collection/\(spec.collection)"))
        let found = try #require(collection.request(at: spec.request), "no request \(spec.request)")
        let env = try spec.environment.map { name in try #require(collection.environment(named: name)) }
        if spec.secrets != nil && spec.secretKeyCollection == nil { Issue.record("\(file): secrets need secretKeyCollection") }
        let store = InMemorySecretStore(Dictionary(uniqueKeysWithValues: (spec.secrets ?? [:]).map {
            (SecretKey(collection: spec.secretKeyCollection ?? "", environment: spec.environment ?? "", name: $0.key), $0.value)
        }))
        let identity = try spec.identity.map { name in try #require(env?.identity(named: name), "no identity \(name)") }
        let resolver = VariableResolver(request: found.request, folders: found.folders, collection: collection,
                                        environment: env, identity: identity,
                                        run: RunVariables(values: (spec.run ?? [:]).mapValues { RunVariables.Value(value: $0) }),
                                        secrets: store, dynamic: spec.dynamic.values)
        do {
            let resolved: ResolvedRequest
            if spec.deferSessionAuth == true {
                let r = try resolver.resolveRequestDeferringSessionAuth(found.request, folders: found.folders, collection: collection)
                #expect(r.sessionAuth?.typeName == spec.expectSessionAuth)
                resolved = r.request
            } else {
                resolved = try resolver.resolveRequest(found.request, folders: found.folders, collection: collection)
            }
            let expected = try #require(spec.expect, "expected an error, got \(resolved)")
            #expect(try canonicalJSON(encoding: resolved) == canonicalJSON(encoding: expected))
        } catch let e as ResolutionError {
            let expected = try #require(spec.error, "unexpected error: \(e)")
            #expect(issueSpecs(e) == expected)
        }
    }
}

@Suite("core API: JSON shapes")
struct CoreAPICases {
    static var files: [String] {
        ((try? Fixtures.files(in: "core-api", ext: "json")) ?? []).map(\.lastPathComponent)
    }

    /// Each file is one message; it decodes and encodes back to the same JSON.
    @Test(arguments: files)
    func messageRoundTrips(_ file: String) throws {
        let data = try Fixtures.data("core-api/\(file)")
        let original = try canonicalJSON(JSONSerialization.jsonObject(with: data))
        if file.hasPrefix("command-") {
            #expect(try canonicalJSON(encoding: JSONDecoder().decode(CoreCommand.self, from: data)) == original)
        } else if file.hasPrefix("event-") {
            #expect(try canonicalJSON(encoding: JSONDecoder().decode(CoreEvent.self, from: data)) == original)
        } else {
            Issue.record("core-api files start with command- or event-: \(file)")
        }
    }
}
