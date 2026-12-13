import Foundation
import SpeclyCore

/// A secret value an import found (a Postman `secret` variable). It goes to the caller's ``SecretStore``, never into a
/// file. Its description hides the value so it cannot end up in logs.
public struct ImportedSecret: Equatable, Sendable, CustomStringConvertible {
    public var key: SecretKey
    public var value: String

    public init(key: SecretKey, value: String) {
        self.key = key
        self.value = value
    }

    public var description: String { "\(key) = <hidden>" }
}

/// The outcome of importing a collection: the model, the report to show first, and the secrets to store.
/// Nothing is on disk until ``write(to:secretStore:)``.
public struct ImportResult: Equatable, Sendable {
    public var collection: SpeclyCollection
    public var report: ImportReport
    public var secrets: [ImportedSecret]
    /// What the collection remembers about this import (written with it), so importing again updates it.
    public var source: ImportSource?

    public init(collection: SpeclyCollection, report: ImportReport, secrets: [ImportedSecret], source: ImportSource? = nil) {
        self.collection = collection
        self.report = report
        self.secrets = secrets
        self.source = source
    }

    /// Why ``write(to:secretStore:)`` refused.
    public enum WriteError: Error, Equatable, Sendable {
        /// The folder already has files; an import only writes a new collection.
        case folderNotEmpty(String)
    }

    /// Stores the secrets, then writes the collection to `root` with ``CollectionWriter``, and its ``source``. Call it only after the user
    /// has seen ``report``. `root` must not exist or be empty, so an import never replaces or prunes existing files.
    @discardableResult
    public func write(to root: URL, secretStore: SecretStore) throws -> WriteReport {
        let existing = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        if existing.contains(where: { $0 != ".DS_Store" }) { throw WriteError.folderNotEmpty(root.path) }
        for s in secrets { try secretStore.setSecret(s.value, for: s.key) }
        let written = try CollectionWriter().write(collection, to: root)
        try source?.write(to: root)
        return written
    }
}

/// The outcome of importing one environment on its own (into an existing collection).
public struct EnvironmentImportResult: Equatable, Sendable {
    public var environment: Environment
    public var report: ImportReport
    public var secrets: [ImportedSecret]
}
