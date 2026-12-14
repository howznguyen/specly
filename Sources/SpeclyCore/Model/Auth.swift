import Foundation


/// How a request authenticates.
///
/// Requests and folders default to ``inherit``: the effective auth is taken from the closest folder,
/// then the collection. The collection itself cannot inherit; its default is ``none``.
///
/// ``oauth2(_:)`` and ``login(_:)`` need network calls before the request goes out, so they are sent
/// through `SpeclyAuth` (``needsSession``). The credentials they use come from variables, normally those of
/// the selected ``Identity``.
public enum Auth: Equatable, Hashable, Sendable {
    /// Send no credentials.
    case none
    /// Use the parent folder's or the collection's auth.
    case inherit
    /// `Authorization: Bearer <token>`.
    case bearer(token: String)
    /// `Authorization: Basic base64(username:password)`.
    case basic(username: String, password: String)
    /// A key sent as a header or a query parameter.
    case apiKey(name: String, value: String, location: APIKeyLocation)
    /// OAuth 2 (client credentials, authorization code with PKCE, and refresh token grants are sendable).
    case oauth2(OAuth2Settings)
    /// Log in with a request, take the token from the response and put it on every request.
    case login(LoginFlow)
    /// AWS Signature Version 4 request signing (headers or presigned query parameters).
    case awsSigV4(AWSSigV4Settings)

    /// The `type:` value used on disk and in JSON.
    public var typeName: String {
        switch self {
        case .none: "none"
        case .inherit: "inherit"
        case .bearer: "bearer"
        case .basic: "basic"
        case .apiKey: "apiKey"
        case .oauth2: "oauth2"
        case .login: "login"
        case .awsSigV4: "awsSigV4"
        }
    }

    /// True for ``oauth2(_:)`` and ``login(_:)``: sending needs an auth session (token state, login calls).
    public var needsSession: Bool {
        switch self {
        case .oauth2, .login: true
        default: false
        }
    }

    /// True for ``awsSigV4(_:)``: signing happens per outgoing request right before transport send.
    public var needsSigning: Bool {
        switch self {
        case .awsSigV4: true
        default: false
        }
    }
}

/// Where an API key goes.
public enum APIKeyLocation: String, Codable, Equatable, Hashable, Sendable {
    case header
    case query
}

// MARK: - AWS Signature v4

/// Where AWS Signature v4 authentication parameters are placed on the request.
public enum AWSSigV4Location: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    /// Standard HTTP headers (`Authorization`, `X-Amz-Date`, optional `X-Amz-Security-Token` / `X-Amz-Content-Sha256`).
    case headers
    /// Presigned URL query parameters (`X-Amz-Algorithm`, `X-Amz-Credential`, `X-Amz-Date`, `X-Amz-SignedHeaders`, `X-Amz-Signature`, optional `X-Amz-Security-Token`).
    case query
}

/// AWS Signature Version 4 settings. Every text field supports `{{variable}}` templates so credentials
/// can come from secret variables.
public struct AWSSigV4Settings: Codable, Equatable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public var accessKeyID: String
    /// Typically a secret variable such as `{{awsSecretKey}}`.
    public var secretAccessKey: String
    /// Optional STS temporary session token (e.g. `{{awsSessionToken}}`).
    public var sessionToken: String?
    /// AWS region identifier (e.g. `us-east-1`).
    public var region: String
    /// AWS service signing name (e.g. `execute-api`, `s3`, `es`).
    public var service: String
    /// Place auth data in HTTP headers (default) or query parameters (presigned URL).
    public var addAuthDataTo: AWSSigV4Location

    public init(
        accessKeyID: String = "",
        secretAccessKey: String = "",
        sessionToken: String? = nil,
        region: String = "us-east-1",
        service: String = "execute-api",
        addAuthDataTo: AWSSigV4Location = .headers
    ) {
        self.accessKeyID = accessKeyID
        self.secretAccessKey = secretAccessKey
        self.sessionToken = sessionToken
        self.region = region
        self.service = service
        self.addAuthDataTo = addAuthDataTo
    }

    enum CodingKeys: String, CodingKey {
        case accessKeyID = "accessKeyId"
        case secretAccessKey
        case sessionToken
        case region
        case service
        case addAuthDataTo
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        accessKeyID = try c.decodeIfPresent(String.self, forKey: .accessKeyID) ?? ""
        secretAccessKey = try c.decodeIfPresent(String.self, forKey: .secretAccessKey) ?? ""
        sessionToken = try c.decodeIfPresent(String.self, forKey: .sessionToken)
        region = try c.decodeIfPresent(String.self, forKey: .region) ?? ""
        service = try c.decodeIfPresent(String.self, forKey: .service) ?? ""
        addAuthDataTo = try c.decodeIfPresent(AWSSigV4Location.self, forKey: .addAuthDataTo) ?? .headers
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(accessKeyID, forKey: .accessKeyID)
        try c.encode(secretAccessKey, forKey: .secretAccessKey)
        try c.encodeIfPresent(sessionToken, forKey: .sessionToken)
        try c.encode(region, forKey: .region)
        try c.encode(service, forKey: .service)
        try c.encode(addAuthDataTo, forKey: .addAuthDataTo)
    }

    /// Redacted summary safe for logs and diagnostics (never prints raw secretAccessKey or sessionToken).
    public var description: String {
        let secretSummary = secretAccessKey.isEmpty ? "<empty>" : (BugReportExport.isOnlyTemplates(secretAccessKey) ? secretAccessKey : "<redacted>")
        let tokenSummary: String
        if let token = sessionToken, !token.isEmpty {
            tokenSummary = BugReportExport.isOnlyTemplates(token) ? token : "<redacted>"
        } else {
            tokenSummary = "none"
        }
        return "AWSSigV4Settings(accessKeyID: \(accessKeyID), secretAccessKey: \(secretSummary), sessionToken: \(tokenSummary), region: \(region), service: \(service), addAuthDataTo: \(addAuthDataTo.rawValue))"
    }

    public var debugDescription: String { description }
}

// MARK: - OAuth 2

/// How an OAuth 2 client proves its identity to the token endpoint.
public enum OAuth2ClientAuthentication: String, Codable, Equatable, Hashable, Sendable {
    /// `Authorization: Basic base64(urlencode(client_id):urlencode(client_secret))` (RFC 6749 section 2.3.1).
    case basic
    /// `client_id` and `client_secret` as form fields.
    case body
}

/// The OAuth 2 grants Specly can send. ``OAuth2Settings/grantType`` stays text so files with other grants still read.
public enum OAuth2Grant: String, Codable, Equatable, Hashable, Sendable, CaseIterable {
    case clientCredentials = "client_credentials"
    /// Authorization code with PKCE: the user signs in in the browser, the redirect comes back to a loopback listener.
    case authorizationCode = "authorization_code"
    case refreshToken = "refresh_token"
}

/// OAuth 2 settings. Every text field is a template, so secrets come from (identity or environment) secret variables.
public struct OAuth2Settings: Codable, Equatable, Hashable, Sendable {
    /// `client_credentials`, `authorization_code` or `refresh_token` can be sent (see ``grant``). Others (device code,
    /// `password`) are kept for later and fail when sent.
    public var grantType: String
    /// OpenID Connect issuer (or a full `/.well-known/` URL). When set, a missing ``authorizationURL`` or ``tokenURL``
    /// is read from its discovery document.
    public var issuer: String?
    /// The authorization endpoint, for `authorization_code`.
    public var authorizationURL: String?
    public var tokenURL: String?
    public var clientID: String?
    /// Normally a secret variable, for example `{{clientSecret}}`. Optional for a public client (`authorization_code`):
    /// without one, `client_id` goes in the form body.
    public var clientSecret: String?
    public var scope: String?
    public var audience: String?
    public var clientAuthentication: OAuth2ClientAuthentication
    /// For the `refresh_token` grant: a refresh token issued beforehand (for example on CI).
    public var refreshToken: String?
    /// For `authorization_code`: a fixed loopback redirect (`http://127.0.0.1:<port>/<path>`, or `localhost`) for
    /// providers that need the exact URI registered. Nil: `http://127.0.0.1:<random port>/callback`.
    public var redirectURI: String?
    /// For `authorization_code`: send a PKCE S256 challenge (RFC 7636). Default true.
    public var pkce: Bool
    /// For `authorization_code`: extra query parameters on the authorize URL (templates), e.g. `prompt`, `access_type`.
    public var authorizationParameters: [Parameter]
    /// How the access token goes on each request.
    public var apply: TokenPlacement

    public init(grantType: String, issuer: String? = nil, authorizationURL: String? = nil, tokenURL: String? = nil,
                clientID: String? = nil, clientSecret: String? = nil, scope: String? = nil, audience: String? = nil,
                clientAuthentication: OAuth2ClientAuthentication = .basic, refreshToken: String? = nil,
                redirectURI: String? = nil, pkce: Bool = true, authorizationParameters: [Parameter] = [],
                apply: TokenPlacement = .bearer) {
        self.grantType = grantType
        self.issuer = issuer
        self.authorizationURL = authorizationURL
        self.tokenURL = tokenURL
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.scope = scope
        self.audience = audience
        self.clientAuthentication = clientAuthentication
        self.refreshToken = refreshToken
        self.redirectURI = redirectURI
        self.pkce = pkce
        self.authorizationParameters = authorizationParameters
        self.apply = apply
    }

    /// The grant as a known case, nil for one Specly cannot send.
    public var grant: OAuth2Grant? { OAuth2Grant(rawValue: grantType) }

    enum CodingKeys: String, CodingKey {
        case grantType, issuer, authorizationURL = "authorizationUrl", tokenURL = "tokenUrl", clientID = "clientId"
        case clientSecret, scope, audience, clientAuthentication, refreshToken, redirectURI = "redirectUri", pkce
        case authorizationParameters, apply
    }

    /// Fields added after the first format version may be absent.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        grantType = try c.decode(String.self, forKey: .grantType)
        issuer = try c.decodeIfPresent(String.self, forKey: .issuer)
        authorizationURL = try c.decodeIfPresent(String.self, forKey: .authorizationURL)
        tokenURL = try c.decodeIfPresent(String.self, forKey: .tokenURL)
        clientID = try c.decodeIfPresent(String.self, forKey: .clientID)
        clientSecret = try c.decodeIfPresent(String.self, forKey: .clientSecret)
        scope = try c.decodeIfPresent(String.self, forKey: .scope)
        audience = try c.decodeIfPresent(String.self, forKey: .audience)
        clientAuthentication = try c.decodeIfPresent(OAuth2ClientAuthentication.self, forKey: .clientAuthentication) ?? .basic
        refreshToken = try c.decodeIfPresent(String.self, forKey: .refreshToken)
        redirectURI = try c.decodeIfPresent(String.self, forKey: .redirectURI)
        pkce = try c.decodeIfPresent(Bool.self, forKey: .pkce) ?? true
        authorizationParameters = try c.decodeIfPresent([Parameter].self, forKey: .authorizationParameters) ?? []
        apply = try c.decodeIfPresent(TokenPlacement.self, forKey: .apply) ?? .bearer
    }

    /// The round-7 fields (`issuer`, `authorizationUrl`, `redirectUri`, `pkce`, `authorizationParameters`) are written
    /// only when they differ from their default, so flow keys of older flows stay the same.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(grantType, forKey: .grantType)
        try c.encodeIfPresent(issuer, forKey: .issuer)
        try c.encodeIfPresent(authorizationURL, forKey: .authorizationURL)
        try c.encodeIfPresent(tokenURL, forKey: .tokenURL)
        try c.encodeIfPresent(clientID, forKey: .clientID)
        try c.encodeIfPresent(clientSecret, forKey: .clientSecret)
        try c.encodeIfPresent(scope, forKey: .scope)
        try c.encodeIfPresent(audience, forKey: .audience)
        try c.encode(clientAuthentication, forKey: .clientAuthentication)
        try c.encodeIfPresent(refreshToken, forKey: .refreshToken)
        try c.encodeIfPresent(redirectURI, forKey: .redirectURI)
        if !pkce { try c.encode(pkce, forKey: .pkce) }
        if !authorizationParameters.isEmpty { try c.encode(authorizationParameters, forKey: .authorizationParameters) }
        try c.encode(apply, forKey: .apply)
    }
}

/// Checks a fixed OAuth 2 redirect URI: `http`, host `127.0.0.1` or `localhost`, a port, no query or fragment.
public enum OAuth2Redirect {
    /// `(port, path)` of a valid loopback redirect, nil otherwise. `path` is `/` when the URI has none.
    public static func parse(_ text: String) -> (port: Int, path: String)? {
        guard let c = URLComponents(string: text), c.scheme?.lowercased() == "http",
              let host = c.host?.lowercased(), host == "127.0.0.1" || host == "localhost",
              let port = c.port, (1...65535).contains(port), c.query == nil, c.fragment == nil,
              c.user == nil, c.password == nil else { return nil }
        return (port, c.path.isEmpty ? "/" : c.path)
    }
}

// MARK: - Login flow

/// A login done with an ordinary request: send it, extract the tokens, apply them to each request.
public struct LoginFlow: Codable, Equatable, Hashable, Sendable {
    /// Sent to log in. Templates see identity and environment variables (`{{username}}`, `{{password}}`).
    public var request: LoginRequest
    /// Where the tokens are in the login (and refresh) response.
    public var extract: TokenExtraction
    /// How the token goes on each request.
    public var apply: TokenPlacement
    /// Optional refresh call; its templates also see `{{refreshToken}}`. Nil: log in again instead.
    public var refresh: LoginRequest?

    public init(request: LoginRequest, extract: TokenExtraction = .default, apply: TokenPlacement = .bearer,
                refresh: LoginRequest? = nil) {
        self.request = request
        self.extract = extract
        self.apply = apply
        self.refresh = refresh
    }

    enum CodingKeys: String, CodingKey { case request, extract, apply, refresh }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        request = try c.decode(LoginRequest.self, forKey: .request)
        extract = try c.decodeIfPresent(TokenExtraction.self, forKey: .extract) ?? .default
        apply = try c.decodeIfPresent(TokenPlacement.self, forKey: .apply) ?? .bearer
        refresh = try c.decodeIfPresent(LoginRequest.self, forKey: .refresh)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(request, forKey: .request)
        try c.encode(extract, forKey: .extract)
        try c.encode(apply, forKey: .apply)
        try c.encodeIfPresent(refresh, forKey: .refresh)
    }
}

/// The request a ``LoginFlow`` sends to log in or refresh. Every text is a template.
public struct LoginRequest: Codable, Equatable, Hashable, Sendable {
    public var method: String
    public var url: String
    public var headers: [Parameter]
    public var body: Body

    public init(method: String = "POST", url: String, headers: [Parameter] = [], body: Body = .none) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }

    enum CodingKeys: String, CodingKey { case method, url, headers, body }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        method = try c.decodeIfPresent(String.self, forKey: .method) ?? "POST"
        url = try c.decode(String.self, forKey: .url)
        headers = try c.decodeIfPresent([Parameter].self, forKey: .headers) ?? []
        body = try c.decodeIfPresent(Body.self, forKey: .body) ?? .none
    }
}

/// Where each token is found in a login, refresh or token response.
///
/// Each value is a source: `$.a.b[0]` (the JSON body, see ``JSONPath``), `header:Name` (a response header) or
/// `cookie:name` (a cookie from `Set-Cookie`). See ``TokenSource``.
public struct TokenExtraction: Codable, Equatable, Hashable, Sendable {
    /// Nil for a cookie session: nothing to extract, the cookie jar carries the session.
    public var accessToken: String?
    /// A response without it keeps the previous refresh token.
    public var refreshToken: String?
    /// Lifetime in seconds. When absent, a JWT access token's `exp` claim is used; otherwise the token never expires.
    public var expiresIn: String?

    public init(accessToken: String? = nil, refreshToken: String? = nil, expiresIn: String? = nil) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresIn = expiresIn
    }

    /// `$.accessToken`, `$.refreshToken`, `$.expiresIn`.
    public static let `default` = TokenExtraction(accessToken: "$.accessToken", refreshToken: "$.refreshToken",
                                                  expiresIn: "$.expiresIn")
}

/// Where a token is read from in a response.
public enum TokenSource: Equatable, Hashable, Sendable {
    /// Pointer tokens into the JSON body.
    case json([String])
    case header(String)
    case cookie(String)

    /// Parses `$...`, `header:Name` or `cookie:name`. Nil when the text is none of them.
    public static func parse(_ text: String) -> TokenSource? {
        if text.hasPrefix("$") { return JSONPath.tokens(text).map(TokenSource.json) }
        for (prefix, make) in [("header:", TokenSource.header), ("cookie:", TokenSource.cookie)] where text.hasPrefix(prefix) {
            let name = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            return name.isEmpty ? nil : make(name)
        }
        return nil
    }
}

/// How a token goes on each request. ``value`` is a template that sees `{{accessToken}}`, `{{refreshToken}}` and
/// `{{tokenType}}` besides the usual variables.
public struct TokenPlacement: Codable, Equatable, Hashable, Sendable {
    public enum Location: String, Codable, Equatable, Hashable, Sendable {
        case header
        case query
        /// Added to the request's `Cookie` header.
        case cookie
        /// Nothing is added: the identity's cookie jar carries the session.
        case none
    }

    public var location: Location
    public var name: String
    public var value: String

    public init(location: Location, name: String = "", value: String = "{{accessToken}}") {
        self.location = location
        self.name = name
        self.value = value
    }

    /// `Authorization: Bearer {{accessToken}}`.
    public static let bearer = TokenPlacement(location: .header, name: "Authorization", value: "Bearer {{accessToken}}")
    /// Cookie session: nothing added.
    public static let cookieJar = TokenPlacement(location: .none, name: "", value: "")

    enum CodingKeys: String, CodingKey { case location = "in", name, value }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        location = try c.decodeIfPresent(Location.self, forKey: .location) ?? .header
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        value = try c.decodeIfPresent(String.self, forKey: .value) ?? ""
    }
}

// MARK: - Codable

extension Auth: Codable {
    enum CodingKeys: String, CodingKey {
        case type, token, username, password, name, value, location = "in"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        switch type {
        case "none": self = .none
        case "inherit": self = .inherit
        case "bearer": self = .bearer(token: try c.decode(String.self, forKey: .token))
        case "basic":
            self = .basic(username: try c.decode(String.self, forKey: .username),
                          password: try c.decode(String.self, forKey: .password))
        case "apiKey":
            self = .apiKey(name: try c.decode(String.self, forKey: .name),
                           value: try c.decode(String.self, forKey: .value),
                           location: try c.decode(APIKeyLocation.self, forKey: .location))
        case "oauth2": self = .oauth2(try OAuth2Settings(from: decoder))
        case "login": self = .login(try LoginFlow(from: decoder))
        case "awsSigV4": self = .awsSigV4(try AWSSigV4Settings(from: decoder))
        default:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown auth type '\(type)'")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(typeName, forKey: .type)
        switch self {
        case .none, .inherit: break
        case .bearer(let token): try c.encode(token, forKey: .token)
        case .basic(let u, let p):
            try c.encode(u, forKey: .username)
            try c.encode(p, forKey: .password)
        case .apiKey(let n, let v, let l):
            try c.encode(n, forKey: .name)
            try c.encode(v, forKey: .value)
            try c.encode(l, forKey: .location)
        case .oauth2(let s): try s.encode(to: encoder)
        case .login(let f): try f.encode(to: encoder)
        case .awsSigV4(let s): try s.encode(to: encoder)
        }
    }
}
