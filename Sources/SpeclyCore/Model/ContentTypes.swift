/// Content types guessed from a file name's extension, for file bodies and multipart file parts that set none.
///
/// A small fixed table (no platform type database), so every platform guesses the same. Pinned by
/// `fixtures/http/content-types.yaml`.
public enum ContentTypes {
    /// The fallback for unknown or missing extensions.
    public static let fallback = "application/octet-stream"

    /// The content type for `path`'s extension (case-insensitive), else ``fallback``.
    public static func guess(path: String) -> String {
        let name = path.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? path
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return fallback }
        let ext = name[name.index(after: dot)...].lowercased()
        return table[ext] ?? fallback
    }

    /// Extension (lower case, no dot) to content type.
    public static let table: [String: String] = [
        // Text and data
        "txt": "text/plain", "text": "text/plain", "log": "text/plain",
        "csv": "text/csv", "tsv": "text/tab-separated-values",
        "html": "text/html", "htm": "text/html", "css": "text/css",
        "js": "text/javascript", "mjs": "text/javascript",
        "md": "text/markdown", "markdown": "text/markdown",
        "json": "application/json", "ndjson": "application/x-ndjson", "jsonl": "application/jsonl",
        "xml": "application/xml", "yaml": "application/yaml", "yml": "application/yaml",
        "graphql": "application/graphql", "gql": "application/graphql",
        // Documents and archives
        "pdf": "application/pdf", "zip": "application/zip", "gz": "application/gzip", "tgz": "application/gzip",
        "tar": "application/x-tar", "7z": "application/x-7z-compressed", "wasm": "application/wasm",
        "doc": "application/msword",
        "docx": "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        "xls": "application/vnd.ms-excel",
        "xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
        "pptx": "application/vnd.openxmlformats-officedocument.presentationml.presentation",
        // Images
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp",
        "svg": "image/svg+xml", "ico": "image/x-icon", "bmp": "image/bmp", "tif": "image/tiff", "tiff": "image/tiff",
        "heic": "image/heic", "avif": "image/avif",
        // Audio and video
        "mp3": "audio/mpeg", "wav": "audio/wav", "ogg": "audio/ogg", "m4a": "audio/mp4", "flac": "audio/flac",
        "mp4": "video/mp4", "mov": "video/quicktime", "webm": "video/webm",
        // Fonts
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
        // Binary
        "bin": "application/octet-stream",
    ]
}
