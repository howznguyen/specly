import Foundation
import SpeclyCore

/// Extracts a common literal HTTP/HTTPS origin across imported requests into `{{baseUrl}}`
/// and populates both the default collection variable (Postman style) and an environment.
public enum BaseURLExtractor {
    public struct Summary: Equatable, Sendable {
        public var baseURL: String
        public var variableName: String
        public var rewrittenCount: Int
        public var environmentName: String?

        public init(baseURL: String, variableName: String = "baseUrl", rewrittenCount: Int, environmentName: String? = nil) {
            self.baseURL = baseURL
            self.variableName = variableName
            self.rewrittenCount = rewrittenCount
            self.environmentName = environmentName
        }
    }

    /// Scans `collection` for literal HTTP/HTTPS request URLs, picks the most common origin,
    /// rewrites matching request URLs to `{{baseUrl}}...`, sets the default `baseUrl` collection
    /// variable, and creates a matching environment when no environment already defines `baseUrl`.
    ///
    /// Returns `nil` when no literal HTTP/HTTPS request URLs are found.
    @discardableResult
    public static func extract(into collection: inout SpeclyCollection, variableName: String = "baseUrl") -> Summary? {
        var counts: [String: Int] = [:]
        collectOrigins(in: collection.items, counts: &counts)
        guard !counts.isEmpty else { return nil }

        // Pick the most frequent origin; tie-break by https first, then lexicographically.
        let chosen = counts.max { lhs, rhs in
            if lhs.value != rhs.value { return lhs.value < rhs.value }
            let lhsHTTPS = lhs.key.hasPrefix("https://")
            let rhsHTTPS = rhs.key.hasPrefix("https://")
            if lhsHTTPS != rhsHTTPS { return !lhsHTTPS && rhsHTTPS }
            return lhs.key > rhs.key
        }!.key

        var rewritten = 0
        rewriteItems(&collection.items, origin: chosen, variableName: variableName, rewritten: &rewritten)
        guard rewritten > 0 else { return nil }

        // Set default collection variable `baseUrl` (Postman parity: works immediately even with no environment selected).
        if !collection.variables.contains(where: { $0.name == variableName }) {
            collection.variables.insert(Variable(name: variableName, value: chosen), at: 0)
        }

        // Also create a named environment with `baseUrl` when no imported environment already defines it.
        var createdEnvName: String?
        let anyEnvDefinesVar = collection.environments.contains { env in
            env.variables.contains { $0.name == variableName }
        }
        if !anyEnvDefinesVar {
            let baseName = inferEnvironmentName(for: chosen)
            let uniqueName = uniqueEnvironmentName(baseName, existing: Set(collection.environments.map(\.name)))
            collection.environments.append(Environment(
                name: uniqueName,
                variables: [EnvironmentVariable(name: variableName, value: chosen)]
            ))
            collection.environments.sort { $0.name < $1.name }
            createdEnvName = uniqueName
        }

        return Summary(
            baseURL: chosen,
            variableName: variableName,
            rewrittenCount: rewritten,
            environmentName: createdEnvName
        )
    }

    /// Infers a clean environment slug (`local`, `dev`, `staging`, `production`) from a base URL or description.
    public static func inferEnvironmentName(for urlString: String, description: String? = nil) -> String {
        let lowerDesc = (description ?? "").lowercased()
        let lowerURL = urlString.lowercased()
        let host = (URL(string: urlString)?.host ?? lowerURL).lowercased()

        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") || host.hasSuffix(".localhost")
            || lowerDesc.contains("local") {
            return "local"
        }
        if host.contains("dev") || lowerDesc.contains("dev") {
            return "dev"
        }
        if host.contains("staging") || host.contains("stage") || host.contains("uat") || host.contains("qa") || host.contains("sandbox")
            || lowerDesc.contains("staging") || lowerDesc.contains("sandbox") || lowerDesc.contains("test") {
            return "staging"
        }
        if lowerDesc.contains("prod") || host.contains("prod") || lowerURL.hasPrefix("https://") {
            return "production"
        }
        return "default"
    }

    /// Extracts `scheme://host[:port]` from a literal HTTP/HTTPS URL string (skipping template-prefixed URLs).
    public static func literalOrigin(of rawURL: String) -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("{{") else { return nil }
        guard let schemeEnd = trimmed.range(of: "://") else { return nil }
        let scheme = trimmed[..<schemeEnd.lowerBound].lowercased()
        guard scheme == "http" || scheme == "https" else { return nil }

        let afterScheme = trimmed[schemeEnd.upperBound...]
        let hostEnd = afterScheme.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? afterScheme.endIndex
        let authority = String(afterScheme[..<hostEnd])
        guard !authority.isEmpty, !authority.contains("{{") else { return nil }
        return "\(scheme)://\(authority)"
    }

    /// Rewrites `rawURL` from `<origin><rest>` to `{{variableName}}<rest>` when its origin matches exactly.
    public static func rewriteURL(_ rawURL: String, matchingOrigin origin: String, variableName: String = "baseUrl") -> String? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let found = literalOrigin(of: trimmed), found.caseInsensitiveCompare(origin) == .orderedSame else {
            return nil
        }
        let remainder = trimmed.dropFirst(found.count)
        return "{{\(variableName)}}\(remainder)"
    }

    private static func collectOrigins(in items: [CollectionItem], counts: inout [String: Int]) {
        for item in items {
            switch item {
            case .request(let request):
                if let origin = literalOrigin(of: request.url) {
                    counts[origin, default: 0] += 1
                }
            case .folder(let folder):
                collectOrigins(in: folder.items, counts: &counts)
            }
        }
    }

    private static func rewriteItems(_ items: inout [CollectionItem], origin: String, variableName: String, rewritten: inout Int) {
        for index in items.indices {
            switch items[index] {
            case .request(var request):
                if let updated = rewriteURL(request.url, matchingOrigin: origin, variableName: variableName) {
                    request.url = updated
                    items[index] = .request(request)
                    rewritten += 1
                }
            case .folder(var folder):
                rewriteItems(&folder.items, origin: origin, variableName: variableName, rewritten: &rewritten)
                items[index] = .folder(folder)
            }
        }
    }

    private static func uniqueEnvironmentName(_ base: String, existing: Set<String>) -> String {
        if !existing.contains(base) { return base }
        var n = 2
        while existing.contains("\(base)-\(n)") { n += 1 }
        return "\(base)-\(n)"
    }
}
