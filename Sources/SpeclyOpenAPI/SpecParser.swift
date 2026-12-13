import Foundation
import SpeclyCore

/// Why a document could not be read as a spec at all.
public struct SpecParseError: Error, Sendable, Equatable, CustomStringConvertible {
    public enum Code: String, Sendable, Codable, Equatable {
        /// Not JSON or YAML.
        case unreadable
        /// JSON or YAML, but without `openapi: 3.x` or `swagger: "2.0"` at the top.
        case notASpec
        /// `openapi` or `swagger` names a version this parser does not know (for example `1.2`).
        case unsupportedVersion
    }

    public let code: Code
    public let message: String
    public var description: String { message }
}

/// Reads OpenAPI 3.1, OpenAPI 3.0 and Swagger 2.0 documents (JSON or YAML) into one ``APISpec``.
///
/// Local `$ref`s are followed (nested, `~0`/`~1` escaped and percent-encoded pointers). External
/// `$ref`s and dangling ones are reported in ``APISpec/issues`` and the referring item is skipped;
/// parsing does not fail because of them.
public enum SpecParser {
    /// Parses JSON or YAML bytes.
    public static func parse(_ data: Data) throws(SpecParseError) -> ParsedSpec {
        let root: JSONNode
        do {
            root = try JSONNode.parseDocument(data)
        } catch {
            throw SpecParseError(code: .unreadable, message: error.message)
        }
        return try parse(document: root)
    }

    /// Parses an already-read document.
    public static func parse(document root: JSONNode) throws(SpecParseError) -> ParsedSpec {
        guard let top = root.objectValue else {
            throw SpecParseError(code: .notASpec, message: "The document is not an object")
        }
        let format: SpecFormat
        let declared: String
        if let version = scalarText(top["openapi"]) {
            declared = version
            if version.hasPrefix("3.0") {
                format = .openapi30
            } else if version.hasPrefix("3.") {
                // 3.1 and later 3.x minors use JSON Schema 2020-12.
                format = .openapi31
            } else {
                throw SpecParseError(code: .unsupportedVersion, message: "OpenAPI \(version) is not supported")
            }
        } else if let version = scalarText(top["swagger"]) {
            declared = version
            guard version == "2.0" || version == "2" else {
                throw SpecParseError(code: .unsupportedVersion, message: "Swagger \(version) is not supported")
            }
            format = .swagger20
        } else {
            throw SpecParseError(code: .notASpec, message: "No `openapi` or `swagger` field at the top level")
        }
        guard top["paths"]?.objectValue != nil || top["components"] != nil || top["webhooks"] != nil
            || top["definitions"] != nil
        else {
            throw SpecParseError(code: .notASpec, message: "The document has no `paths`, `components` or `webhooks`")
        }
        let reader = SpecReader(root: root, format: format)
        return ParsedSpec(spec: reader.read(declaredVersion: declared), document: SpecDocument(format: format, root: root))
    }

    /// `openapi: 3.0` in YAML reads as a number; accept that too.
    static func scalarText(_ node: JSONNode?) -> String? {
        switch node {
        case .string(let text): text
        case .int(let value): "\(value).0"
        case .double(let value): "\(value)"
        default: nil
        }
    }
}

/// One parse run. Not shared across threads.
final class SpecReader {
    let root: JSONNode
    let format: SpecFormat
    private var issues: [SpecIssue] = []
    private var issueKeys: Set<String> = []

    init(root: JSONNode, format: SpecFormat) {
        self.root = root
        self.format = format
    }

    func read(declaredVersion: String) -> APISpec {
        scanRefs(root, tokens: [])
        let info = root["info"]
        var spec = APISpec(
            format: format,
            declaredVersion: declaredVersion,
            title: info?["title"]?.stringValue ?? "",
            version: SpecParser.scalarText(info?["version"]) ?? "",
            description: info?["description"]?.stringValue
        )
        spec.servers = format == .swagger20 ? swaggerServers() : servers(root["servers"])
        spec.tags = (root["tags"]?.arrayValue ?? []).compactMap { tag in
            tag["name"]?.stringValue.map { TagInfo(name: $0, description: tag["description"]?.stringValue) }
        }
        spec.operations = operations()
        spec.schemas = namedSchemas()
        spec.securitySchemes = securitySchemes()
        spec.security = securityRequirements(root["security"]) ?? []
        spec.issues = issues
        return spec
    }

    // MARK: Issues and refs

    private func report(_ code: SpecIssue.Code, at tokens: [String], ref: String? = nil, _ message: String) {
        let pointer = Pointer.fragment(tokens)
        guard issueKeys.insert("\(code.rawValue)|\(pointer)").inserted else { return }
        issues.append(SpecIssue(code: code, pointer: pointer, ref: ref, message: message))
    }

    /// Walks the whole document once and reports every external or dangling `$ref`.
    private func scanRefs(_ node: JSONNode, tokens: [String]) {
        var path = tokens
        scanRefs(node, path: &path)
    }

    private func scanRefs(_ node: JSONNode, path: inout [String]) {
        switch node {
        case .object(let object):
            if let ref = object["$ref"]?.stringValue {
                if !ref.hasPrefix("#") {
                    report(.externalRef, at: path, ref: ref, "External $ref is not supported yet: \(ref)")
                } else if Pointer.tokens(ref).flatMap({ root.value(at: $0) }) == nil {
                    report(.unresolvedRef, at: path, ref: ref, "$ref target does not exist: \(ref)")
                }
            }
            for (key, value) in object {
                switch value {
                case .object, .array:
                    path.append(key)
                    scanRefs(value, path: &path)
                    path.removeLast()
                default: continue
                }
            }
        case .array(let items):
            for (index, item) in items.enumerated() {
                switch item {
                case .object, .array:
                    path.append(String(index))
                    scanRefs(item, path: &path)
                    path.removeLast()
                default: continue
                }
            }
        default:
            break
        }
    }

    /// Follows `$ref` chains. Returns the target and where it lives, or `nil` for external, dangling or looping refs.
    func resolve(_ node: JSONNode, at tokens: [String]) -> (node: JSONNode, tokens: [String])? {
        var current = node
        var currentTokens = tokens
        var seen: Set<String> = []
        while let ref = current["$ref"]?.stringValue {
            guard ref.hasPrefix("#"), let target = Pointer.tokens(ref) else { return nil }
            guard seen.insert(Pointer.fragment(target)).inserted else {
                report(.refCycle, at: tokens, ref: ref, "$ref chain loops: \(ref)")
                return nil
            }
            guard let value = root.value(at: target) else { return nil }
            current = value
            currentTokens = target
        }
        return (current, currentTokens)
    }

    /// Resolves the value at a path in the document.
    private func resolved(at tokens: [String]) -> (node: JSONNode, tokens: [String])? {
        guard let node = root.value(at: tokens) else { return nil }
        return resolve(node, at: tokens)
    }

    // MARK: Servers

    private func servers(_ node: JSONNode?) -> [Server] {
        (node?.arrayValue ?? []).compactMap { server in
            guard let url = server["url"]?.stringValue else { return nil }
            let variables = (server["variables"]?.objectValue ?? JSONObject()).map { name, variable in
                ServerVariable(
                    name: name,
                    defaultValue: SpecParser.scalarText(variable["default"]) ?? "",
                    enumValues: variable["enum"]?.arrayValue?.compactMap { SpecParser.scalarText($0) },
                    description: variable["description"]?.stringValue
                )
            }
            return Server(url: url, description: server["description"]?.stringValue, variables: variables)
        }
    }

    private func swaggerServers() -> [Server] {
        let basePath = root["basePath"]?.stringValue ?? ""
        guard let host = root["host"]?.stringValue else {
            return [Server(url: basePath.isEmpty ? "/" : basePath)]
        }
        let schemes = root["schemes"]?.arrayValue?.compactMap(\.stringValue) ?? ["https"]
        return schemes.map { Server(url: "\($0)://\(host)\(basePath)") }
    }

    // MARK: Operations

    private func operations() -> [APIOperation] {
        guard let paths = root["paths"]?.objectValue else { return [] }
        var result: [APIOperation] = []
        for (path, rawItem) in paths where path.hasPrefix("/") {
            let itemTokens = ["paths", path]
            guard let (item, resolvedItemTokens) = resolve(rawItem, at: itemTokens), let itemObject = item.objectValue
            else { continue }
            let shared = parameterList(item["parameters"], at: resolvedItemTokens + ["parameters"])
            for (key, rawOperation) in itemObject {
                guard let method = HTTPMethod(rawValue: key.lowercased()), rawOperation.objectValue != nil else { continue }
                let opTokens = resolvedItemTokens + [key]
                result.append(operation(method: method, path: path, node: rawOperation, tokens: opTokens, shared: shared))
            }
        }
        return result
    }

    private struct RawParameter {
        var node: JSONNode
        var tokens: [String]
        var name: String
        var location: String
    }

    /// Parameters of one list with `$ref`s followed.
    private func parameterList(_ node: JSONNode?, at tokens: [String]) -> [RawParameter] {
        (node?.arrayValue ?? []).enumerated().compactMap { index, raw in
            let rawTokens = tokens + [String(index)]
            guard let (param, paramTokens) = resolve(raw, at: rawTokens),
                let name = param["name"]?.stringValue, let location = param["in"]?.stringValue
            else {
                if raw["$ref"] == nil { report(.invalidValue, at: rawTokens, "Parameter without `name` or `in` skipped") }
                return nil
            }
            return RawParameter(node: param, tokens: paramTokens, name: name, location: location)
        }
    }

    private func operation(method: HTTPMethod, path: String, node: JSONNode, tokens: [String], shared: [RawParameter])
        -> APIOperation
    {
        var merged = shared
        for own in parameterList(node["parameters"], at: tokens + ["parameters"]) {
            if let index = merged.firstIndex(where: { $0.name == own.name && $0.location == own.location }) {
                merged[index] = own
            } else {
                merged.append(own)
            }
        }
        var op = APIOperation(
            method: method,
            path: path,
            operationId: node["operationId"]?.stringValue,
            summary: node["summary"]?.stringValue,
            description: node["description"]?.stringValue,
            tags: node["tags"]?.arrayValue?.compactMap(\.stringValue) ?? [],
            deprecated: node["deprecated"]?.boolValue ?? false,
            security: securityRequirements(node["security"]),
            pointer: Pointer.fragment(tokens)
        )
        if format == .swagger20 {
            swaggerParameters(merged, operation: node, into: &op)
            op.responses = swaggerResponses(node, tokens: tokens)
        } else {
            op.parameters = merged.compactMap(parameter)
            if let body = node["requestBody"] {
                op.requestBody = requestBody(body, at: tokens + ["requestBody"])
            }
            op.responses = responses(node["responses"], at: tokens + ["responses"])
        }
        return op
    }

    private func parameter(_ raw: RawParameter) -> APIParameter? {
        guard let location = ParameterLocation(rawValue: raw.location) else {
            report(.invalidValue, at: raw.tokens, "Unknown parameter location `\(raw.location)` skipped")
            return nil
        }
        var schema: SchemaInfo?
        if raw.node["schema"] != nil {
            schema = schemaInfo(at: raw.tokens + ["schema"])
        } else if let content = raw.node["content"]?.objectValue, let first = content.keys.first,
            content[first]?["schema"] != nil
        {
            schema = schemaInfo(at: raw.tokens + ["content", first, "schema"])
        }
        return APIParameter(
            name: raw.name,
            location: location,
            required: location == .path ? true : (raw.node["required"]?.boolValue ?? false),
            description: raw.node["description"]?.stringValue,
            deprecated: raw.node["deprecated"]?.boolValue ?? false,
            schema: schema,
            pointer: Pointer.fragment(raw.tokens)
        )
    }

    private func requestBody(_ node: JSONNode, at tokens: [String]) -> RequestBody? {
        guard let (body, bodyTokens) = resolve(node, at: tokens) else { return nil }
        return RequestBody(
            required: body["required"]?.boolValue ?? false,
            description: body["description"]?.stringValue,
            content: content(body["content"], at: bodyTokens + ["content"])
        )
    }

    private func content(_ node: JSONNode?, at tokens: [String]) -> [MediaTypeInfo] {
        (node?.objectValue ?? JSONObject()).map { mediaType, entry in
            MediaTypeInfo(
                mediaType: mediaType,
                schema: entry["schema"] == nil ? nil : schemaInfo(at: tokens + [mediaType, "schema"])
            )
        }
    }

    private func responses(_ node: JSONNode?, at tokens: [String]) -> [Response] {
        (node?.objectValue ?? JSONObject()).compactMap { status, raw in
            guard !status.hasPrefix("x-") else { return nil }
            guard let (response, responseTokens) = resolve(raw, at: tokens + [status]) else { return nil }
            return Response(
                status: status,
                description: response["description"]?.stringValue,
                content: content(response["content"], at: responseTokens + ["content"]),
                headers: response["headers"]?.objectValue?.keys ?? []
            )
        }
    }

    // MARK: Swagger 2.0

    private func mediaTypes(_ key: String, operation: JSONNode) -> [String] {
        let list = operation[key]?.arrayValue ?? root[key]?.arrayValue ?? []
        let names = list.compactMap(\.stringValue)
        return names.isEmpty ? ["application/json"] : names
    }

    private func swaggerParameters(_ raw: [RawParameter], operation node: JSONNode, into op: inout APIOperation) {
        var formFields: [RawParameter] = []
        for param in raw {
            switch param.location {
            case "body":
                let content = mediaTypes("consumes", operation: node).map {
                    MediaTypeInfo(mediaType: $0, schema: schemaInfo(at: param.tokens + ["schema"]))
                }
                op.requestBody = RequestBody(
                    required: param.node["required"]?.boolValue ?? false,
                    description: param.node["description"]?.stringValue,
                    content: content
                )
            case "formData":
                formFields.append(param)
            default:
                guard let location = ParameterLocation(rawValue: param.location) else {
                    report(.invalidValue, at: param.tokens, "Unknown parameter location `\(param.location)` skipped")
                    continue
                }
                op.parameters.append(
                    APIParameter(
                        name: param.name,
                        location: location,
                        required: location == .path ? true : (param.node["required"]?.boolValue ?? false),
                        description: param.node["description"]?.stringValue,
                        schema: schemaInfo(at: param.tokens),
                        pointer: Pointer.fragment(param.tokens)
                    ))
            }
        }
        guard !formFields.isEmpty, op.requestBody == nil else { return }
        let hasFile = formFields.contains { $0.node["type"]?.stringValue == "file" }
        var consumes = mediaTypes("consumes", operation: node).filter {
            $0.hasPrefix("multipart/form-data") || $0.hasPrefix("application/x-www-form-urlencoded")
        }
        if consumes.isEmpty { consumes = [hasFile ? "multipart/form-data" : "application/x-www-form-urlencoded"] }
        op.requestBody = RequestBody(
            required: formFields.contains { $0.node["required"]?.boolValue == true },
            content: consumes.map { MediaTypeInfo(mediaType: $0, schema: SchemaInfo(pointer: nil, types: ["object"])) }
        )
    }

    private func swaggerResponses(_ node: JSONNode, tokens: [String]) -> [Response] {
        let produces = mediaTypes("produces", operation: node)
        return (node["responses"]?.objectValue ?? JSONObject()).compactMap { status, raw in
            guard !status.hasPrefix("x-") else { return nil }
            guard let (response, responseTokens) = resolve(raw, at: tokens + ["responses", status]) else { return nil }
            let content: [MediaTypeInfo]
            if response["schema"] != nil {
                let schema = schemaInfo(at: responseTokens + ["schema"])
                content = produces.map { MediaTypeInfo(mediaType: $0, schema: schema) }
            } else {
                content = []
            }
            return Response(
                status: status,
                description: response["description"]?.stringValue,
                content: content,
                headers: response["headers"]?.objectValue?.keys ?? []
            )
        }
    }

    // MARK: Schemas

    /// Facts about the schema at `tokens`, following its top-level `$ref` chain.
    func schemaInfo(at tokens: [String]) -> SchemaInfo {
        var info = SchemaInfo(pointer: Pointer.fragment(tokens))
        guard let node = root.value(at: tokens) else { return info }
        if let ref = node["$ref"]?.stringValue { info.ref = ref }
        guard let (schema, _) = resolve(node, at: tokens) else { return info }
        switch schema["type"] {
        case .string(let type): info.types = [type]
        case .array(let types): info.types = types.compactMap(\.stringValue)
        default: break
        }
        let nullable = schema["nullable"]?.boolValue == true || schema["x-nullable"]?.boolValue == true
        if format != .openapi31, nullable, !info.types.isEmpty, !info.types.contains("null") {
            info.types.append("null")
        }
        info.format = schema["format"]?.stringValue
        info.enumValues = schema["enum"]?.arrayValue
        return info
    }

    private func namedSchemas() -> [NamedSchema] {
        let base = format == .swagger20 ? ["definitions"] : ["components", "schemas"]
        guard let object = root.value(at: base)?.objectValue else { return [] }
        return object.keys.map { NamedSchema(name: $0, pointer: Pointer.fragment(base + [$0])) }
    }

    // MARK: Security

    private func securitySchemes() -> [SecurityScheme] {
        let base = format == .swagger20 ? ["securityDefinitions"] : ["components", "securitySchemes"]
        guard let object = root.value(at: base)?.objectValue else { return [] }
        return object.keys.compactMap { key in
            guard let (node, _) = resolved(at: base + [key]), let type = node["type"]?.stringValue else { return nil }
            var scheme = SecurityScheme(
                key: key,
                type: type,
                scheme: node["scheme"]?.stringValue?.lowercased(),
                bearerFormat: node["bearerFormat"]?.stringValue,
                name: node["name"]?.stringValue,
                location: node["in"]?.stringValue,
                openIdConnectUrl: node["openIdConnectUrl"]?.stringValue,
                description: node["description"]?.stringValue
            )
            if format == .swagger20 {
                if type == "basic" {
                    scheme.type = "http"
                    scheme.scheme = "basic"
                } else if type == "oauth2" {
                    let names = ["implicit": "implicit", "password": "password", "application": "clientCredentials",
                                 "accessCode": "authorizationCode"]
                    let flow = node["flow"]?.stringValue ?? ""
                    scheme.flows = [
                        OAuthFlow(
                            type: names[flow] ?? flow,
                            authorizationUrl: node["authorizationUrl"]?.stringValue,
                            tokenUrl: node["tokenUrl"]?.stringValue,
                            scopes: node["scopes"]?.objectValue?.keys ?? []
                        )
                    ]
                }
            } else {
                scheme.flows = (node["flows"]?.objectValue ?? JSONObject()).map { name, flow in
                    OAuthFlow(
                        type: name,
                        authorizationUrl: flow["authorizationUrl"]?.stringValue,
                        tokenUrl: flow["tokenUrl"]?.stringValue,
                        refreshUrl: flow["refreshUrl"]?.stringValue,
                        scopes: flow["scopes"]?.objectValue?.keys ?? []
                    )
                }
            }
            return scheme
        }
    }

    private func securityRequirements(_ node: JSONNode?) -> [SecurityRequirement]? {
        guard let list = node?.arrayValue else { return nil }
        return list.map { entry in
            SecurityRequirement(
                schemes: (entry.objectValue ?? JSONObject()).map { key, scopes in
                    SecurityRequirement.SchemeUse(key: key, scopes: scopes.arrayValue?.compactMap(\.stringValue) ?? [])
                })
        }
    }
}
