import Foundation

/// Variables that live only in memory until the app quits (captures with `scope: run`). They come first in
/// resolution: a value captured at run time wins over every variable written in a file. The app keeps one per open
/// collection; the CLI keeps one per run.
public struct RunVariables: Codable, Equatable, Sendable {
    public struct Value: Codable, Equatable, Hashable, Sendable {
        public var value: String
        /// Shown masked; never written to a file or the secret store.
        public var secret: Bool

        public init(value: String, secret: Bool = false) {
            self.value = value
            self.secret = secret
        }
    }

    public var values: [String: Value]

    public init(values: [String: Value] = [:]) {
        self.values = values
    }

    public subscript(name: String) -> Value? {
        get { values[name] }
        set { values[name] = newValue }
    }

    public mutating func set(_ value: String, for name: String, secret: Bool = false) {
        values[name] = Value(value: value, secret: secret)
    }

    @discardableResult
    public mutating func remove(_ name: String) -> Value? {
        values.removeValue(forKey: name)
    }

    /// Names to mask in the UI and in exports.
    public var secretNames: Set<String> { Set(values.filter(\.value.secret).keys) }
}

/// Where one captured value went.
public struct StoredCapture: Codable, Equatable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        /// Stored in the scope the rule asked for.
        case stored
        /// The rule asked for `environment` or `identity`, none is active: stored in `run` instead.
        case fellBackToRun
        /// Writing the secret store failed (``message``). Nothing was stored.
        case secretStoreFailed
    }

    public var name: String
    public var kind: Kind
    /// Where the value is now.
    public var scope: CaptureRule.Scope
    public var secret: Bool
    /// The environment model changed (a value, or a variable that was added or became secret): the app saves the
    /// environment file.
    public var environmentChanged: Bool
    public var message: String?

    public init(name: String, kind: Kind, scope: CaptureRule.Scope, secret: Bool, environmentChanged: Bool = false,
                message: String? = nil) {
        self.name = name
        self.kind = kind
        self.scope = scope
        self.secret = secret
        self.environmentChanged = environmentChanged
        self.message = message
    }
}

/// Stores captured values.
///
/// - `run`: in ``RunVariables`` (secrets too, masked; they never reach a file or the secret store).
/// - `environment` / `identity`: plain values go into the environment model as `literal` (never expanded, so a
///   response cannot make a later request expand another variable or a secret; the app writes the file). A secret
///   capture, or a capture into a variable that is already secret, goes to the secret store under the same key as a
///   secret variable (``SecretKey/init(collection:environment:name:)``, ``SecretKey/identity(collection:environment:identity:name:)``),
///   and the variable in the model becomes `secret: true` with no value.
/// - With no active environment (or identity), the value is stored in `run` and reported as `fellBackToRun`.
/// - A value stored in `environment` or `identity` removes a run value of the same name, so the latest capture is the
///   one used.
public enum CaptureStore {
    public static func store(
        _ values: [CapturedValue], run: inout RunVariables, environment: inout Environment?, identity: String?,
        secrets: SecretStore, collectionID: String
    ) -> [StoredCapture] {
        values.map { value in
            func toRun(_ kind: StoredCapture.Kind) -> StoredCapture {
                run.set(value.value, for: value.name, secret: value.secret)
                return StoredCapture(name: value.name, kind: kind, scope: .run, secret: value.secret)
            }
            switch value.scope {
            case .run:
                return toRun(.stored)
            case .environment:
                guard var env = environment else { return toRun(.fellBackToRun) }
                let key = SecretKey(collection: collectionID, environment: env.name, name: value.name)
                let stored = write(value, into: &env.variables, key: key, secrets: secrets, scope: .environment)
                environment = env
                if stored.kind == .stored { run.remove(value.name) }
                return stored
            case .identity:
                guard var env = environment, let identity, let index = env.identities.firstIndex(where: { $0.name == identity }) else {
                    return toRun(.fellBackToRun)
                }
                let key = SecretKey.identity(collection: collectionID, environment: env.name, identity: identity, name: value.name)
                let stored = write(value, into: &env.identities[index].variables, key: key, secrets: secrets, scope: .identity)
                environment = env
                if stored.kind == .stored { run.remove(value.name) }
                return stored
            }
        }
    }

    private static func write(
        _ value: CapturedValue, into variables: inout [EnvironmentVariable], key: SecretKey, secrets: SecretStore,
        scope: CaptureRule.Scope
    ) -> StoredCapture {
        let index = variables.firstIndex { $0.name == value.name }
        let secret = value.secret || (index.map { variables[$0].secret } ?? false)
        let updated = secret
            ? EnvironmentVariable(name: value.name, value: nil, secret: true)
            : EnvironmentVariable(name: value.name, value: value.value, secret: false, literal: true)
        if secret {
            do {
                try secrets.setSecret(value.value, for: key)
            } catch {
                return StoredCapture(name: value.name, kind: .secretStoreFailed, scope: scope, secret: true,
                                     message: "Could not store secret '\(value.name)': \(error)")
            }
        }
        var changed = true
        if let index {
            changed = variables[index] != updated
            variables[index] = updated
        } else {
            variables.append(updated)
        }
        return StoredCapture(name: value.name, kind: .stored, scope: scope, secret: secret, environmentChanged: changed)
    }
}
