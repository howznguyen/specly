import Foundation
import SpeclyCore

/// Chains a primary secret store (e.g. macOS Keychain) with a fallback (e.g. environment variables).
///
/// Reads check `primary` first; if missing or unavailable, `fallback` is consulted.
/// Writes go to `primary`; if `primary` is read-only they propagate `SecretStoreError.readOnly`.
public struct CompositeSecretStore: SecretStore, Sendable {
    public let primary: any SecretStore
    public let fallback: any SecretStore

    public init(primary: any SecretStore, fallback: any SecretStore) {
        self.primary = primary
        self.fallback = fallback
    }

    public func secret(for key: SecretKey) throws -> String? {
        do {
            if let value = try primary.secret(for: key) {
                return value
            }
        } catch {
            // If primary fails (e.g. locked keychain in a headless session), try fallback before surfacing error.
            if let value = try? fallback.secret(for: key) {
                return value
            }
            throw error
        }
        return try fallback.secret(for: key)
    }

    public func setSecret(_ value: String, for key: SecretKey) throws {
        try primary.setSecret(value, for: key)
    }

    public func removeSecret(for key: SecretKey) throws {
        try primary.removeSecret(for: key)
    }
}
