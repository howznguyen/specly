import Foundation

/// Host matching helper supporting exact hosts, `*.domain.com` wildcard subdomains, and empty-means-any.
public enum ProxyHostPattern {
    /// Returns `true` when `host` matches `pattern`.
    ///
    /// - Empty pattern matches any host.
    /// - `*.example.com` matches `api.example.com` and `a.b.example.com` (and not bare `example.com`).
    /// - `.example.com` matches both `example.com` and subdomains like `api.example.com`.
    /// - Otherwise compares hostnames case-insensitively (stripping optional brackets around IPv6).
    public static func matches(_ pattern: String, host: String) -> Bool {
        let cleanPattern = normalize(pattern)
        guard !cleanPattern.isEmpty else { return true }
        let cleanHost = normalize(host)
        guard !cleanHost.isEmpty else { return false }

        if cleanPattern == "*" {
            return true
        }
        if cleanPattern.hasPrefix("*.") {
            let suffix = String(cleanPattern.dropFirst(1)) // ".domain.com"
            return cleanHost.hasSuffix(suffix) && cleanHost.count > suffix.count
        }
        if cleanPattern.hasPrefix(".") {
            let bare = String(cleanPattern.dropFirst(1))
            return cleanHost == bare || cleanHost.hasSuffix(cleanPattern)
        }
        return cleanHost == cleanPattern
    }

    /// Evaluates optional include and exclude host filters (empty include list means include all).
    public static func isAllowed(host: String, includePatterns: [String], excludePatterns: [String]) -> Bool {
        let nonEmptyExcludes = excludePatterns.map(normalize).filter { !$0.isEmpty }
        if nonEmptyExcludes.contains(where: { matches($0, host: host) }) {
            return false
        }
        let nonEmptyIncludes = includePatterns.map(normalize).filter { !$0.isEmpty }
        guard !nonEmptyIncludes.isEmpty else { return true }
        return nonEmptyIncludes.contains(where: { matches($0, host: host) })
    }

    private static func normalize(_ raw: String) -> String {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("[") && value.hasSuffix("]") {
            value = String(value.dropFirst().dropLast())
        }
        return value
    }
}

/// Errors raised when evaluating a Map Local rule body source.
public enum ProxyMapLocalError: Error, LocalizedError, Sendable {
    case unreadableFile(path: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let path, let reason):
            "Cannot read Map Local body file '\(path)': \(reason)"
        }
    }
}

/// A local mock override rule for the capture proxy.
///
/// When an incoming HTTP or decrypted HTTPS request matches an enabled rule, the proxy returns the
/// rule's response immediately without contacting the upstream server and sets `mappedLocally = true`.
public struct ProxyMapLocalRule: Identifiable, Codable, Equatable, Sendable {
    /// Where the mocked response body comes from.
    public enum BodySource: Codable, Equatable, Sendable {
        case inline(String)
        case file(path: String)

        enum CodingKeys: String, CodingKey {
            case type
            case content
            case path
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let type = try container.decode(String.self, forKey: .type)
            switch type {
            case "inline":
                self = .inline(try container.decode(String.self, forKey: .content))
            case "file":
                self = .file(path: try container.decode(String.self, forKey: .path))
            default:
                throw DecodingError.dataCorruptedError(
                    forKey: .type,
                    in: container,
                    debugDescription: "Unknown Map Local body source type '\(type)'"
                )
            }
        }

        public func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .inline(let content):
                try container.encode("inline", forKey: .type)
                try container.encode(content, forKey: .content)
            case .file(let path):
                try container.encode("file", forKey: .type)
                try container.encode(path, forKey: .path)
            }
        }
    }

    public var id: UUID
    public var name: String
    public var enabled: Bool
    /// Empty matches any host; supports exact host or `*.domain.com`.
    public var hostPattern: String
    /// Path prefix to match (e.g. `/api/v1/users`). Empty matches any path.
    public var pathPrefix: String
    /// Optional HTTP method filter (e.g. `GET`). Nil or empty matches any method.
    public var method: String?
    public var statusCode: Int
    public var contentType: String
    public var bodySource: BodySource

    public init(
        id: UUID = UUID(),
        name: String,
        enabled: Bool = true,
        hostPattern: String = "",
        pathPrefix: String = "/",
        method: String? = nil,
        statusCode: Int = 200,
        contentType: String = "application/json",
        bodySource: BodySource = .inline("{}")
    ) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.hostPattern = hostPattern
        self.pathPrefix = pathPrefix
        self.method = method
        self.statusCode = statusCode
        self.contentType = contentType
        self.bodySource = bodySource
    }

    /// Returns `true` when this rule is enabled and matches `method`, `host`, and `path` (ignoring query string).
    public func matches(method requestMethod: String, host: String, path: String) -> Bool {
        guard enabled else { return false }

        if let filterMethod = method?.trimmingCharacters(in: .whitespacesAndNewlines), !filterMethod.isEmpty {
            if filterMethod.caseInsensitiveCompare(requestMethod) != .orderedSame {
                return false
            }
        }

        if !ProxyHostPattern.matches(hostPattern, host: host) {
            return false
        }

        let cleanPrefix = pathPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrefix.isEmpty else { return true }

        let requestPathOnly = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? path
        return requestPathOnly.hasPrefix(cleanPrefix)
    }

    /// Resolves the mocked response body bytes from inline text or disk file.
    public func resolveBodyData() throws -> Data {
        switch bodySource {
        case .inline(let text):
            return Data(text.utf8)
        case .file(let path):
            let expanded = (path as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            do {
                return try Data(contentsOf: url)
            } catch {
                throw ProxyMapLocalError.unreadableFile(path: path, reason: error.localizedDescription)
            }
        }
    }
}
