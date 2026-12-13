import Foundation
import SpeclyCore

/// What a collection remembers about the import that made it, so importing the same source again updates it instead
/// of making a copy. Stored as `.specly/import-source.json` at the collection root (hidden entries are never read as
/// collection files and never pruned). Written by ``ImportResult/write(to:secretStore:)`` and
/// ``ReimportResult/write(to:secretStore:)``.
public struct ImportSource: Codable, Equatable, Sendable {
    /// Where one source item went in the collection.
    public struct Entry: Codable, Equatable, Hashable, Sendable {
        public enum Kind: String, Codable, Sendable { case request, folder }
        public var kind: Kind
        /// Display path, `Pets/Get pet` (no extension).
        public var path: String

        public init(kind: Kind, path: String) {
            self.kind = kind
            self.path = path
        }
    }

    /// The file's own version.
    public var format: Int
    public var kind: ImportReport.Source
    /// The source's own id (Postman `_postman_id`), when it has one.
    public var sourceID: String?
    /// Source item id (Postman item `id`) to where it went.
    public var items: [String: Entry]
    /// The collection exactly as that import produced it, before any edit: the common base of the next merge.
    public var base: SpeclyCollection

    public init(kind: ImportReport.Source, sourceID: String?, items: [String: Entry], base: SpeclyCollection) {
        self.format = 1
        self.kind = kind
        self.sourceID = sourceID
        self.items = items
        self.base = base
    }

    /// The path inside a collection folder.
    public static let relativePath = ".specly/import-source.json"

    /// The import source stored in a collection folder, or nil when the collection was not imported.
    public static func read(at root: URL) throws -> ImportSource? {
        let url = root.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(ImportSource.self, from: Data(contentsOf: url))
    }

    /// Writes the file with sorted keys, so it only changes when its content does.
    func write(to root: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(self)
        data.append(0x0A)
        try CollectionWriter.writeIfChanged(data, to: root.appendingPathComponent(Self.relativePath))
    }
}

/// How a re-import merged with the user's collection (part of ``ImportReport``). Items are `kind:path`, for example
/// `request:Pets/Get pet`, `folder:Pets`, `environment:Dev`, `collection:`.
public struct MergeReport: Codable, Equatable, Sendable {
    public struct Updated: Codable, Equatable, Sendable {
        public var item: String
        /// Top-level fields the import changed (`url`, `headers`, `auth`).
        public var fields: [String]
    }

    public struct Conflict: Codable, Equatable, Sendable {
        public var item: String
        /// `bothChanged`, `editedRemovedInImport`, `removedEditedInImport` or `bothAdded`.
        public var kind: String
        /// Fields the user changed: their values are kept.
        public var yourFields: [String]
        /// Fields the import changed.
        public var importFields: [String]
    }

    /// New in the source.
    public var added: [String]
    /// Gone from the source and not edited by the user: removed.
    public var removed: [String]
    /// Changed in the source, not edited by the user: updated.
    public var updated: [Updated]
    /// Both changed. The user's fields win, the import's other fields are taken, and an item one side deleted is kept.
    public var conflicts: [Conflict]
    /// Edited by the user, unchanged in the source: kept as edited.
    public var keptEdits: [String]

    init(_ d: ReloadDiff) {
        added = d.added.map(\.description)
        removed = d.removed.map(\.description)
        updated = d.changed.map { Updated(item: $0.item.description, fields: $0.fields) }
        conflicts = d.conflicts.map { c in
            let kind: String
            switch c.kind {
            case .bothChanged: kind = "bothChanged"
            case .editedRemovedOnDisk: kind = "editedRemovedInImport"
            case .removedEditedOnDisk: kind = "removedEditedInImport"
            case .bothAdded: kind = "bothAdded"
            }
            return Conflict(item: c.item.description, kind: kind, yourFields: c.localFields, importFields: c.diskFields)
        }
        keptEdits = d.keptEdits.map(\.description)
    }
}

/// A re-import merged into an existing collection. Nothing is on disk until ``write(to:secretStore:)``.
public struct ReimportResult: Equatable, Sendable {
    /// The user's collection with the source's changes merged in.
    public var collection: SpeclyCollection
    /// The import report, with ``ImportReport/merge`` set.
    public var report: ImportReport
    public var secrets: [ImportedSecret]
    /// The new import source (base for the next re-import).
    public var source: ImportSource

    /// Writes the merged collection over `root` (files the merge removed are pruned) and the new import source. A
    /// secret is stored only when the store has no value for it yet, so a value the user set is kept.
    @discardableResult
    public func write(to root: URL, secretStore: SecretStore) throws -> WriteReport {
        for s in secrets where try secretStore.secret(for: s.key) == nil { try secretStore.setSecret(s.value, for: s.key) }
        let written = try CollectionWriter().write(collection, to: root)
        try source.write(to: root)
        return written
    }
}
