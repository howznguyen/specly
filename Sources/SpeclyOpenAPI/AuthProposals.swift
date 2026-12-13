import Foundation
import SpeclyCore

// The mapping from what a spec declares (``AuthSuggestions``) to auth settings Specly can store and send
// (worker-0's contract: `Auth.login(LoginFlow)`, extended `OAuth2Settings`). Kept in this one file.
//
public typealias SuggestedAuth = Auth
public typealias SuggestedLoginFlow = LoginFlow
public typealias SuggestedLoginRequest = LoginRequest
public typealias SuggestedTokenExtraction = TokenExtraction
public typealias SuggestedOAuth2Settings = OAuth2Settings

/// A variable an identity (or environment) needs for a proposed auth, such as `username` or a secret `password`.
public struct ProposedVariable: Sendable, Codable, Equatable {
    public var name: String
    /// Store in the secret store (Keychain), never in a file.
    public var secret: Bool

    public init(name: String, secret: Bool) {
        self.name = name
        self.secret = secret
    }
}

/// One auth setting the app can offer for a spec, with the identity variables it needs.
public struct AuthProposal: Sendable, Equatable {
    /// Stable id: `scheme:<key>`, `scheme:<key>:<flow>` for OAuth 2, or `login:<METHOD> <path>`.
    public var id: String
    /// The scheme it comes from; `nil` for a login found without a matching scheme.
    public var schemeKey: String?
    public var auth: SuggestedAuth
    /// Variables to ask for, in order. Templates in ``auth`` refer to them (`{{username}}`); URLs use `{{baseUrl}}`.
    public var variables: [ProposedVariable]
    /// For OpenID Connect: read this discovery document first (``OIDCDiscovery``), then ``filled(with:)``.
    public var openIdConnectUrl: String?
    /// `false` when SpeclyAuth cannot run it yet: OAuth 2 grants other than client credentials (kept for later),
    /// or OpenID Connect before its discovery document is read.
    public var ready: Bool

    public init(id: String, schemeKey: String?, auth: SuggestedAuth, variables: [ProposedVariable], openIdConnectUrl: String? = nil, ready: Bool) {
        self.id = id
        self.schemeKey = schemeKey
        self.auth = auth
        self.variables = variables
        self.openIdConnectUrl = openIdConnectUrl
        self.ready = ready
    }

    /// An OpenID Connect proposal with the token endpoint from its discovery document. It is ready when the
    /// provider supports client credentials (or does not say which grants it supports).
    public func filled(with configuration: OIDCConfiguration) -> AuthProposal {
        guard case .oauth2(var settings) = auth, openIdConnectUrl != nil else { return self }
        var copy = self
        settings.tokenURL = configuration.tokenEndpoint
        if settings.authorizationURL == nil { settings.authorizationURL = configuration.authorizationEndpoint }
        copy.auth = .oauth2(settings)
        copy.ready = configuration.tokenEndpoint != nil && configuration.grantTypesSupported.contains("client_credentials")
        return copy
    }
}

/// Turns a spec's security schemes and login guess into ``AuthProposal``s. Pinned by `fixtures/openapi/security/`.
public enum AuthProposals {
    /// The variable login, token and OAuth URLs start with.
    public static let baseURLVariable = "baseUrl"

    /// Proposals in scheme order. The best login guess comes right before the first bearer scheme (it is how a
    /// bearer token is usually obtained), or last when no bearer scheme is declared. A cookie API key scheme also gets
    /// a cookie-session login, from the best login guess whose response has no token field (Better Auth style).
    public static func make(for parsed: ParsedSpec) -> [AuthProposal] {
        let suggestions = AuthAdvisor.suggestions(for: parsed)
        let login = suggestions.logins.first.map { loginProposal($0, parsed: parsed, schemeKey: nil) }
        let sessionGuess = suggestions.logins.first { !$0.reasons.contains(.token) && $0.reasons.contains(.credentials) }
        var out: [AuthProposal] = []
        var loginPlaced = false
        var sessionPlaced = false
        for scheme in suggestions.schemes {
            if scheme.kind == .bearer, !loginPlaced, var login {
                login.schemeKey = scheme.schemeKey
                out.append(login)
                loginPlaced = true
            }
            if scheme.kind == .apiKey, scheme.apiKeyLocation == "cookie", !sessionPlaced, let sessionGuess {
                out.append(cookieSessionProposal(sessionGuess, schemeKey: scheme.schemeKey))
                sessionPlaced = true
            }
            out += proposals(for: scheme, scopes: usedScopes(scheme.schemeKey, in: suggestions))
        }
        if !loginPlaced, let login { out.append(login) }
        return out
    }

    static func proposals(for scheme: AuthSuggestion, scopes: [String]) -> [AuthProposal] {
        let id = "scheme:\(scheme.schemeKey)"
        switch scheme.kind {
        case .bearer:
            return [AuthProposal(id: id, schemeKey: scheme.schemeKey, auth: .bearer(token: "{{token}}"),
                                 variables: [ProposedVariable(name: "token", secret: true)], ready: true)]
        case .basic:
            return [AuthProposal(id: id, schemeKey: scheme.schemeKey, auth: .basic(username: "{{username}}", password: "{{password}}"),
                                 variables: credentials, ready: true)]
        case .apiKey:
            guard let name = scheme.apiKeyName else { return [] }
            let variable = variableName(scheme.schemeKey)
            let auth: SuggestedAuth
            switch scheme.apiKeyLocation {
            case "query": auth = .apiKey(name: name, value: "{{\(variable)}}", location: .query)
            // A cookie key goes out as a `Cookie` header (Core's API key locations are header and query).
            case "cookie": auth = .apiKey(name: "Cookie", value: "\(name)={{\(variable)}}", location: .header)
            default: auth = .apiKey(name: name, value: "{{\(variable)}}", location: .header)
            }
            return [AuthProposal(id: id, schemeKey: scheme.schemeKey, auth: auth,
                                 variables: [ProposedVariable(name: variable, secret: true)], ready: true)]
        case .oauth2:
            return scheme.flows.map { flow in
                let grant: String
                var variables = [ProposedVariable(name: "clientId", secret: false), ProposedVariable(name: "clientSecret", secret: true)]
                switch flow.type {
                case "clientCredentials": grant = "client_credentials"
                case "password":
                    grant = "password"
                    variables += credentials
                case "authorizationCode": grant = "authorization_code"
                default: grant = flow.type
                }
                let settings = SuggestedOAuth2Settings(
                    grantType: grant, authorizationURL: grant == "authorization_code" ? flow.authorizationUrl.map(templateURL) : nil,
                    tokenURL: flow.tokenUrl.map(templateURL), clientID: "{{clientId}}",
                    clientSecret: "{{clientSecret}}", scope: scopes.isEmpty ? nil : scopes.joined(separator: " "))
                // Sendable: client credentials with a token URL, and (round 7) authorization code with both URLs.
                let ready = flow.tokenUrl != nil
                    && (grant == "client_credentials" || (grant == "authorization_code" && flow.authorizationUrl != nil))
                return AuthProposal(id: "\(id):\(flow.type)", schemeKey: scheme.schemeKey, auth: .oauth2(settings),
                                    variables: variables, ready: ready)
            }
        case .openIdConnect:
            let settings = SuggestedOAuth2Settings(
                grantType: "client_credentials", clientID: "{{clientId}}", clientSecret: "{{clientSecret}}",
                scope: (["openid"] + scopes.filter { $0 != "openid" }).joined(separator: " "))
            return [AuthProposal(id: id, schemeKey: scheme.schemeKey, auth: .oauth2(settings),
                                 variables: [ProposedVariable(name: "clientId", secret: false), ProposedVariable(name: "clientSecret", secret: true)],
                                 openIdConnectUrl: scheme.openIdConnectUrl, ready: false)]
        case .http, .mutualTLS, .unknown:
            return []
        }
    }

    static func loginProposal(_ guess: LoginGuess, parsed: ParsedSpec, schemeKey: String?) -> AuthProposal {
        let user = guess.usernameField ?? "username"
        let password = guess.passwordField ?? "password"
        var url = templateURL(guess.path)
        let body: Body
        var method = "POST"
        switch guess.credentialsIn {
        case "query":
            method = guess.method.rawValue.uppercased()
            url += "?\(user)={{username}}&\(password)={{password}}"
            body = .none
        default:
            if let type = guess.contentType, MediaTypeInfo.essence(type) == "application/x-www-form-urlencoded" {
                body = .formURLEncoded([SpeclyCore.Parameter(name: user, value: "{{username}}"), SpeclyCore.Parameter(name: password, value: "{{password}}")])
            } else {
                body = .json("{\(JSONNode.string(user).jsonText()):\"{{username}}\",\(JSONNode.string(password).jsonText()):\"{{password}}\"}")
            }
        }
        let flow = SuggestedLoginFlow(
            request: SuggestedLoginRequest(method: method, url: url, body: body),
            extract: SuggestedTokenExtraction(
                accessToken: guess.tokenPaths.first, refreshToken: guess.refreshTokenPaths.first, expiresIn: guess.expiresInPaths.first),
            refresh: guess.refreshTokenPaths.isEmpty ? nil : refreshRequest(parsed))
        return AuthProposal(id: "login:\(method) \(guess.path)", schemeKey: schemeKey, auth: .login(flow), variables: credentials, ready: true)
    }

    /// A login whose session comes back as a cookie: nothing to extract, nothing placed (`apply: { in: none }`); the
    /// identity's cookie jar carries the session. Sends `Origin: {{baseUrl}}` for CSRF checks such as Better Auth's.
    static func cookieSessionProposal(_ guess: LoginGuess, schemeKey: String) -> AuthProposal {
        let user = guess.usernameField ?? "username"
        let password = guess.passwordField ?? "password"
        let body: Body
        if let type = guess.contentType, MediaTypeInfo.essence(type) == "application/x-www-form-urlencoded" {
            body = .formURLEncoded([SpeclyCore.Parameter(name: user, value: "{{username}}"), SpeclyCore.Parameter(name: password, value: "{{password}}")])
        } else {
            body = .json("{\(JSONNode.string(user).jsonText()):\"{{username}}\",\(JSONNode.string(password).jsonText()):\"{{password}}\"}")
        }
        let flow = SuggestedLoginFlow(
            request: SuggestedLoginRequest(
                method: "POST", url: templateURL(guess.path),
                headers: [SpeclyCore.Parameter(name: "Origin", value: "{{\(baseURLVariable)}}")], body: body),
            extract: SuggestedTokenExtraction(), apply: .cookieJar)
        return AuthProposal(id: "session:POST \(guess.path)", schemeKey: schemeKey, auth: .login(flow), variables: credentials, ready: true)
    }

    /// `POST .../refresh` (not `/refresh` of something else, such as a password) with a refresh-token body field.
    static func refreshRequest(_ parsed: ParsedSpec) -> SuggestedLoginRequest? {
        let reader = LoginReader(root: parsed.document.root)
        for operation in parsed.spec.operations where operation.method == .post {
            let segments = operation.path.lowercased().split(separator: "/").map(String.init)
            guard segments.last == "refresh" || segments.suffix(2) == ["token", "refresh"] else { continue }
            let entry = operation.requestBody?.content.first { MediaTypeInfo.isJSON($0.mediaType) }
            let fields = entry?.schema?.pointer.flatMap { parsed.document.root.value(at: $0) }.map { reader.properties(of: $0, depth: 0) } ?? []
            let field = ["refreshToken", "refresh_token"].first(where: fields.contains) ?? "refreshToken"
            return SuggestedLoginRequest(method: "POST", url: templateURL(operation.path),
                                         body: .json("{\(JSONNode.string(field).jsonText()):\"{{refreshToken}}\"}"))
        }
        return nil
    }

    /// Scopes the operations ask for with this scheme, in order of first use.
    static func usedScopes(_ key: String, in suggestions: AuthSuggestions) -> [String] {
        var out: [String] = []
        for operation in suggestions.operations {
            for alternative in operation.alternatives {
                for use in alternative where use.schemeKey == key {
                    for scope in use.scopes where !out.contains(scope) { out.append(scope) }
                }
            }
        }
        return out
    }

    /// An absolute URL as written; a path (`/oauth/token`) under `{{baseUrl}}`.
    static func templateURL(_ url: String) -> String {
        url.hasPrefix("/") ? "{{\(baseURLVariable)}}" + url : url
    }

    /// A variable name from a scheme key: letters, digits and `_` kept, others become `_`.
    static func variableName(_ key: String) -> String {
        let mapped = String(key.unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "_" })
        return mapped.isEmpty ? "apiKey" : mapped
    }

    static let credentials = [ProposedVariable(name: "username", secret: false), ProposedVariable(name: "password", secret: true)]
}
