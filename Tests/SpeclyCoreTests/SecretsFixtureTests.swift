import Testing
import Foundation
import Yams
import SpeclyTestSupport
@testable import SpeclyCore

// Runs fixtures/secrets/environment-names.yaml (see its README).

struct SecretNamesCase: Decodable {
    struct Name: Decodable {
        var name: String
        var prefix: String?
        var env: String?
        var note: String?
    }
    struct Read: Decodable {
        var key: SecretKey
        var value: String?
    }
    struct Store: Decodable {
        var prefix: String?
        var environment: [String: String]
        var reads: [Read]
    }
    var names: [Name]
    var store: Store
}

@Suite("secrets: environment store")
struct SecretsFixtureTests {
    @Test func environmentNames() throws {
        let spec = try YAMLDecoder().decode(SecretNamesCase.self, from: Fixtures.data("secrets/environment-names.yaml"))
        for c in spec.names {
            #expect(EnvironmentSecretStore.environmentVariableName(for: c.name, prefix: c.prefix ?? "") == c.env,
                    "\(c.name) \(c.note ?? "")")
        }
        let store = EnvironmentSecretStore(environment: spec.store.environment, prefix: spec.store.prefix ?? "")
        for r in spec.store.reads {
            #expect(try store.secret(for: r.key) == r.value, "\(r.key)")
        }
        #expect(throws: SecretStoreError.readOnly) { try store.setSecret("x", for: SecretKey(collection: "c", environment: "e", name: "n")) }
    }
}
