import Foundation

/// A change under a watched collection folder.
public struct FileChange: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case created, modified, removed, renamed
        /// Too many changes to list (for example after `git pull` or a branch switch): reload everything.
        case rescan
    }

    public var kind: Kind
    /// Path relative to the watched root; empty for ``Kind/rescan``.
    public var path: String

    public init(kind: Kind, path: String) {
        self.kind = kind
        self.path = path
    }
}

/// Watches a collection folder so the app can reload after an outside edit or `git pull`.
///
/// The Mac app implements this with FSEvents. The core never imports CoreServices.
public protocol FileWatcher: Sendable {
    /// Changes under `root` until the stream is cancelled. Implementations may coalesce
    /// bursts into one ``FileChange/Kind/rescan``.
    func changes(under root: URL) -> AsyncStream<[FileChange]>
}

/// Placeholder for sharing a collection through a sync service (CloudKit in the Pro app).
///
/// Kept minimal on purpose: the shared unit is the same set of files the ``CollectionWriter`` produces,
/// so a provider only moves file bytes. Conflict handling is designed later.
public protocol SyncProvider: Sendable {
    /// Uploads changed files (relative path to bytes; nil means deleted) for a collection.
    func push(collection: String, files: [String: Data?]) async throws
    /// Remote changes for a collection, as relative path to bytes (nil means deleted).
    func remoteChanges(collection: String) -> AsyncThrowingStream<[String: Data?], Error>
}
