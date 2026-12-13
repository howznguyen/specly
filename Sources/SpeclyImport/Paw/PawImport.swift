import Foundation
import SpeclyCore

/// Reads Paw / RapidAPI for Mac `.paw` documents (Core Data binary stores, model versions 2–11) into a
/// ``SpeclyCollection`` with a full ``ImportReport``.
///
/// Pure Swift (no CoreData, AppKit or `NSKeyedUnarchiver`), so the same reader runs on macOS and Linux.
public enum PawImport {
    public struct Options: Sendable {
        /// The new collection's ``SpeclyCollection/id``. Nil: the Paw document UUID (lower-cased), else a new UUID.
        public var collectionID: String?
        /// Collection name when the Paw file has no project name (for example the `.paw` filename stem).
        /// Defaults to `"Imported Paw document"`.
        public var collectionName: String?

        public init(collectionID: String? = nil, collectionName: String? = nil) {
            self.collectionID = collectionID
            self.collectionName = collectionName
        }
    }

    /// Imports a `.paw` binary document from `data`.
    /// - Throws: ``ImportError`` (`notPaw`, `invalidPaw`, or `unsupportedVersion`) when the input is not a valid or
    ///   supported Paw document.
    public static func collection(_ data: Data, options: Options = Options()) throws -> ImportResult {
        let document = try PawDocument(data: data)
        var walker = PawWalker(document: document)
        return walker.build(options: options)
    }

    /// Imports a `.paw` file at `url`, defaulting ``Options/collectionName`` to the file name without `.paw`.
    /// - Throws: ``ImportError`` when the file is not a valid or supported Paw document, or a file-read error.
    public static func collection(contentsOf url: URL, options: Options = Options()) throws -> ImportResult {
        let data = try Data(contentsOf: url)
        var opts = options
        if opts.collectionName == nil {
            let stem = url.deletingPathExtension().lastPathComponent
            if !stem.isEmpty { opts.collectionName = stem }
        }
        return try collection(data, options: opts)
    }
}
