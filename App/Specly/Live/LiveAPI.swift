import Foundation
import SpeclyCore
import SpeclyOpenAPI

/// A spec opened in live mode: the parsed document, the validator and example generator built
/// from it, and the in-memory collection the sidebar shows. Nothing is written to disk yet.
struct LiveAPI: Sendable {
    let parsed: ParsedSpec
    /// True when backed by a real OpenAPI/Swagger spec; false for spec-less YAML collections on disk.
    let hasSpec: Bool
    /// Optional title override (for disk collections whose name comes from `collection.yaml`).
    let displayTitle: String?
    /// Where the spec (or disk collection root) was read from.
    let specURL: URL
    let validator: ResponseValidator
    let generator: ExampleGenerator
    /// Body templates for uploads (worker-1's `UploadAdvisor`).
    let uploads: UploadAdvisor
    /// Parameter checks and value suggestions (worker-1's `ParameterChecker`).
    let parameterChecker: ParameterChecker
    /// The docs page that led to the spec (Swagger UI, Redoc), when there was one.
    var pageURL: URL?

    /// Where the spec came from, as the user knows it: the docs page, else the spec file.
    var sourceURL: URL { pageURL ?? specURL }
    /// Sidebar groups: one per tag, in the spec's tag order, then untagged operations.
    let groups: [RequestGroup]
    /// Operations by sidebar row id.
    let operations: [String: APIOperation]
    /// Base URLs from the spec's servers (Swagger 2: schemes + host + basePath), https first,
    /// falling back to the origin the spec was discovered on.
    let baseURLs: [String]
    /// The first path segment every operation shares (`/api`), or "". Computed once here
    /// because every sidebar row reads it.
    let sharedPathPrefix: String

    var spec: APISpec { parsed.spec }
    var title: String {
        if let displayTitle, !displayTitle.isEmpty { return displayTitle }
        if !spec.title.isEmpty { return spec.title }
        if specURL.isFileURL { return specURL.deletingPathExtension().lastPathComponent }
        return specURL.host ?? "API"
    }
    var specFileName: String { specURL.lastPathComponent.isEmpty ? "spec" : specURL.lastPathComponent }

    init(parsed: ParsedSpec, specURL: URL) {
        self.parsed = parsed
        self.hasSpec = true
        self.displayTitle = nil
        self.specURL = specURL
        self.validator = ResponseValidator(parsed)
        self.generator = ExampleGenerator(parsed)
        self.uploads = UploadAdvisor(parsed)
        self.parameterChecker = ParameterChecker(parsed)

        var operations: [String: APIOperation] = [:]
        var byTag: [String: [RequestItem]] = [:]
        var tagOrder = parsed.spec.tags.map(\.name)
        // Untagged operations: no group at all when the spec uses no tags, else "Untagged" last.
        let usesTags = parsed.spec.operations.contains { !$0.tags.isEmpty }
        let untagged = usesTags ? String(localized: "Untagged") : ""
        for operation in parsed.spec.operations {
            var id = operation.operationId ?? "\(operation.method.rawValue) \(operation.path)"
            if operations[id] != nil { id = "\(operation.method.rawValue) \(operation.path)" }
            operations[id] = operation
            let tag = operation.tags.first ?? untagged
            if tag != untagged, !tagOrder.contains(tag) { tagOrder.append(tag) }
            let summary = operation.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
            byTag[tag, default: []].append(RequestItem(
                id: id,
                method: HTTPMethod(core: operation.method),
                path: operation.path,
                status: .none,
                title: (summary?.isEmpty ?? true) ? operation.operationId : summary))
        }
        self.operations = operations
        self.groups = (tagOrder + [untagged]).compactMap { tag in
            byTag[tag].map { RequestGroup(tag: tag, items: $0) }
        }
        self.baseURLs = Self.baseURLs(servers: parsed.spec.servers, specURL: specURL)
        self.sharedPathPrefix = Self.sharedPrefix(parsed.spec.operations.map(\.path))
    }

    /// Creates a `LiveAPI` representing a YAML collection folder on disk, optionally paired with a local OpenAPI spec.
    init(collection: SpeclyCollection, rootURL: URL, groups: [RequestGroup], parsedSpec: ParsedSpec? = nil, specURL: URL? = nil) {
        let effectiveParsed = parsedSpec ?? ParsedSpec(
            spec: APISpec(format: .openapi31, declaredVersion: "3.1.0", title: collection.name, version: ""),
            document: SpecDocument(format: .openapi31, root: .object(JSONObject())))
        self.parsed = effectiveParsed
        self.hasSpec = parsedSpec != nil
        self.displayTitle = collection.name
        self.specURL = specURL ?? rootURL
        self.validator = ResponseValidator(effectiveParsed)
        self.generator = ExampleGenerator(effectiveParsed)
        self.uploads = UploadAdvisor(effectiveParsed)
        self.parameterChecker = ParameterChecker(effectiveParsed)
        self.operations = [:]
        self.groups = groups
        self.baseURLs = collection.environments.map(\.name)
        self.sharedPathPrefix = ""
    }

    private static func sharedPrefix(_ paths: [String]) -> String {
        guard paths.count > 1, let first = paths.first, first.hasPrefix("/"),
              let segment = first.dropFirst().split(separator: "/").first.map({ "/" + $0 }),
              !segment.contains("{"),
              paths.allSatisfy({ $0.hasPrefix(segment + "/") }) else { return "" }
        return segment
    }

    private static func baseURLs(servers: [Server], specURL: URL) -> [String] {
        var origin: String
        if specURL.isFileURL {
            origin = "http://localhost:3000"
        } else {
            origin = "\(specURL.scheme ?? "https")://\(specURL.host ?? "localhost")"
            if let port = specURL.port { origin += ":\(port)" }
        }
        var urls: [String] = []
        for server in servers {
            var url = server.url
            for variable in server.variables {
                url = url.replacingOccurrences(of: "{\(variable.name)}", with: variable.defaultValue)
            }
            if url.hasPrefix("/") { url = origin + url }
            if !url.contains("://") { url = origin + "/" + url }
            while url.hasSuffix("/") { url.removeLast() }
            if !urls.contains(url) { urls.append(url) }
        }
        if urls.isEmpty { urls = [origin] }
        // https first: the same API over plain http is rarely what someone wants to try.
        return urls.filter { $0.hasPrefix("https://") } + urls.filter { !$0.hasPrefix("https://") }
    }

    /// OpenAPI security requirement for `operation` (public, anonymous-optional, or required).
    func authRequirement(for operation: APIOperation) -> OperationAuthRequirement {
        spec.authRequirement(for: operation)
    }

    /// OpenAPI security requirement for a sidebar row id, or `nil` when not backed by an OpenAPI operation.
    func authRequirement(for operationID: String) -> OperationAuthRequirement? {
        guard hasSpec, let operation = operations[operationID] else { return nil }
        return spec.authRequirement(for: operation)
    }

    /// Whether the OpenAPI spec requires authentication for `operationID`, or `nil` when no spec operation applies.
    func specRequiresAuth(for operationID: String) -> Bool? {
        authRequirement(for: operationID)?.requiresAuth
    }

    /// A non-blocking note when the operation declares security and nothing is configured.
    /// `nil` when the operation needs no auth or lists an anonymous alternative (`{}`).
    func authNote(for operation: APIOperation) -> String? {
        guard spec.requiresAuth(for: operation),
              let first = spec.effectiveSecurity(for: operation).first else { return nil }
        let names = first.schemes.map(\.key).joined(separator: ", ")
        return String(localized: "The spec asks for auth (\(names)); none is set up")
    }

    /// A readable name for the schema at a pointer: the `$ref` target (`Pet`), `[Pet]` for an
    /// array of refs, else the type, else the pointer's last token.
    func schemaLabel(_ pointer: String) -> String {
        guard let tokens = Pointer.tokens(pointer) else { return pointer }
        let node = Self.node(at: pointer, in: parsed.document.root)
        func refName(_ node: JSONNode?) -> String? {
            node?["$ref"]?.stringValue?.split(separator: "/").last.map(String.init)
        }
        if let name = refName(node) { return name }
        if node?["type"]?.stringValue == "array" {
            return "[" + (refName(node?["items"]) ?? node?["items"]?["type"]?.stringValue ?? "?") + "]"
        }
        if let type = node?["type"]?.stringValue {
            return node?["additionalProperties"] != nil && type == "object" ? "map" : type
        }
        return tokens.last ?? pointer
    }

    /// The node at a JSON pointer or `#/` fragment in a document, or `nil`.
    static func node(at pointer: String, in root: JSONNode) -> JSONNode? {
        root.value(at: pointer)
    }

    /// A short summary for the probe row that found the spec ("Swagger 2.0 · 20 endpoint").
    var summary: String {
        let format: String
        switch spec.format {
        case .swagger20: format = "Swagger 2.0"
        default: format = "OpenAPI \(spec.declaredVersion)"
        }
        return String(localized: "\(format) · \(spec.operations.count) endpoints")
    }
}

extension HTTPMethod {
    /// Maps the core's method to the app's display method.
    init(core: SpeclyOpenAPI.HTTPMethod) {
        self = HTTPMethod(rawValue: core.rawValue.uppercased()) ?? .OTHER
    }
}
