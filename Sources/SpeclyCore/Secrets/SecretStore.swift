import Foundation

/// Identifies one secret value: `(collection, environment, variable name)`.
public struct SecretKey: Codable, Hashable, Sendable, CustomStringConvertible {
    public var collection: String
    public var environment: String
    public var name: String

    public init(collection: String, environment: String, name: String) {
        self.collection = collection
        self.environment = environment
        self.name = name
    }

    public var description: String { "\(collection)/\(environment)/\(name)" }
}

/// Error from a secret store.
public enum SecretStoreError: Error, Equatable, Sendable {
    /// The store cannot be written (for example ``EnvironmentSecretStore``).
    case readOnly
    /// The platform store failed (message from the platform).
    case failure(String)
}

/// Where secret environment values live. Environment files on disk only name the secret.
///
/// The Mac app implements this with the Keychain; CI uses ``EnvironmentSecretStore``.
public protocol SecretStore: Sendable {
    /// The secret's value, or nil when it is not set.
    func secret(for key: SecretKey) throws -> String?
    func setSecret(_ value: String, for key: SecretKey) throws
    func removeSecret(for key: SecretKey) throws
}

/// Reads secrets from process environment variables, ignoring collection and environment. Meant for CI. Read-only.
///
/// A variable's secret is read from the variable's own name (`token: secret` reads `$token`, or `$SPECLY_token` with
/// prefix `SPECLY_`). Reserved names cannot be environment variable names, so they map (see
/// ``environmentVariableName(for:prefix:)``): an identity's secret `@identity.<id>.<var>` reads
/// `$SPECLY_IDENTITY_<ID>__<VAR>`. Cached tokens (`@auth.*`, `@identity.<id>.auth.<flowKey>`) are never read, so
/// CI logs in afresh each run (and cannot store tokens: setting one throws ``SecretStoreError/readOnly``).
public struct EnvironmentSecretStore: SecretStore {
    private let values: [String: String]
    /// Optional prefix for plain variable names, for example `SPECLY_` so `token` reads `$SPECLY_token`.
    public let prefix: String

    public init(environment: [String: String] = ProcessInfo.processInfo.environment, prefix: String = "") {
        self.values = environment
        self.prefix = prefix
    }

    public func secret(for key: SecretKey) throws -> String? {
        Self.environmentVariableName(for: key.name, prefix: prefix).flatMap { values[$0] }
    }

    public func setSecret(_ value: String, for key: SecretKey) throws { throw SecretStoreError.readOnly }
    public func removeSecret(for key: SecretKey) throws { throw SecretStoreError.readOnly }

    /// The environment variable a secret name is read from, or nil when it is never read from the environment.
    ///
    /// - Plain names: `prefix + name`, unchanged.
    /// - `@identity.<id>.<var>`: `SPECLY_IDENTITY_<ID>__<VAR>` (no prefix), where `<ID>` and `<VAR>` are upper-cased
    ///   and every character other than `A-Z` and `0-9` becomes `_`. The double underscore keeps the identity and the
    ///   variable apart. Names that differ only in those characters (`a-b`, `a_b`, `a.b`) share a variable.
    /// - `@identity.<id>.auth.<flowKey>` (16 lower-case hex digits), `@auth.<...>` and any other `@` name: nil.
    public static func environmentVariableName(for name: String, prefix: String = "") -> String? {
        guard name.hasPrefix(SecretKey.reservedPrefix) else { return prefix + name }
        let identityPrefix = SecretKey.reservedPrefix + "identity."
        guard name.hasPrefix(identityPrefix) else { return nil }
        let rest = name.dropFirst(identityPrefix.count)
        // Identity names never contain a dot; variable names may.
        guard let dot = rest.firstIndex(of: "."), dot != rest.startIndex else { return nil }
        let identity = rest[..<dot]
        let variable = rest[rest.index(after: dot)...]
        guard !variable.isEmpty, !isTokenCache(variable) else { return nil }
        return "SPECLY_IDENTITY_" + envSafe(identity) + "__" + envSafe(variable)
    }

    private static func isTokenCache(_ s: Substring) -> Bool {
        guard s.hasPrefix("auth.") else { return false }
        let key = s.dropFirst(5)
        return key.count == 16 && key.unicodeScalars.allSatisfy { ("0"..."9").contains($0) || ("a"..."f").contains($0) }
    }

    private static func envSafe(_ s: Substring) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { c -> Unicode.Scalar in
            if ("A"..."Z").contains(c) || ("0"..."9").contains(c) { return c }
            if ("a"..."z").contains(c) { return Unicode.Scalar(c.value - 32) ?? "_" }
            return "_"
        }))
    }
}

/// A thread-safe in-memory secret store, for tests and previews.
public final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [SecretKey: String]

    public init(_ values: [SecretKey: String] = [:]) {
        self.values = values
    }

    public func secret(for key: SecretKey) throws -> String? {
        lock.withLock { values[key] }
    }

    public func setSecret(_ value: String, for key: SecretKey) throws {
        lock.withLock { values[key] = value }
    }

    public func removeSecret(for key: SecretKey) throws {
        lock.withLock { _ = values.removeValue(forKey: key) }
    }
}
