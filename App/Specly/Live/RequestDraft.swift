import Foundation
import SpeclyCore
import SpeclyOpenAPI

/// One editable parameter, built from the spec.
struct DraftParam: Identifiable, Hashable, Sendable {
    var name: String
    let location: ParameterLocation
    var value: String
    var enabled: Bool
    let required: Bool
    /// Small muted type text shown next to the value: `integer · int64`, `array · enum`.
    let typeText: String
    let isArray: Bool
    let description: String?
    /// From the spec (name fixed, cannot be removed); false for rows the user added.
    var fromSpec = true
    /// The spec's example, default or first enum value: shown as the placeholder, never sent unless typed.
    var example = ""
    /// Stable row identity: a table row keeps it, so focus and edits stay on the same row.
    var uid = UUID()
    var id: UUID { uid }
    /// Raw percent-encoded spelling from a pasted/stored URL so untouched SigV4 / presigned query
    /// parameters (`%2F`, `%3B`, signatures) are sent byte-for-byte unchanged.
    var rawName: String? = nil
    var rawValue: String? = nil

    /// A row the user added in the table.
    static func user(
        _ name: String,
        _ value: String,
        enabled: Bool,
        location: ParameterLocation,
        rawName: String? = nil,
        rawValue: String? = nil,
        id: UUID = UUID()
    ) -> DraftParam {
        var param = DraftParam(name: name, location: location, value: value, enabled: enabled, required: false, typeText: "",
                               isArray: false, description: nil, fromSpec: false, rawName: rawName, rawValue: rawValue)
        param.uid = id
        return param
    }
}

/// The editable request for one operation: params prefilled from the spec, body from the
/// example generator. Edits live in memory for the session.
struct RequestDraft: Equatable, Sendable {
    let operationID: String
    /// The spec's method, lowercase as the core has it; sent uppercased.
    var method: String
    var pathTemplate: String
    var params: [DraftParam]
    var body: String
    let bodyMediaType: String?
    let accept: String
    /// Auto headers (Accept, User-Agent, Content-Type...) the user turned off, lower-cased names.
    var disabledAutoHeaders: Set<String> = []
    /// What the Body tab sends: text, multipart rows, one file, or nothing.
    var bodyKind: DraftBodyKind
    /// Multipart rows (kept when switching kinds, so nothing typed is lost).
    var parts: [DraftPart]
    /// The file sent as the whole body (`file` kind); empty until one is chosen.
    var filePath = ""
    /// Its content type; empty uses a guess from the file name.
    var fileContentType = ""
    /// Content types the spec allows for a file body, shown before a file is chosen.
    var fileAllowedTypes: [String] = []
    /// GraphQL query document (`graphql` kind).
    var graphqlQuery = ""
    /// GraphQL variables JSON text (`graphql` kind).
    var graphqlVariables = ""
    /// Selected operation name when a GraphQL document has multiple operations (`graphql` kind).
    var graphqlOperationName: String? = nil
    /// Every media type the spec lists for the body (`application/json`, `multipart/form-data`).
    let bodyMediaTypes: [String]
    /// The spec's body templates (worker-1's `UploadAdvisor`), one per media type; the first is the default.
    let templates: [BodyTemplate]
    /// For disk YAML collection requests: the raw URL template from `<request>.yaml`.
    var diskURLTemplate: String? = nil
    /// Explicit full-URL override when the user pastes an external URL (e.g. an S3/R2/GCS presigned
    /// upload URL or `{{presignedUrl}}`) into the URL bar, bypassing `baseURL`.
    var urlOverride: String? = nil
    /// True when this draft belongs to a disk YAML collection (body tab is always available).
    var isDiskRequest: Bool = false

    /// The template the current kind is checked against.
    var template: BodyTemplate? { templates.first { Self.kind(of: $0) == bodyKind } }

    /// Findings of the spec's upload checks for what would be sent now (worker-1's `UploadChecker`).
    var uploadFindings: [UploadFinding] {
        guard let template = template ?? templates.first, bodyKind != .text else { return [] }
        return UploadChecker.check(resolvedBody(readingBase64: false), against: template)
    }

    static func kind(of template: BodyTemplate) -> DraftBodyKind {
        switch template.kind {
        case .json, .text: .text
        case .form: .form
        case .multipart: .multipart
        case .file: .file
        }
    }

    /// Rows from a multipart or form template: the prefilled body plus each part's hints.
    static func rows(_ template: BodyTemplate) -> [DraftPart] {
        let fields: [(name: String, enabled: Bool, isFile: Bool, value: String, contentType: String?)]
        switch template.body() {
        case let .multipart(parts):
            fields = parts.map { part in
                if case let .text(value) = part.content { return (part.name, part.enabled, false, value, part.contentType) }
                return (part.name, part.enabled, true, "", part.contentType)
            }
        case let .formURLEncoded(params):
            fields = params.map { ($0.name, $0.enabled, false, $0.value, nil) }
        default:
            fields = []
        }
        return zip(fields, template.parts).map { field, spec in
            // The template's text values are spec examples: placeholders, not values.
            var row = DraftPart(name: field.name, isFile: field.isFile, value: "", contentType: field.contentType ?? "",
                                allowedTypes: spec.allowedContentTypes, required: spec.required, description: spec.description,
                                enabled: field.enabled)
            row.base64 = spec.transferEncoding?.lowercased() == "base64"
            row.repeatable = spec.repeatable
            row.example = field.isFile ? "" : field.value
            return row
        }
    }

    var hasBody: Bool { isDiskRequest || bodyMediaType != nil }

    /// The body as stored in a disk collection's YAML request file.
    var diskBody: Body {
        switch bodyKind {
        case .none:
            return .none
        case .text:
            guard !body.isEmpty else { return .none }
            return MediaTypeInfo.isJSON(textMediaType) ? .json(body) : .raw(content: body, contentType: bodyMediaType)
        case .form:
            return .formURLEncoded(parts.map { SpeclyCore.Parameter(name: $0.name, value: $0.value, enabled: $0.enabled) })
        case .multipart:
            return .multipart(parts.map(\.part))
        case .file:
            guard !filePath.isEmpty else { return .none }
            return .file(path: filePath, contentType: fileContentType.isEmpty ? nil : fileContentType)
        case .graphql:
            let vars = graphqlVariables.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : graphqlVariables
            let op = graphqlOperationName?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .graphql(query: graphqlQuery, variables: vars, operationName: op?.isEmpty == true ? nil : op)
        }
    }

    /// The text body's content type: the spec's JSON or text type, else JSON.
    var textMediaType: String {
        if let bodyMediaType, !bodyMediaType.lowercased().hasPrefix("multipart/"), !Self.isFileType(bodyMediaType) { return bodyMediaType }
        return bodyMediaTypes.first { MediaTypeInfo.isJSON($0) } ?? "application/json"
    }

    /// Paths of enabled file rows (or the file body) that point at nothing usable now.
    var fileProblems: [(path: String, state: FileInfo.State)] {
        let paths: [String]
        switch bodyKind {
        case .multipart: paths = parts.filter { $0.enabled && $0.isFile && !$0.path.isEmpty }.map(\.path)
        case .form: paths = []
        case .file: paths = [filePath]
        default: paths = []
        }
        return paths.compactMap { path in
            guard let info = FileInfo.inspect(path) else { return (path, .missing) }
            if case .ok = info.state { return nil }
            return (path, info.state)
        }
    }

    /// The multipart or file body as stored in the live settings (paths only).
    var storedBody: Body? {
        switch bodyKind {
        case .multipart: .multipart(parts.map(\.part))
        case .form: .formURLEncoded(parts.map { SpeclyCore.Parameter(name: $0.name, value: $0.value, enabled: $0.enabled) })
        case .file: .file(path: filePath, contentType: fileContentType.isEmpty ? nil : fileContentType)
        default: nil
        }
    }

    /// Restores a multipart or file body kept in the live settings.
    mutating func restore(_ stored: Body) {
        switch stored {
        case let .multipart(stored):
            // Keep the spec's hints (allowed types, required) for rows that are still there.
            parts = stored.map { part in
                var row = DraftPart(part)
                if let spec = parts.first(where: { $0.name == part.name && $0.isFile == row.isFile }) {
                    row.allowedTypes = spec.allowedTypes
                    row.required = spec.required
                    row.description = spec.description
                    row.base64 = spec.base64
                    row.repeatable = spec.repeatable
                }
                return row
            }
            bodyKind = .multipart
        case let .formURLEncoded(fields):
            parts = fields.map { field in
                var row = DraftPart(name: field.name, isFile: false, value: field.value, enabled: field.enabled)
                if let spec = parts.first(where: { $0.name == field.name }) { row.required = spec.required; row.description = spec.description }
                return row
            }
            bodyKind = .form
        case let .file(path, contentType):
            filePath = path
            fileContentType = contentType ?? ""
            bodyKind = .file
        case let .graphql(query, variables, operationName):
            graphqlQuery = query
            graphqlVariables = variables ?? ""
            graphqlOperationName = operationName
            bodyKind = .graphql
        default:
            break
        }
    }

    static func isFileType(_ mediaType: String) -> Bool {
        let type = mediaType.lowercased()
        return type.hasPrefix("image/") || type.hasPrefix("audio/") || type.hasPrefix("video/")
            || ["application/octet-stream", "application/pdf", "application/zip"].contains(type)
    }

    /// Required params that are on and still empty. Send is blocked while this is not empty.
    var missingRequired: [DraftParam] {
        params.filter { ($0.required || $0.location == .path) && $0.enabled && $0.value.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// Builds the draft for an operation. `root` is the spec document, read for the values the
    /// spec itself gives (`example`, `default`, `enum`, `x-example`).
    init(operationID: String, operation: APIOperation, generator: ExampleGenerator, root: JSONNode, templates: [BodyTemplate] = []) {
        self.operationID = operationID
        self.method = operation.method.rawValue
        self.pathTemplate = operation.path
        let locationOrder: [ParameterLocation] = [.path, .query, .header, .cookie]
        self.params = operation.parameters
            .sorted { (locationOrder.firstIndex(of: $0.location) ?? 9) < (locationOrder.firstIndex(of: $1.location) ?? 9) }
            .map { parameter in
                let isArray = parameter.schema?.types.contains("array") ?? false
                // Spec examples are placeholders (round 8): only a `const` (the one allowed value) is a value.
                let example = Self.prefill(parameter, generator: generator, root: root) ?? ""
                let constant = Self.constant(parameter, root: root)
                var param = DraftParam(
                    name: parameter.name,
                    location: parameter.location,
                    value: constant ?? "",
                    enabled: parameter.required || parameter.location == .path,
                    required: parameter.required,
                    typeText: Self.typeText(parameter.schema),
                    isArray: isArray,
                    description: parameter.description)
                param.example = constant == nil ? example : ""
                return param
            }

        let content = operation.requestBody?.content ?? []
        let media = content.first(where: { MediaTypeInfo.isJSON($0.mediaType) }) ?? content.first
        self.bodyMediaType = media?.mediaType
        self.bodyMediaTypes = content.map(\.mediaType)
        // worker-1's templates: one per media type, the first is the default, the rest alternatives.
        self.templates = templates
        let textTemplate = templates.first { $0.kind == .json || $0.kind == .text }
        if let textTemplate, let example = generator.requestBodyExample(for: operation, mediaType: textTemplate.mediaType) {
            self.body = textTemplate.kind == .json ? PrettyJSON(example).text : Self.text(of: example)
        } else {
            self.body = textTemplate?.example ?? ""
        }
        if let rows = templates.first(where: { $0.kind == .multipart }) ?? templates.first(where: { $0.kind == .form }) {
            self.parts = Self.rows(rows)
        } else {
            self.parts = []
        }
        if let file = templates.first(where: { $0.kind == .file }) {
            self.fileAllowedTypes = file.allowedContentTypes
            if case let .file(_, contentType) = file.body() { self.fileContentType = contentType ?? "" }
        }
        self.bodyKind = templates.first.map { Self.kind(of: $0) } ?? .none
        let success = operation.responses.first { $0.status.hasPrefix("2") } ?? operation.responses.first
        self.accept = success?.content.first(where: { MediaTypeInfo.isJSON($0.mediaType) })?.mediaType
            ?? success?.content.first?.mediaType
            ?? "application/json"
    }

    /// Builds a draft from a request loaded from a YAML collection on disk.
    init(operationID: String, diskRequest: SpeclyCore.Request) {
        self.operationID = operationID
        self.method = diskRequest.method.lowercased()
        self.diskURLTemplate = diskRequest.url
        self.isDiskRequest = true
        self.bodyMediaTypes = []
        self.templates = []
        self.accept = "application/json"

        // Convert double-brace `{{var}}` segments inside the display path into single-brace `{var}`
        // path params prefilled with `{{var}}`, so `URLChips` renders them cleanly without splitting `{{`.
        var display = DiskCollectionStore.displayPath(for: diskRequest.url)
        var pathParams: [DraftParam] = []
        var seenPathNames = Set<String>()

        var out = ""
        var rest = Substring(display)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            let afterOpen = rest.index(after: open)
            if afterOpen < rest.endIndex, rest[afterOpen] == "{",
               let close = rest[rest.index(after: afterOpen)...].range(of: "}}") {
                let name = rest[rest.index(after: afterOpen)..<close.lowerBound].trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    out += "{\(name)}"
                    if seenPathNames.insert(name).inserted {
                        pathParams.append(.user(name, "{{\(name)}}", enabled: true, location: .path))
                    }
                } else {
                    out += rest[open..<close.upperBound]
                }
                rest = rest[close.upperBound...]
            } else if let close = rest[afterOpen...].firstIndex(of: "}") {
                let name = String(rest[afterOpen..<close])
                out += rest[open...close]
                if !name.isEmpty, seenPathNames.insert(name).inserted {
                    pathParams.append(DraftParam(name: name, location: .path, value: "", enabled: true, required: true,
                                                 typeText: "", isArray: false, description: nil, fromSpec: false))
                }
                rest = rest[rest.index(after: close)...]
            } else {
                out += rest[open...]
                rest = ""
            }
        }
        out += rest
        display = out
        self.pathTemplate = display

        let queryParams = diskRequest.query.map { DraftParam.user($0.name, $0.value, enabled: $0.enabled, location: .query) }
        let headerParams = diskRequest.headers.map { DraftParam.user($0.name, $0.value, enabled: $0.enabled, location: .header) }
        self.params = pathParams + queryParams + headerParams

        switch diskRequest.body {
        case .none:
            self.bodyKind = .none
            self.body = ""
            self.bodyMediaType = "application/json"
            self.parts = []
        case let .json(text):
            self.bodyKind = .text
            self.body = text
            self.bodyMediaType = "application/json"
            self.parts = []
        case let .raw(content, contentType):
            self.bodyKind = .text
            self.body = content
            self.bodyMediaType = contentType ?? "text/plain"
            self.parts = []
        case let .formURLEncoded(fields):
            self.bodyKind = .form
            self.body = ""
            self.bodyMediaType = "application/x-www-form-urlencoded"
            self.parts = fields.map { DraftPart(name: $0.name, isFile: false, value: $0.value, enabled: $0.enabled) }
        case let .multipart(parts):
            self.bodyKind = .multipart
            self.body = ""
            self.bodyMediaType = "multipart/form-data"
            self.parts = parts.map(DraftPart.init)
        case let .file(path, contentType):
            self.bodyKind = .file
            self.body = ""
            self.bodyMediaType = contentType ?? "application/octet-stream"
            self.parts = []
            self.filePath = path
            self.fileContentType = contentType ?? ""
        case let .graphql(query, variables, operationName):
            self.bodyKind = .graphql
            self.body = ""
            self.bodyMediaType = "application/json"
            self.parts = []
            self.graphqlQuery = query
            self.graphqlVariables = variables ?? ""
            self.graphqlOperationName = operationName
        }
    }

    /// A starting value for a parameter. Only values the spec itself gives are used for strings
    /// (`example`, `examples`, `x-example`, `default`, `enum`, `const`); a generated `"string"`
    /// would be sent as-is (`/invite/string`), so strings without one stay empty and required.
    /// Booleans, numbers and enum arrays fall back to the example generator's sensible default.
    /// The parameter's `const`, when the spec fixes its value.
    static func constant(_ parameter: APIParameter, root: JSONNode) -> String? {
        let parameterNode = LiveAPI.node(at: parameter.pointer, in: root)
        let schemaNode = parameter.schema?.pointer.flatMap { LiveAPI.node(at: $0, in: root) } ?? parameterNode?["schema"]
        guard let value = schemaNode?["const"], value != .null else { return nil }
        return text(of: value)
    }

    static func prefill(_ parameter: APIParameter, generator: ExampleGenerator, root: JSONNode) -> String? {
        let parameterNode = LiveAPI.node(at: parameter.pointer, in: root)
        let schemaNode = parameter.schema?.pointer.flatMap { LiveAPI.node(at: $0, in: root) } ?? parameterNode?["schema"]
        let candidates: [JSONNode?] = [
            parameterNode?["example"],
            parameterNode?["examples"]?.objectValue?.members.first?.value["value"],
            parameterNode?["x-example"],
            schemaNode?["example"],
            schemaNode?["examples"]?.arrayValue?.first,
            schemaNode?["default"],
            parameterNode?["default"],
            schemaNode?["const"],
            schemaNode?["enum"]?.arrayValue?.first,
            parameterNode?["enum"]?.arrayValue?.first,
            schemaNode?["items"]?["enum"]?.arrayValue?.first,
            parameterNode?["items"]?["enum"]?.arrayValue?.first,
        ]
        if let value = candidates.compactMap({ $0 }).first(where: { $0 != .null }) {
            return text(of: value)
        }
        let types = parameter.schema?.types ?? []
        if types.contains("boolean") || types.contains("integer") || types.contains("number") {
            return parameter.schema?.pointer
                .flatMap { generator.example(schemaAt: $0, purpose: .request) }
                .map(text(of:))
        }
        return nil
    }

    /// Text for a parameter value: arrays as comma lists, objects as compact JSON.
    static func text(of node: JSONNode) -> String {
        switch node {
        case let .string(value): value
        case let .array(items): items.map(text(of:)).joined(separator: ",")
        case .object: PrettyJSON.compact(node)
        default: PrettyJSON.compact(node)
        }
    }

    static func typeText(_ schema: SchemaInfo?) -> String {
        guard let schema else { return "" }
        var parts = schema.types.filter { $0 != "null" }
        if let format = schema.format { parts.append(format) }
        if schema.enumValues != nil { parts.append("enum") }
        return parts.joined(separator: " · ")
    }

    // MARK: Building the request

    /// The request to send against `baseURL`. Path params are substituted and percent-encoded,
    /// enabled query params appended (arrays repeat the key, as Swagger `multi` and OpenAPI
    /// `form` + `explode` do).
    func resolved(baseURL: String) -> ResolvedRequest {
        var url: String
        if let overrideBase = urlOverride, !overrideBase.isEmpty {
            let items = params
                .filter { $0.location == .query && $0.enabled && !$0.name.isEmpty }
                .map { QueryItem(name: $0.name, value: $0.value, enabled: true, rawName: $0.rawName, rawValue: $0.rawValue) }
            url = URLQuery.join(URLParts(base: overrideBase, items: items, fragment: nil))
        } else if let diskURL = diskURLTemplate {
            var path = diskURL
            for param in params where param.location == .path {
                let doubleToken = "{{\(param.name)}}"
                if path.contains(doubleToken) {
                    if param.value != doubleToken {
                        path = path.replacingOccurrences(of: doubleToken, with: Self.encodePathValue(param.value))
                    }
                } else {
                    path = path.replacingOccurrences(of: "{\(param.name)}", with: Self.encodePathValue(param.value))
                }
            }
            if path.contains("://") || path.hasPrefix("{{") {
                url = path
            } else if baseURL.contains("://") {
                var base = baseURL
                while base.hasSuffix("/") { base.removeLast() }
                url = base + (path.hasPrefix("/") ? path : "/" + path)
            } else if path.hasPrefix("/") {
                url = "{{baseUrl}}" + path
            } else {
                url = path
            }

            let structured = params
                .filter { $0.location == .query && $0.enabled && !$0.name.isEmpty }
                .map { QueryItem(name: $0.name, value: $0.value, enabled: true, rawName: $0.rawName, rawValue: $0.rawValue) }
            if !structured.isEmpty {
                let existing = URLQuery.split(url)
                url = URLQuery.join(URLParts(base: existing.base, items: existing.items + structured, fragment: existing.fragment))
            }
        } else {
            var path = pathTemplate
            for param in params where param.location == .path {
                path = path.replacingOccurrences(of: "{\(param.name)}", with: Self.encodePathValue(param.value))
            }
            var base = baseURL
            while base.hasSuffix("/") { base.removeLast() }
            url = base + path

            // Query rows in table order (user rows too); spec arrays repeat the key (form, explode).
            var items: [QueryItem] = []
            for param in params where param.location == .query && param.enabled && !param.name.isEmpty {
                if param.isArray {
                    for value in param.value.split(separator: ",").map({ String($0).trimmingCharacters(in: .whitespaces) }) {
                        items.append(QueryItem(name: param.name, value: value))
                    }
                } else {
                    items.append(QueryItem(name: param.name, value: param.value, enabled: true, rawName: param.rawName, rawValue: param.rawValue))
                }
            }
            url = URLQuery.join(URLParts(base: url, items: items, fragment: nil))
        }

        // Accept from the spec unless the user turned it off or wrote their own.
        let userHeaders = params.filter { $0.location == .header && $0.enabled && !$0.name.isEmpty }
        var headers: [HTTPHeader] = []
        if !disabledAutoHeaders.contains("accept"), !userHeaders.contains(where: { $0.name.lowercased() == "accept" }) {
            headers.append(HTTPHeader("Accept", accept))
        }
        for param in userHeaders where !param.value.isEmpty || !param.fromSpec {
            headers.append(HTTPHeader(param.name, param.value))
        }
        return ResolvedRequest(method: method.uppercased(), url: url, headers: headers, body: resolvedBody(readingBase64: true))
    }

    /// The body to send. `readingBase64` reads files of base64 parts into text (sending); the
    /// spec checks leave them as files.
    func resolvedBody(readingBase64: Bool) -> Body {
        var body = Body.none
        switch bodyKind {
        case .none:
            break
        case .text:
            if !self.body.isEmpty {
                body = MediaTypeInfo.isJSON(textMediaType) ? .json(self.body) : .raw(content: self.body, contentType: textMediaType)
            }
        case .multipart:
            body = .multipart(parts.map { readingBase64 ? $0.sendPart : $0.part })
        case .form:
            body = .formURLEncoded(parts.map { SpeclyCore.Parameter(name: $0.name, value: $0.value, enabled: $0.enabled) })
        case .file:
            body = .file(path: filePath,
                         contentType: fileContentType.isEmpty ? UploadBridge.guessContentType(path: filePath) : fileContentType)
        case .graphql:
            let vars = graphqlVariables.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : graphqlVariables
            let op = graphqlOperationName?.trimmingCharacters(in: .whitespacesAndNewlines)
            body = .graphql(query: graphqlQuery, variables: vars, operationName: op?.isEmpty == true ? nil : op)
        }
        return body
    }

    /// Percent-encodes a path value except its `{{variables}}`, which stay as typed so the URL can still
    /// be resolved (send resolves path values before this, so a resolved value is encoded too).
    static func encodePathValue(_ value: String) -> String {
        var out = ""
        var rest = Substring(value)
        while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
            out += String(rest[..<open.lowerBound]).addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) ?? ""
            out += rest[open.lowerBound..<close.upperBound]
            rest = rest[close.upperBound...]
        }
        return out + (String(rest).addingPercentEncoding(withAllowedCharacters: pathSegmentAllowed) ?? String(rest))
    }

    /// This draft with `{{variables}}` in path values resolved (send).
    func resolvingPathValues(_ resolve: (String) throws -> String) rethrows -> RequestDraft {
        var copy = self
        for index in copy.params.indices where copy.params[index].location == .path && copy.params[index].value.contains("{{") {
            copy.params[index].value = try resolve(copy.params[index].value)
        }
        return copy
    }

    private static let pathSegmentAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "/?#")
        return set
    }()
}
