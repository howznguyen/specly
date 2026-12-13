import Foundation
import SpeclyCore
import SpeclyHTTP

/// Builds the token requests and reads their responses. No state; ``AuthSession`` owns that.
enum TokenCalls {
    /// Variables only auth templates see: the current tokens.
    static func sessionScope(_ state: TokenState?) -> VariableResolver.Scope {
        var values: [String: VariableResolver.Scope.Value] = [:]
        if let v = state?.accessToken { values["accessToken"] = .plain(v) }
        if let v = state?.refreshToken { values["refreshToken"] = .plain(v) }
        values["tokenType"] = .plain(state?.tokenType ?? "Bearer")
        return VariableResolver.Scope(label: "auth session", values: values)
    }

    /// `resolver` with the session's tokens on top. Tokens are JWT or opaque base64-like text, which never holds `{{`,
    /// so they go in as plain values.
    static func withSession(_ base: VariableResolver, _ state: TokenState?) -> VariableResolver {
        VariableResolver(scopes: [sessionScope(state)] + base.scopes, secrets: base.secrets, dynamic: base.dynamic)
    }

    // MARK: Login flow

    static func loginRequest(_ flow: LoginFlow, refresh: Bool, state: TokenState?, resolver: VariableResolver) throws -> ResolvedRequest {
        let r = withSession(resolver, state)
        guard refresh, let refreshRequest = flow.refresh else { return try r.resolve(flow.request) }
        return try r.resolve(refreshRequest)
    }

    /// Reads tokens from a login or refresh response. `previous` supplies the refresh token when the response has none.
    static func readLogin(_ response: ResponseRecord, flow: LoginFlow, jar: CookieJar, previous: TokenState?,
                          now: Date) throws -> TokenState {
        let json = try? JSONReader.read(response.body)
        func value(_ source: String?, _ field: String, required: Bool) throws -> String? {
            guard let source else { return nil }
            guard let parsed = TokenSource.parse(source) else {
                throw AuthError(.invalidFlow, "\(field) source '\(source)' is not $.path, header:Name or cookie:name")
            }
            let found: String?
            switch parsed {
            case .json(let tokens): found = json?.value(at: tokens)?.scalarText
            case .header(let name): found = response.headers.first(named: name)
            case .cookie(let name): found = setCookieValue(name, in: response)
            }
            if found == nil && required {
                throw AuthError(.extractionFailed, "\(field) not found at \(source)", response: response)
            }
            return found
        }
        let access = try value(flow.extract.accessToken, "accessToken", required: true)
        let refresh = try value(flow.extract.refreshToken, "refreshToken", required: false)
        let expiresIn = try value(flow.extract.expiresIn, "expiresIn", required: false).flatMap(Double.init)
        return TokenState(accessToken: access, refreshToken: refresh ?? previous?.refreshToken,
                          tokenType: nil, expiresAt: expiry(expiresIn: expiresIn, accessToken: access, now: now),
                          obtainedAt: now, cookies: jar.cookies)
    }

    private static func setCookieValue(_ name: String, in response: ResponseRecord) -> String? {
        for header in response.headers.values(named: "Set-Cookie") {
            let pair = header.split(separator: ";", maxSplits: 1).first.map(String.init) ?? ""
            guard let eq = pair.firstIndex(of: "=") else { continue }
            if pair[..<eq].trimmingCharacters(in: .whitespaces) == name {
                return pair[pair.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    /// `expiresIn` seconds from now, else the JWT `exp` claim, else nil.
    static func expiry(expiresIn: Double?, accessToken: String?, now: Date) -> Date? {
        if let expiresIn { return now.addingTimeInterval(expiresIn) }
        guard let accessToken, let exp = jwtExpiry(accessToken) else { return nil }
        return exp
    }

    /// The `exp` claim of a JWT (unverified; only used to schedule a refresh).
    static func jwtExpiry(_ token: String) -> Date? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3 else { return nil }
        var b64 = parts[1].replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), let node = try? JSONReader.read(data),
              let exp = node.value(at: ["exp"])?.scalarText.flatMap(Double.init) else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    // MARK: OAuth 2

    enum OAuthGrant {
        case clientCredentials
        case refreshToken(String)
        /// The code from the redirect, the exact `redirect_uri` of the authorize URL, and the PKCE verifier.
        case authorizationCode(code: String, redirectURI: String, verifier: String?)
    }

    /// The token URL template: `tokenUrl`, else the discovered endpoint. Throws `invalidFlow` when there is neither.
    static func tokenURLTemplate(_ s: OAuth2Settings, discovered: String?) throws -> String {
        if let t = s.tokenURL, !t.isEmpty { return t }
        if let discovered { return discovered }
        throw AuthError(.invalidFlow, "oauth2 needs tokenUrl (or issuer)")
    }

    /// `tokenURL` is a template (``tokenURLTemplate(_:discovered:)``).
    static func oauthRequest(_ s: OAuth2Settings, tokenURL tokenURLTemplate: String, grant: OAuthGrant,
                             resolver: VariableResolver) throws -> ResolvedRequest {
        let url = try resolver.resolve(tokenURLTemplate, location: "auth tokenUrl")
        let clientID = try s.clientID.map { try resolver.resolve($0, location: "auth clientId") }
        let clientSecret = try s.clientSecret.map { try resolver.resolve($0, location: "auth clientSecret") }
        var fields: [Parameter] = []
        var codeFlow = s.grant == .authorizationCode
        switch grant {
        case .clientCredentials: fields.append(Parameter(name: "grant_type", value: "client_credentials"))
        case .refreshToken(let token):
            fields.append(Parameter(name: "grant_type", value: "refresh_token"))
            fields.append(Parameter(name: "refresh_token", value: token))
        case .authorizationCode(let code, let redirectURI, let verifier):
            codeFlow = true
            fields.append(Parameter(name: "grant_type", value: "authorization_code"))
            fields.append(Parameter(name: "code", value: code))
            fields.append(Parameter(name: "redirect_uri", value: redirectURI))
            if let verifier { fields.append(Parameter(name: "code_verifier", value: verifier)) }
        }
        // The code exchange carries no scope or audience: they were on the authorize URL (RFC 6749 section 4.1.3).
        if case .authorizationCode = grant {} else {
            if let scope = s.scope, !scope.isEmpty {
                fields.append(Parameter(name: "scope", value: try resolver.resolve(scope, location: "auth scope")))
            }
            if let audience = s.audience, !audience.isEmpty {
                fields.append(Parameter(name: "audience", value: try resolver.resolve(audience, location: "auth audience")))
            }
        }
        var headers = [HTTPHeader("Accept", "application/json")]
        if let clientID {
            // A public client of the code flow has no secret: it sends `client_id` in the body (RFC 6749 section 4.1.3).
            let publicClient = codeFlow && (clientSecret ?? "").isEmpty
            switch publicClient ? .body : s.clientAuthentication {
            case .basic:
                let pair = VariableResolver.percentEncode(clientID) + ":" + VariableResolver.percentEncode(clientSecret ?? "")
                headers.append(HTTPHeader("Authorization", "Basic " + Data(pair.utf8).base64EncodedString()))
            case .body:
                fields.append(Parameter(name: "client_id", value: clientID))
                if let clientSecret, !publicClient { fields.append(Parameter(name: "client_secret", value: clientSecret)) }
            }
        }
        return ResolvedRequest(method: "POST", url: url, headers: headers, body: .formURLEncoded(fields))
    }

    /// Reads an RFC 6749 section 5.1 token response.
    static func readOAuth(_ response: ResponseRecord, previous: TokenState?, jar: CookieJar, now: Date) throws -> TokenState {
        guard let json = try? JSONReader.read(response.body), case .object = json else {
            throw AuthError(.extractionFailed, "the token response is not a JSON object", response: response)
        }
        guard let access = json.value(at: ["access_token"])?.scalarText else {
            throw AuthError(.extractionFailed, "access_token not found in the token response", response: response)
        }
        let expiresIn = json.value(at: ["expires_in"])?.scalarText.flatMap(Double.init)
        return TokenState(accessToken: access,
                          refreshToken: json.value(at: ["refresh_token"])?.scalarText ?? previous?.refreshToken,
                          tokenType: json.value(at: ["token_type"])?.scalarText,
                          expiresAt: expiry(expiresIn: expiresIn, accessToken: access, now: now),
                          obtainedAt: now, scope: json.value(at: ["scope"])?.scalarText, cookies: jar.cookies)
    }

    /// A short reason from a failed token response: OAuth `error` / `error_description`, else the status.
    static func failureMessage(_ what: String, _ response: ResponseRecord) -> String {
        var text = "\(what) answered \(response.status)"
        let (e, d) = oauthError(response)
        if let e { text += ": \(e)" }
        if let d { text += " (\(d))" }
        return text
    }

    /// `error` and `error_description` of an RFC 6749 section 5.2 error response.
    static func oauthError(_ response: ResponseRecord) -> (String?, String?) {
        guard let json = try? JSONReader.read(response.body) else { return (nil, nil) }
        return (json.value(at: ["error"])?.scalarText, json.value(at: ["error_description"])?.scalarText)
    }

    // MARK: OpenID Connect discovery

    /// `<issuer>/.well-known/openid-configuration`, or the issuer itself when it already is a `/.well-known/` URL.
    static func discoveryURL(issuer: String) -> String {
        if issuer.contains("/.well-known/") { return issuer }
        var base = issuer
        while base.hasSuffix("/") { base.removeLast() }
        return base + "/.well-known/openid-configuration"
    }

    /// `authorization_endpoint` and `token_endpoint` of a discovery document (absolute http or https URLs only).
    static func readDiscovery(_ response: ResponseRecord) throws -> (authorization: String?, token: String?) {
        guard let json = try? JSONReader.read(response.body), case .object = json else {
            throw AuthError(.discoveryFailed, "the discovery document is not a JSON object", response: response)
        }
        func endpoint(_ field: String) -> String? {
            guard let text = json.value(at: [field])?.scalarText, let url = URL(string: text),
                  let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http", url.host != nil else { return nil }
            return text
        }
        return (endpoint("authorization_endpoint"), endpoint("token_endpoint"))
    }

    // MARK: Apply

    /// Puts the token on the request per `placement`. Skipped when the request already has that header, query
    /// parameter or cookie.
    static func apply(_ placement: TokenPlacement, state: TokenState, to request: ResolvedRequest,
                      resolver base: VariableResolver) throws -> ResolvedRequest {
        var out = request
        guard placement.location != .none else { return out }
        let value = try withSession(base, state).resolve(placement.value, location: "auth apply")
        switch placement.location {
        case .none: break
        case .header:
            if !out.headers.contains(named: placement.name) { out.headers.append(HTTPHeader(placement.name, value)) }
        case .query:
            let query = URLComponents(string: out.url)?.queryItems ?? []
            if !query.contains(where: { $0.name == placement.name }) {
                out.url = VariableResolver.appendQuery([(placement.name, value)], to: out.url)
            }
        case .cookie:
            let pair = placement.name + "=" + value
            if let i = out.headers.firstIndex(where: { $0.name.caseInsensitiveCompare("Cookie") == .orderedSame }) {
                let names = out.headers[i].value.split(separator: ";").compactMap {
                    $0.split(separator: "=").first?.trimmingCharacters(in: .whitespaces)
                }
                if !names.contains(placement.name) { out.headers[i].value += "; " + pair }
            } else {
                out.headers.append(HTTPHeader("Cookie", pair))
            }
        }
        return out
    }
}
