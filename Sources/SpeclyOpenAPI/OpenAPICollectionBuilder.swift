import Foundation
import SpeclyCore

/// Converts a parsed OpenAPI 3.0 / 3.1 or Swagger 2.0 specification into a plain-YAML
/// `SpeclyCollection` using `{{baseUrl}}` on every request and creating one environment per server.
public enum OpenAPICollectionBuilder {
    public struct BuildResult: Equatable, Sendable {
        public var collection: SpeclyCollection
        public var requestCount: Int
        public var folderCount: Int
        public var environmentNames: [String]
        public var defaultBaseURL: String

        public init(collection: SpeclyCollection, requestCount: Int, folderCount: Int, environmentNames: [String], defaultBaseURL: String) {
            self.collection = collection
            self.requestCount = requestCount
            self.folderCount = folderCount
            self.environmentNames = environmentNames
            self.defaultBaseURL = defaultBaseURL
        }
    }

    /// Builds a `SpeclyCollection` from `parsed`.
    /// - Parameters:
    ///   - parsed: Parsed OpenAPI/Swagger specification.
    ///   - specURL: Source URL or file URL used to resolve relative server paths (for example `/api`).
    ///   - openAPISource: Value written to `collection.yaml`'s `openapi.source` (for example `files/openapi.json`).
    ///   - extraBaseURLs: Optional custom server URLs (for example a user's `http://localhost:3000` dev server).
    ///   - collectionID: Stable collection ID.
    public static func build(
        from parsed: ParsedSpec,
        specURL: URL? = nil,
        openAPISource: String? = nil,
        extraBaseURLs: [String] = [],
        collectionID: String = UUID().uuidString.lowercased()
    ) -> BuildResult {
        let spec = parsed.spec
        let generator = ExampleGenerator(parsed)

        let servers = resolvedServers(from: spec.servers, specURL: specURL, extraBaseURLs: extraBaseURLs)
        let defaultBaseURL = servers.first?.url ?? fallbackOrigin(for: specURL)

        var environments: [Environment] = []
        var usedEnvNames: Set<String> = []
        for server in servers {
            let baseName = inferEnvironmentName(url: server.url, description: server.description)
            let name = uniqueSlug(baseName, used: &usedEnvNames)
            environments.append(Environment(
                name: name,
                description: server.description,
                variables: [EnvironmentVariable(name: "baseUrl", value: server.url)]
            ))
        }
        environments.sort { $0.name < $1.name }

        // Group operations by tag (preserving spec tag order, untagged at root or in "Untagged").
        let usesTags = spec.operations.contains { !$0.tags.isEmpty }
        var tagOrder = spec.tags.map(\.name)
        var byTag: [String: [APIOperation]] = [:]
        var untaggedOps: [APIOperation] = []

        for op in spec.operations {
            if let tag = op.tags.first, !tag.isEmpty {
                if !tagOrder.contains(tag) { tagOrder.append(tag) }
                byTag[tag, default: []].append(op)
            } else {
                untaggedOps.append(op)
            }
        }

        var rootItems: [CollectionItem] = []
        var rootOrder: [String] = []
        var usedRootSlugs: Set<String> = [CollectionFiles.environmentsDirectory, CollectionFiles.filesDirectory]
        var totalRequests = 0
        var totalFolders = 0

        if usesTags {
            for tag in tagOrder {
                guard let ops = byTag[tag], !ops.isEmpty else { continue }
                let folderSlug = uniqueSlug(slugify(tag, fallback: "group"), used: &usedRootSlugs)
                var folderUsedSlugs: Set<String> = []
                var folderItems: [CollectionItem] = []
                var folderOrder: [String] = []

                for op in ops {
                    let req = makeRequest(from: op, generator: generator, usedSlugs: &folderUsedSlugs)
                    folderItems.append(.request(req))
                    folderOrder.append(req.name + ".yaml")
                    totalRequests += 1
                }
                let tagDescription = spec.tags.first(where: { $0.name == tag })?.description
                let folder = Folder(
                    name: folderSlug,
                    description: tagDescription,
                    order: folderOrder,
                    items: folderItems
                )
                rootItems.append(.folder(folder))
                rootOrder.append(folderSlug)
                totalFolders += 1
            }
        }

        for op in untaggedOps {
            let req = makeRequest(from: op, generator: generator, usedSlugs: &usedRootSlugs)
            rootItems.append(.request(req))
            rootOrder.append(req.name + ".yaml")
            totalRequests += 1
        }

        let title = spec.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let collectionName = title.isEmpty
            ? (specURL?.deletingPathExtension().lastPathComponent ?? "API")
            : title

        let collection = SpeclyCollection(
            format: CollectionFormat.current,
            id: collectionID,
            name: collectionName,
            description: spec.description,
            variables: [Variable(name: "baseUrl", value: defaultBaseURL)],
            auth: .none,
            openAPI: openAPISource.map(OpenAPISource.init(source:)),
            order: rootOrder,
            items: rootItems,
            environments: environments
        )

        return BuildResult(
            collection: collection,
            requestCount: totalRequests,
            folderCount: totalFolders,
            environmentNames: environments.map(\.name),
            defaultBaseURL: defaultBaseURL
        )
    }

    private struct ResolvedServer {
        var url: String
        var description: String?
    }

    private static func fallbackOrigin(for specURL: URL?) -> String {
        guard let specURL, !specURL.isFileURL, let host = specURL.host, !host.isEmpty else {
            return "http://localhost:3000"
        }
        var out = "\(specURL.scheme ?? "https")://\(host)"
        if let port = specURL.port { out += ":\(port)" }
        return out
    }

    private static func resolvedServers(from servers: [Server], specURL: URL?, extraBaseURLs: [String]) -> [ResolvedServer] {
        let origin = fallbackOrigin(for: specURL)
        var result: [ResolvedServer] = []
        var seen: Set<String> = []

        func appendURL(_ raw: String, description: String?) {
            var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { return }
            if url.hasPrefix("/") { url = origin + url }
            if !url.contains("://") { url = origin + "/" + url }
            while url.hasSuffix("/") { url.removeLast() }
            guard !url.isEmpty, !seen.contains(url) else { return }
            seen.insert(url)
            result.append(ResolvedServer(url: url, description: description))
        }

        for server in servers {
            var url = server.url
            for variable in server.variables {
                url = url.replacingOccurrences(of: "{\(variable.name)}", with: variable.defaultValue)
            }
            appendURL(url, description: server.description)
        }
        for extra in extraBaseURLs {
            appendURL(extra, description: nil)
        }
        if result.isEmpty {
            appendURL(origin, description: nil)
        }
        return result
    }

    private static func makeRequest(from op: APIOperation, generator: ExampleGenerator, usedSlugs: inout Set<String>) -> Request {
        let rawName = op.operationId
            ?? op.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
            ?? "\(op.method.rawValue.lowercased())-\(op.path)"
        let slug = uniqueSlug(slugify(rawName, fallback: op.method.rawValue.lowercased()), used: &usedSlugs)

        // Rewrite OpenAPI path params `{id}` -> `{{id}}` and pre-fill request variables with sample values.
        var pathTemplate = op.path.hasPrefix("/") ? op.path : "/" + op.path
        var requestVariables: [Variable] = []
        var seenPathVars: Set<String> = []

        for param in op.parameters where param.location == .path {
            let placeholder = "{\(param.name)}"
            pathTemplate = pathTemplate.replacingOccurrences(of: placeholder, with: "{{\(param.name)}}")
            if seenPathVars.insert(param.name).inserted {
                let sample = sampleString(for: param, generator: generator)
                requestVariables.append(Variable(name: param.name, value: sample))
            }
        }
        // Catch any undeclared `{name}` segments still in pathTemplate.
        let regex = try? NSRegularExpression(pattern: #"(?<!\{)\{([A-Za-z0-9_.-]+)\}(?!\})"#)
        if let regex {
            let ns = pathTemplate as NSString
            let matches = regex.matches(in: pathTemplate, range: NSRange(location: 0, length: ns.length))
            var rewritten = pathTemplate
            for match in matches.reversed() {
                guard match.numberOfRanges >= 2 else { continue }
                let varName = ns.substring(with: match.range(at: 1))
                if let swiftRange = Range(match.range, in: rewritten) {
                    rewritten.replaceSubrange(swiftRange, with: "{{\(varName)}}")
                }
                if seenPathVars.insert(varName).inserted {
                    requestVariables.append(Variable(name: varName, value: "1"))
                }
            }
            pathTemplate = rewritten
        }

        let queryParams: [SpeclyCore.Parameter] = op.parameters
            .filter { $0.location == .query }
            .map { param in
                SpeclyCore.Parameter(
                    name: param.name,
                    value: sampleString(for: param, generator: generator),
                    enabled: param.required
                )
            }

        let headerParams: [SpeclyCore.Parameter] = op.parameters
            .filter { $0.location == .header }
            .map { param in
                SpeclyCore.Parameter(
                    name: param.name,
                    value: sampleString(for: param, generator: generator),
                    enabled: param.required
                )
            }

        let body: Body
        if let reqBody = op.requestBody, let example = generator.requestBodyExample(for: op) {
            let hasJSON = reqBody.content.contains { $0.mediaType.lowercased().contains("json") }
            if hasJSON || reqBody.content.isEmpty {
                let text = example.jsonText(pretty: true)
                body = .json(text)
            } else {
                body = .none
            }
        } else {
            body = .none
        }

        let description = [op.summary, op.description]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .first

        return Request(
            name: slug,
            method: op.method.rawValue.uppercased(),
            url: "{{baseUrl}}\(pathTemplate)",
            description: description,
            query: queryParams,
            headers: headerParams,
            auth: .inherit,
            body: body,
            variables: requestVariables
        )
    }

    private static func sampleString(for param: APIParameter, generator: ExampleGenerator) -> String {
        if let node = generator.example(schemaAt: param.pointer + "/schema", purpose: .request) {
            switch node {
            case .string(let s): return s
            case .int(let i): return String(i)
            case .double(let n): return String(n)
            case .bool(let b): return b ? "true" : "false"
            default: break
            }
        }
        if let schema = param.schema {
            if let firstType = schema.types.first {
                switch firstType {
                case "integer", "number": return "1"
                case "boolean": return "true"
                default: break
                }
            }
        }
        return param.location == .path ? "1" : ""
    }

    private static func inferEnvironmentName(url: String, description: String?) -> String {
        let lowerDesc = (description ?? "").lowercased()
        let host = (URL(string: url)?.host ?? url).lowercased()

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
        if lowerDesc.contains("prod") || host.contains("prod") || url.lowercased().hasPrefix("https://") {
            return "production"
        }
        return "default"
    }

    private static func slugify(_ raw: String, fallback: String) -> String {
        var out = ""
        var lastWasDash = false
        for scalar in raw.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                out.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash && !out.isEmpty {
                out.append("-")
                lastWasDash = true
            }
        }
        while out.hasSuffix("-") { out.removeLast() }
        if out.isEmpty { return fallback }
        return String(out.prefix(64))
    }

    private static func uniqueSlug(_ base: String, used: inout Set<String>) -> String {
        if used.insert(base).inserted { return base }
        var n = 2
        while !used.insert("\(base)-\(n)").inserted { n += 1 }
        return "\(base)-\(n)"
    }
}
