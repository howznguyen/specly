import Foundation
import SpeclyCore

// One internal model for OpenAPI 3.1, OpenAPI 3.0 and Swagger 2.0.
//
// Every type is `Codable`, `Sendable` and `Equatable` so it can cross a process boundary
// (ARCHITECTURE.md rule 4). Schemas are not copied into the model: a ``SchemaInfo`` points into
// the ``SpecDocument`` and carries the facts a UI needs at a glance (type, format, enum).

/// Which spec family a document belongs to.
public enum SpecFormat: String, Sendable, Codable, Equatable {
    case openapi31 = "openapi-3.1"
    case openapi30 = "openapi-3.0"
    case swagger20 = "swagger-2.0"
}

/// A parsed spec: the model plus the source document it points into.
public struct ParsedSpec: Sendable, Equatable {
    /// The normalised model.
    public var spec: APISpec
    /// The source document (as read, with `$ref`s intact). ``SchemaInfo/pointer`` values point into it.
    public var document: SpecDocument

    public init(spec: APISpec, document: SpecDocument) {
        self.spec = spec
        self.document = document
    }
}

/// The source document of a spec.
public struct SpecDocument: Sendable, Equatable {
    /// The spec family, which decides how schemas are read (3.0 and 2.0 need conversion to JSON Schema 2020-12).
    public var format: SpecFormat
    /// The whole document.
    public var root: JSONNode

    public init(format: SpecFormat, root: JSONNode) {
        self.format = format
        self.root = root
    }
}

/// The normalised API description.
public struct APISpec: Sendable, Codable, Equatable {
    public var format: SpecFormat
    /// The version string as written (`3.0.3`, `3.1.0`, `2.0`).
    public var declaredVersion: String
    public var title: String
    /// `info.version`.
    public var version: String
    public var description: String?
    public var servers: [Server]
    public var tags: [TagInfo]
    public var operations: [APIOperation]
    /// Named schemas (`components/schemas` or Swagger `definitions`), in document order.
    public var schemas: [NamedSchema]
    public var securitySchemes: [SecurityScheme]
    /// Top-level security requirements. Each entry is one alternative; an empty entry means "no auth".
    public var security: [SecurityRequirement]
    /// Things that were skipped or could not be resolved. Parsing never fails because of these.
    public var issues: [SpecIssue]

    public init(
        format: SpecFormat, declaredVersion: String, title: String, version: String, description: String? = nil,
        servers: [Server] = [], tags: [TagInfo] = [], operations: [APIOperation] = [], schemas: [NamedSchema] = [],
        securitySchemes: [SecurityScheme] = [], security: [SecurityRequirement] = [], issues: [SpecIssue] = []
    ) {
        self.format = format
        self.declaredVersion = declaredVersion
        self.title = title
        self.version = version
        self.description = description
        self.servers = servers
        self.tags = tags
        self.operations = operations
        self.schemas = schemas
        self.securitySchemes = securitySchemes
        self.security = security
        self.issues = issues
    }

    /// The operation with this method and path template, if any.
    public func operation(method: HTTPMethod, path: String) -> APIOperation? {
        operations.first { $0.method == method && $0.path == path }
    }
}

/// A server URL. Swagger 2.0 `schemes` + `host` + `basePath` become one server per scheme.
public struct Server: Sendable, Codable, Equatable {
    public var url: String
    public var description: String?
    public var variables: [ServerVariable]

    public init(url: String, description: String? = nil, variables: [ServerVariable] = []) {
        self.url = url
        self.description = description
        self.variables = variables
    }
}

/// A `{name}` placeholder in a server URL.
public struct ServerVariable: Sendable, Codable, Equatable {
    public var name: String
    public var defaultValue: String
    public var enumValues: [String]?
    public var description: String?

    public init(name: String, defaultValue: String, enumValues: [String]? = nil, description: String? = nil) {
        self.name = name
        self.defaultValue = defaultValue
        self.enumValues = enumValues
        self.description = description
    }
}

/// A tag declared at the top level.
public struct TagInfo: Sendable, Codable, Equatable {
    public var name: String
    public var description: String?

    public init(name: String, description: String? = nil) {
        self.name = name
        self.description = description
    }
}

/// One operation (method + path).
public struct APIOperation: Sendable, Codable, Equatable {
    public var method: HTTPMethod
    /// The path template as written (`/users/{id}`).
    public var path: String
    public var operationId: String?
    public var summary: String?
    public var description: String?
    public var tags: [String]
    public var deprecated: Bool
    /// Path-level and operation-level parameters merged (operation wins), `$ref`s resolved.
    /// Swagger 2.0 `body` and `formData` parameters are moved into ``requestBody``.
    public var parameters: [APIParameter]
    public var requestBody: RequestBody?
    /// Responses in document order. `status` is `200`, `2XX` or `default`.
    public var responses: [Response]
    /// Operation-level security, or `nil` to inherit the top level.
    public var security: [SecurityRequirement]?
    /// Where the operation lives in the document (`#/paths/~1users/get`).
    public var pointer: String

    public init(
        method: HTTPMethod, path: String, operationId: String? = nil, summary: String? = nil,
        description: String? = nil, tags: [String] = [], deprecated: Bool = false, parameters: [APIParameter] = [],
        requestBody: RequestBody? = nil, responses: [Response] = [], security: [SecurityRequirement]? = nil,
        pointer: String
    ) {
        self.method = method
        self.path = path
        self.operationId = operationId
        self.summary = summary
        self.description = description
        self.tags = tags
        self.deprecated = deprecated
        self.parameters = parameters
        self.requestBody = requestBody
        self.responses = responses
        self.security = security
        self.pointer = pointer
    }

    /// The response declared for a status code: exact code first, then `4XX`-style range, then `default`.
    public func response(forStatus status: Int) -> Response? {
        let code = String(status)
        if let exact = responses.first(where: { $0.status == code }) { return exact }
        let range = "\(status / 100)XX"
        if let ranged = responses.first(where: { $0.status.uppercased() == range }) { return ranged }
        return responses.first { $0.status == "default" }
    }
}

/// A query, path, header or cookie parameter of an operation. Named like ``APIOperation`` so it does not clash with
/// SpeclyCore's `Parameter` (a name/value pair in a collection request).
public struct APIParameter: Sendable, Codable, Equatable {
    public var name: String
    public var location: ParameterLocation
    public var required: Bool
    public var description: String?
    public var deprecated: Bool
    public var schema: SchemaInfo?
    /// Where the parameter object lives (after following its `$ref`).
    public var pointer: String

    public init(
        name: String, location: ParameterLocation, required: Bool, description: String? = nil,
        deprecated: Bool = false, schema: SchemaInfo? = nil, pointer: String
    ) {
        self.name = name
        self.location = location
        self.required = required
        self.description = description
        self.deprecated = deprecated
        self.schema = schema
        self.pointer = pointer
    }
}

/// A request body, one entry per media type.
public struct RequestBody: Sendable, Codable, Equatable {
    public var required: Bool
    public var description: String?
    public var content: [MediaTypeInfo]

    public init(required: Bool, description: String? = nil, content: [MediaTypeInfo]) {
        self.required = required
        self.description = description
        self.content = content
    }
}

/// A response for one status.
public struct Response: Sendable, Codable, Equatable {
    /// `200`, `2XX` or `default`.
    public var status: String
    public var description: String?
    public var content: [MediaTypeInfo]
    /// Declared header names, in order.
    public var headers: [String]

    public init(status: String, description: String? = nil, content: [MediaTypeInfo] = [], headers: [String] = []) {
        self.status = status
        self.description = description
        self.content = content
        self.headers = headers
    }

    /// The media type entry that covers a `Content-Type` value: exact, then `type/*`, then `*/*`.
    /// Parameters such as `; charset=utf-8` are ignored, and so is case.
    public func content(for contentType: String) -> MediaTypeInfo? {
        MediaTypeInfo.match(contentType, in: content)
    }
}

/// One media type of a body.
public struct MediaTypeInfo: Sendable, Codable, Equatable {
    /// As written in the spec (`application/json`).
    public var mediaType: String
    public var schema: SchemaInfo?

    public init(mediaType: String, schema: SchemaInfo? = nil) {
        self.mediaType = mediaType
        self.schema = schema
    }

    /// Lowercased type/subtype without parameters.
    static func essence(_ value: String) -> String {
        value.split(separator: ";", maxSplits: 1).first.map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        } ?? ""
    }

    static func match(_ contentType: String, in entries: [MediaTypeInfo]) -> MediaTypeInfo? {
        let wanted = essence(contentType)
        if let exact = entries.first(where: { essence($0.mediaType) == wanted }) { return exact }
        let major = wanted.split(separator: "/").first.map(String.init) ?? wanted
        if let wildcard = entries.first(where: { essence($0.mediaType) == "\(major)/*" }) { return wildcard }
        return entries.first { essence($0.mediaType) == "*/*" }
    }

    /// `true` for `application/json`, `*/*+json` and `*/json` media types.
    public static func isJSON(_ mediaType: String) -> Bool {
        let value = essence(mediaType)
        return value == "application/json" || value.hasSuffix("+json") || value.hasSuffix("/json")
    }
}

/// A pointer to a schema in the document, plus the facts a request editor shows next to a field.
public struct SchemaInfo: Sendable, Codable, Equatable {
    /// Where the schema is written (`#/paths/~1users/get/responses/200/content/application~1json/schema`).
    /// `nil` for schemas the parser made up (Swagger 2.0 `formData` bodies).
    public var pointer: String?
    /// The target of the schema's own top-level `$ref` (`#/components/schemas/User`), if it has one.
    public var ref: String?
    /// JSON types after following `$ref`s. 3.0 `nullable` adds `null`. Empty when the schema does not say.
    public var types: [String]
    public var format: String?
    public var enumValues: [JSONNode]?

    public init(pointer: String?, ref: String? = nil, types: [String] = [], format: String? = nil, enumValues: [JSONNode]? = nil) {
        self.pointer = pointer
        self.ref = ref
        self.types = types
        self.format = format
        self.enumValues = enumValues
    }
}

/// A named schema from `components/schemas` (or Swagger `definitions`).
public struct NamedSchema: Sendable, Codable, Equatable {
    public var name: String
    public var pointer: String

    public init(name: String, pointer: String) {
        self.name = name
        self.pointer = pointer
    }
}

/// A security scheme. Swagger 2.0 `basic` becomes `http` + `basic`.
public struct SecurityScheme: Sendable, Codable, Equatable {
    /// The key under `securitySchemes` / `securityDefinitions`.
    public var key: String
    /// `apiKey`, `http`, `oauth2`, `openIdConnect` or `mutualTLS`.
    public var type: String
    /// For `http`: `basic`, `bearer`, ... (lowercased).
    public var scheme: String?
    public var bearerFormat: String?
    /// For `apiKey`: the header, query or cookie name.
    public var name: String?
    /// For `apiKey`: `header`, `query` or `cookie`.
    public var location: String?
    public var flows: [OAuthFlow]
    public var openIdConnectUrl: String?
    public var description: String?

    public init(
        key: String, type: String, scheme: String? = nil, bearerFormat: String? = nil, name: String? = nil,
        location: String? = nil, flows: [OAuthFlow] = [], openIdConnectUrl: String? = nil, description: String? = nil
    ) {
        self.key = key
        self.type = type
        self.scheme = scheme
        self.bearerFormat = bearerFormat
        self.name = name
        self.location = location
        self.flows = flows
        self.openIdConnectUrl = openIdConnectUrl
        self.description = description
    }
}

/// One OAuth 2 flow. Swagger 2.0 flow names are mapped to 3.x names (`application` to `clientCredentials`, `accessCode` to `authorizationCode`).
public struct OAuthFlow: Sendable, Codable, Equatable {
    /// `implicit`, `password`, `clientCredentials` or `authorizationCode`.
    public var type: String
    public var authorizationUrl: String?
    public var tokenUrl: String?
    public var refreshUrl: String?
    /// Scope names, in document order.
    public var scopes: [String]

    public init(type: String, authorizationUrl: String? = nil, tokenUrl: String? = nil, refreshUrl: String? = nil, scopes: [String] = []) {
        self.type = type
        self.authorizationUrl = authorizationUrl
        self.tokenUrl = tokenUrl
        self.refreshUrl = refreshUrl
        self.scopes = scopes
    }
}

/// One alternative of a security requirement: every listed scheme must be satisfied.
public struct SecurityRequirement: Sendable, Codable, Equatable {
    public var schemes: [SchemeUse]

    public init(schemes: [SchemeUse]) { self.schemes = schemes }

    /// A scheme key with the scopes it needs.
    public struct SchemeUse: Sendable, Codable, Equatable {
        public var key: String
        public var scopes: [String]

        public init(key: String, scopes: [String] = []) {
            self.key = key
            self.scopes = scopes
        }
    }
}

/// Something the parser skipped. Parsing continues past every issue.
public struct SpecIssue: Sendable, Codable, Equatable {
    /// Stable machine code.
    public enum Code: String, Sendable, Codable, Equatable {
        /// A `$ref` to another file or URL. Not supported yet.
        case externalRef
        /// A local `$ref` whose target does not exist.
        case unresolvedRef
        /// A chain of `$ref`s that loops without reaching a value.
        case refCycle
        /// A part of the document has the wrong shape and was skipped.
        case invalidValue
    }

    public var code: Code
    /// Where the issue is (`#/paths/~1users/get/parameters/0`).
    public var pointer: String
    /// The `$ref` text, for ref issues.
    public var ref: String?
    public var message: String

    public init(code: Code, pointer: String, ref: String? = nil, message: String) {
        self.code = code
        self.pointer = pointer
        self.ref = ref
        self.message = message
    }
}

/// The old name of ``APIParameter``. Kept so `SpeclyOpenAPI.Parameter` in the app compiles until it is renamed there.
@available(*, deprecated, renamed: "APIParameter")
public typealias Parameter = APIParameter
