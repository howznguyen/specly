import Foundation
import SpeclyCore
import SpeclyOpenAPI

/// What the Body tab sends.
enum DraftBodyKind: String, CaseIterable, Hashable, Sendable {
    /// No body.
    case none
    /// JSON or other text, as typed.
    case text
    /// `multipart/form-data`: text and file rows.
    case multipart
    /// `application/x-www-form-urlencoded`: text rows.
    case form
    /// One file as the whole body.
    case file
    /// A GraphQL query with optional JSON variables and operation name.
    case graphql
}

/// One multipart row of the Body tab.
struct DraftPart: Identifiable, Hashable, Sendable {
    var id = UUID()
    var enabled = true
    var name: String
    var isFile: Bool
    /// The text value (text rows).
    var value = ""
    /// The file (file rows): absolute, or relative to the collection. Empty: an empty slot.
    var path = ""
    /// The file name to announce instead of the file's own name; empty uses the file's.
    var filename = ""
    /// The part's content type; empty sends the default (none for text, a guess for files).
    var contentType = ""
    /// Content types the spec allows for this part (`image/png, image/jpeg`); shown on empty slots.
    var allowedTypes: [String] = []
    var required = false
    var description: String?
    /// The spec sends this file as base64 text (`format: base64`): the app reads the file and
    /// sends its base64 as a text part.
    var base64 = false
    /// The spec allows the part several times (an array).
    var repeatable = false
    /// The spec's example for a text part: the placeholder, never sent unless typed.
    var example = ""

    /// The core part to send. An empty file slot is sent like a browser with no file chosen.
    var part: MultipartPart {
        MultipartPart(name: name,
                      content: isFile ? .file(path: path, filename: filename.isEmpty ? nil : filename) : .text(value),
                      contentType: contentType.isEmpty ? nil : contentType,
                      enabled: enabled)
    }

    /// The part to send: like `part`, except a base64 file is read now and sent as text. A file
    /// that cannot be read stays a file part, so the send reports it like any missing file.
    var sendPart: MultipartPart {
        guard base64, isFile, enabled, !path.isEmpty, let data = FileManager.default.contents(atPath: path) else { return part }
        return MultipartPart(name: name, content: .text(data.base64EncodedString()),
                             contentType: contentType.isEmpty ? nil : contentType, enabled: enabled)
    }

    init(name: String, isFile: Bool, value: String = "", path: String = "", filename: String = "", contentType: String = "",
         allowedTypes: [String] = [], required: Bool = false, description: String? = nil, enabled: Bool = true) {
        self.name = name
        self.isFile = isFile
        self.value = value
        self.path = path
        self.filename = filename
        self.contentType = contentType
        self.allowedTypes = allowedTypes
        self.required = required
        self.description = description
        self.enabled = enabled
    }

    /// A row from a stored core part.
    init(_ part: MultipartPart) {
        name = part.name
        enabled = part.enabled
        contentType = part.contentType ?? ""
        switch part.content {
        case let .text(value):
            isFile = false
            self.value = value
        case let .file(path, filename):
            isFile = true
            self.path = path
            self.filename = filename ?? ""
        }
    }
}

/// A file a row points at, as the Body tab shows it.
struct FileInfo: Equatable, Sendable {
    enum State: Equatable, Sendable {
        case ok(size: Int64)
        case missing
        case directory
        case unreadable
    }

    let url: URL
    let state: State

    var name: String { url.lastPathComponent }

    /// What is wrong with the file, in a few words; nil when it can be sent.
    var problem: String? {
        switch state {
        case .ok: nil
        case .missing: String(localized: "Not found")
        case .directory: String(localized: "A folder, not a file")
        case .unreadable: String(localized: "Cannot be read")
        }
    }

    /// Looks at the file now (cheap: one `stat`). `root` resolves relative paths (collections).
    static func inspect(_ path: String, root: URL? = nil) -> FileInfo? {
        guard !path.isEmpty else { return nil }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : (root ?? URL(fileURLWithPath: "/")).appendingPathComponent(path)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return FileInfo(url: url, state: .missing) }
        if isDirectory.boolValue { return FileInfo(url: url, state: .directory) }
        guard FileManager.default.isReadableFile(atPath: url.path) else { return FileInfo(url: url, state: .unreadable) }
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0
        return FileInfo(url: url, state: .ok(size: size))
    }
}

/// How a chosen file is written into a request.
enum FileReference {
    /// The path to store for `url`: relative to `collectionRoot` when the file is inside it, else
    /// absolute. `portable` is false for an absolute path in a collection (it will not work on a
    /// teammate's Mac). Live mode has no collection: paths are absolute and that is fine.
    static func path(for url: URL, collectionRoot: URL?) -> (path: String, portable: Bool) {
        let file = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard let collectionRoot else { return (file, true) }
        let root = collectionRoot.standardizedFileURL.resolvingSymlinksInPath().path
        let prefix = root.hasSuffix("/") ? root : root + "/"
        if file.hasPrefix(prefix) { return (String(file.dropFirst(prefix.count)), true) }
        return (file, false)
    }
}

extension Int64 {
    /// `12.3 MB`, `840 KB`, `512 bytes`: file sizes as Finder shows them.
    var fileSizeText: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
