import Foundation
import SpeclyCore

/// One way to authenticate that a spec declares, ready to turn into a request's or identity's auth settings.
public struct AuthSuggestion: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable, Equatable {
        /// `Authorization: Bearer <token>` (`http` + `bearer`).
        case bearer
        /// `Authorization: Basic ...` (`http` + `basic`, Swagger 2.0 `basic`).
        case basic
        /// Another `http` scheme (`digest`, `hoba`, ...). ``AuthSuggestion/httpScheme`` names it.
        case http
        /// A key in a header, query parameter or cookie.
        case apiKey
        case oauth2
        case openIdConnect
        case mutualTLS
        /// A `type` this reader does not know.
        case unknown
    }

    /// The key under `securitySchemes` / `securityDefinitions`.
    public var schemeKey: String
    public var kind: Kind
    /// For ``Kind/http``: the scheme name, lowercased.
    public var httpScheme: String?
    /// For ``Kind/bearer``: the spec's hint (`JWT`).
    public var bearerFormat: String?
    /// For ``Kind/apiKey``: the header, query parameter or cookie name.
    public var apiKeyName: String?
    /// For ``Kind/apiKey``: `header`, `query` or `cookie`.
    public var apiKeyLocation: String?
    /// For ``Kind/oauth2``: the flows (`clientCredentials`, `password`, `authorizationCode`, `implicit`) with URLs and all
    /// scopes the flow offers.
    public var flows: [OAuthFlow]
    /// For ``Kind/openIdConnect``: the discovery document URL (see ``OIDCDiscovery``).
    public var openIdConnectUrl: String?
    /// Scopes this use of the scheme asks for (from the `security` requirement). Empty in ``AuthSuggestions/schemes``.
    public var scopes: [String]
    public var description: String?

    public init(
        schemeKey: String, kind: Kind, httpScheme: String? = nil, bearerFormat: String? = nil, apiKeyName: String? = nil,
        apiKeyLocation: String? = nil, flows: [OAuthFlow] = [], openIdConnectUrl: String? = nil, scopes: [String] = [],
        description: String? = nil
    ) {
        self.schemeKey = schemeKey
        self.kind = kind
        self.httpScheme = httpScheme
        self.bearerFormat = bearerFormat
        self.apiKeyName = apiKeyName
        self.apiKeyLocation = apiKeyLocation
        self.flows = flows
        self.openIdConnectUrl = openIdConnectUrl
        self.scopes = scopes
        self.description = description
    }

    /// The suggestion for a parsed scheme, with no scopes.
    public init(_ scheme: SecurityScheme) {
        let kind: Kind
        switch (scheme.type, scheme.scheme) {
        case ("http", "bearer"): kind = .bearer
        case ("http", "basic"): kind = .basic
        case ("http", _): kind = .http
        case ("apiKey", _): kind = .apiKey
        case ("oauth2", _): kind = .oauth2
        case ("openIdConnect", _): kind = .openIdConnect
        case ("mutualTLS", _): kind = .mutualTLS
        default: kind = .unknown
        }
        self.init(
            schemeKey: scheme.key, kind: kind, httpScheme: kind == .http ? scheme.scheme : nil,
            bearerFormat: kind == .bearer ? scheme.bearerFormat : nil, apiKeyName: kind == .apiKey ? scheme.name : nil,
            apiKeyLocation: kind == .apiKey ? scheme.location : nil, flows: kind == .oauth2 ? scheme.flows : [],
            openIdConnectUrl: kind == .openIdConnect ? scheme.openIdConnectUrl : nil, description: scheme.description)
    }
}

/// What one operation needs. `security` is OR across alternatives and AND within one.
public struct OperationAuth: Sendable, Codable, Equatable {
    public enum Access: String, Sendable, Codable, Equatable {
        /// No security applies (none declared, or `security: []`).
        case none
        /// One of ``OperationAuth/alternatives`` must be satisfied.
        case required
        /// The requirement list contains `{}`: calling without credentials is also allowed.
        case optional
    }

    public var method: HTTPMethod
    public var path: String
    public var operationId: String?
    public var access: Access
    /// `true` when the operation has no `security` of its own and the top-level one applies.
    public var inherited: Bool
    /// Each alternative lists the schemes that must all be sent together. Alternatives that name an undeclared
    /// scheme are left out (see ``undeclaredSchemes``).
    public var alternatives: [[AuthSuggestion]]
    /// Scheme keys the requirement names but the spec does not declare, in order of first use.
    public var undeclaredSchemes: [String]

    public init(
        method: HTTPMethod, path: String, operationId: String? = nil, access: Access, inherited: Bool,
        alternatives: [[AuthSuggestion]] = [], undeclaredSchemes: [String] = []
    ) {
        self.method = method
        self.path = path
        self.operationId = operationId
        self.access = access
        self.inherited = inherited
        self.alternatives = alternatives
        self.undeclaredSchemes = undeclaredSchemes
    }
}

/// An operation that looks like a username/password login returning a token.
public struct LoginGuess: Sendable, Codable, Equatable {
    /// Why it was picked: `path` (the path reads like a login), `credentials` (the body has a user and a password
    /// field), `token` (a 2xx response has a token field). Sorted by how many reasons, then document order.
    public enum Reason: String, Sendable, Codable, Equatable {
        case path, credentials, token
    }

    public var method: HTTPMethod
    public var path: String
    public var operationId: String?
    /// The body media type to send (`application/json` preferred). `nil` when the credentials go in the query.
    public var contentType: String?
    /// Where the credentials go: `body` or `query` (Swagger petstore's `GET /user/login?username=&password=`).
    public var credentialsIn: String?
    /// The body field for the user (`username`, `email`, ...), when the body says.
    public var usernameField: String?
    /// The body field for the password, when the body says.
    public var passwordField: String?
    /// Where the access token is in the response, best first (`$.accessToken`, `$.data.token`). When the response
    /// schema names no token field, the usual places: ``LoginGuess/defaultTokenPaths``. `$` when the response
    /// is a bare string.
    public var tokenPaths: [String]
    /// Where a refresh token is, when the response schema has one.
    public var refreshTokenPaths: [String]
    /// Where the token lifetime in seconds is, when the response schema has one (`expiresIn`, `expires_in`).
    public var expiresInPaths: [String]
    public var reasons: [Reason]

    public init(
        method: HTTPMethod, path: String, operationId: String? = nil, contentType: String? = nil,
        credentialsIn: String? = nil, usernameField: String? = nil, passwordField: String? = nil, tokenPaths: [String] = [],
        refreshTokenPaths: [String] = [], expiresInPaths: [String] = [], reasons: [Reason] = []
    ) {
        self.method = method
        self.path = path
        self.operationId = operationId
        self.contentType = contentType
        self.credentialsIn = credentialsIn
        self.usernameField = usernameField
        self.passwordField = passwordField
        self.tokenPaths = tokenPaths
        self.refreshTokenPaths = refreshTokenPaths
        self.expiresInPaths = expiresInPaths
        self.reasons = reasons
    }

    /// Token paths suggested when the response schema does not name one.
    public static let defaultTokenPaths = ["$.accessToken", "$.access_token", "$.token", "$.data.token"]
}

/// Everything the spec says about authentication.
public struct AuthSuggestions: Sendable, Codable, Equatable {
    /// Every declared scheme, in document order.
    public var schemes: [AuthSuggestion]
    /// One entry per operation, in spec order.
    public var operations: [OperationAuth]
    /// Login endpoints, best first. Empty when nothing looks like one.
    public var logins: [LoginGuess]

    public init(schemes: [AuthSuggestion] = [], operations: [OperationAuth] = [], logins: [LoginGuess] = []) {
        self.schemes = schemes
        self.operations = operations
        self.logins = logins
    }

    /// The entry for one operation.
    public func operation(method: HTTPMethod, path: String) -> OperationAuth? {
        operations.first { $0.method == method && $0.path == path }
    }
}

/// Reads a spec's `securitySchemes` (`securityDefinitions` in Swagger 2.0) and `security` requirements, and guesses
/// login endpoints. Pinned by `fixtures/openapi/security/`.
public enum AuthAdvisor {
    public static func suggestions(for parsed: ParsedSpec) -> AuthSuggestions {
        let spec = parsed.spec
        let schemes = spec.securitySchemes.map(AuthSuggestion.init)
        let byKey = Dictionary(spec.securitySchemes.map { ($0.key, AuthSuggestion($0)) }, uniquingKeysWith: { first, _ in first })
        let operations = spec.operations.map { operation in
            auth(for: operation, topLevel: spec.security, schemes: byKey)
        }
        let reader = LoginReader(root: parsed.document.root)
        let logins = spec.operations.enumerated()
            .compactMap { index, operation in reader.guess(operation).map { (index, $0) } }
            .sorted { $0.1.reasons.count != $1.1.reasons.count ? $0.1.reasons.count > $1.1.reasons.count : $0.0 < $1.0 }
            .map(\.1)
        return AuthSuggestions(schemes: schemes, operations: operations, logins: logins)
    }

    static func auth(for operation: APIOperation, topLevel: [SecurityRequirement], schemes: [String: AuthSuggestion]) -> OperationAuth {
        let requirements = operation.security ?? topLevel
        var result = OperationAuth(
            method: operation.method, path: operation.path, operationId: operation.operationId, access: .none,
            inherited: operation.security == nil)
        var optional = false
        for requirement in requirements {
            if requirement.schemes.isEmpty {
                optional = true
                continue
            }
            var alternative: [AuthSuggestion] = []
            var complete = true
            for use in requirement.schemes {
                guard var suggestion = schemes[use.key] else {
                    complete = false
                    if !result.undeclaredSchemes.contains(use.key) { result.undeclaredSchemes.append(use.key) }
                    continue
                }
                suggestion.scopes = use.scopes
                alternative.append(suggestion)
            }
            if complete { result.alternatives.append(alternative) }
        }
        if optional {
            result.access = .optional
        } else if !requirements.isEmpty {
            result.access = .required
        }
        return result
    }
}

// MARK: - Login guess

/// Looks for login-shaped operations in the raw document (schemas are read through local `$ref`s).
struct LoginReader {
    let root: JSONNode

    static let loginSegments: Set<String> = ["login", "signin", "sign-in", "sign_in", "logon", "authenticate", "token"]
    static let weakSegments: Set<String> = ["auth", "session", "sessions"]
    static let notLogin: Set<String> = [
        "logout", "signout", "sign-out", "register", "signup", "sign-up", "refresh", "revoke", "verify", "reset",
        "forgot", "password", "me", "introspect", "callback", "magic-link", "otp",
    ]
    static let userNames = ["username", "email", "login", "user", "identifier", "userName", "phone"]
    static let passwordNames = ["password", "pass", "passwd", "secret"]
    static let tokenNames = ["accessToken", "access_token", "token", "jwt", "idToken", "id_token", "authToken", "auth_token", "sessionToken"]
    static let refreshNames = ["refreshToken", "refresh_token"]
    static let expiresNames = ["expiresIn", "expires_in"]
    static let maxDepth = 2

    func guess(_ operation: APIOperation) -> LoginGuess? {
        // POST with a body, or GET with the credentials in the query (checked below).
        guard operation.method == .post || operation.method == .get else { return nil }
        let segments = operation.path.lowercased().split(separator: "/").map(String.init).filter { !$0.hasPrefix("{") }
        if segments.contains(where: Self.notLogin.contains) { return nil }
        let pathMatch = segments.last.map { Self.loginSegments.contains($0) || Self.weakSegments.contains($0) } ?? false
            || segments.contains("login") || segments.contains("sign-in") || segments.contains("signin")

        var guess = LoginGuess(method: operation.method, path: operation.path, operationId: operation.operationId)
        var reasons: [LoginGuess.Reason] = pathMatch ? [.path] : []

        // Request body fields.
        let bodyEntry = operation.requestBody?.content.first { MediaTypeInfo.isJSON($0.mediaType) }
            ?? operation.requestBody?.content.first { MediaTypeInfo.essence($0.mediaType) == "application/x-www-form-urlencoded" }
            ?? operation.requestBody?.content.first
        var fields: [String] = []
        if operation.method == .post {
            guess.contentType = bodyEntry?.mediaType
            if let pointer = bodyEntry?.schema?.pointer, let schema = root.value(at: pointer) {
                fields = properties(of: schema, depth: 0).filter { !$0.contains(".") }
            } else if bodyEntry != nil {
                fields = formDataNames(operation)
            }
            guess.credentialsIn = fields.isEmpty ? nil : "body"
        } else {
            fields = operation.parameters.filter { $0.location == .query }.map(\.name)
            guess.credentialsIn = fields.isEmpty ? nil : "query"
        }
        guess.usernameField = Self.userNames.first { name in fields.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
            .flatMap { name in fields.first { $0.caseInsensitiveCompare(name) == .orderedSame } }
        guess.passwordField = Self.passwordNames.first { name in fields.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
            .flatMap { name in fields.first { $0.caseInsensitiveCompare(name) == .orderedSame } }
        if guess.usernameField != nil && guess.passwordField != nil {
            reasons.append(.credentials)
        } else {
            guess.usernameField = nil
            guess.passwordField = nil
            if operation.method == .get { return nil }
        }

        // Token fields in 2xx responses.
        var found: [String] = []
        var bareString = false
        for response in operation.responses where response.status.hasPrefix("2") {
            for media in response.content {
                guard let schema = media.schema else { continue }
                if schema.types == ["string"] { bareString = true }
                guard MediaTypeInfo.isJSON(media.mediaType), let pointer = schema.pointer, let node = root.value(at: pointer) else { continue }
                for path in properties(of: node, depth: 0) where !found.contains(path) { found.append(path) }
            }
        }
        let tokens = Self.rank(found, names: Self.tokenNames)
        guess.refreshTokenPaths = Self.rank(found, names: Self.refreshNames)
        guess.expiresInPaths = Self.rank(found, names: Self.expiresNames)
        if !tokens.isEmpty { reasons.append(.token) }
        guess.tokenPaths = !tokens.isEmpty ? tokens : bareString ? ["$"] : LoginGuess.defaultTokenPaths

        guard reasons.count >= 2 else { return nil }
        guess.reasons = reasons
        return guess
    }

    /// Paths (`a`, `data.token`) whose last name is one of `names`, as `$.` paths: by name priority, then shallow first.
    static func rank(_ paths: [String], names: [String]) -> [String] {
        var out: [String] = []
        for name in names {
            let matches = paths.filter { $0.split(separator: ".").last.map(String.init) == name }
                .sorted { $0.split(separator: ".").count < $1.split(separator: ".").count }
            for path in matches where !out.contains("$." + path) { out.append("$." + path) }
        }
        return out
    }

    /// Property paths of an object schema, down to ``maxDepth`` levels (`token`, `data.token`), following local `$ref`,
    /// `allOf`, `anyOf` and `oneOf`.
    func properties(of schema: JSONNode, depth: Int, seen: Set<String> = []) -> [String] {
        var seen = seen
        var node = schema
        while let ref = node["$ref"]?.stringValue {
            guard !seen.contains(ref), let target = root.value(at: ref) else { return [] }
            seen.insert(ref)
            node = target
        }
        var out: [String] = []
        for (name, child) in node["properties"]?.objectValue ?? JSONObject() {
            out.append(name)
            if depth + 1 < Self.maxDepth {
                out += properties(of: child, depth: depth + 1, seen: seen).map { "\(name).\($0)" }
            }
        }
        for keyword in ["allOf", "anyOf", "oneOf"] {
            for part in node[keyword]?.arrayValue ?? [] {
                for path in properties(of: part, depth: depth, seen: seen) where !out.contains(path) { out.append(path) }
            }
        }
        return out
    }

    /// Swagger 2.0 `formData` parameter names (their body schema has no pointer).
    func formDataNames(_ operation: APIOperation) -> [String] {
        guard let node = root.value(at: operation.pointer) else { return [] }
        var params = node["parameters"]?.arrayValue ?? []
        if let pathItem = Pointer.tokens(operation.pointer).flatMap({ root.value(at: Array($0.dropLast())) }) {
            params = (pathItem["parameters"]?.arrayValue ?? []) + params
        }
        return params.compactMap { param in
            let resolved = param["$ref"]?.stringValue.flatMap { root.value(at: $0) } ?? param
            return resolved["in"]?.stringValue == "formData" ? resolved["name"]?.stringValue : nil
        }
    }
}
