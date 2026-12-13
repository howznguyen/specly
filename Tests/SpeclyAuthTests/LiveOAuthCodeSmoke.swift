import Foundation
import SpeclyAuth
import SpeclyCore
import SpeclyHTTP
import Testing

/// Opt-in live check of the OAuth 2 authorization code flow against the dev auth server, with no browser: the
/// `openURL` stand-in reads the login form with plain HTTP, posts it (to the dev server only) and follows the redirect
/// to the loopback listener. Run `specly dev-auth-server --port <p>` first, then
/// `SPECLY_LIVE_AUTH=http://127.0.0.1:<p> swift test --filter liveOAuthCode`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SPECLY_LIVE_AUTH"] != nil))
func liveOAuthCode() async throws {
    let base = try #require(ProcessInfo.processInfo.environment["SPECLY_LIVE_AUTH"])
    let transport = NIOHTTPTransport()
    let resolver = VariableResolver(request: nil, folders: [], collection: SpeclyCollection(name: "live"), environment: nil,
                                    identity: nil, secrets: InMemorySecretStore())
    let me = ResolvedRequest(method: "GET", url: base + "/api/me", headers: [], body: .none)

    func sessions(_ user: (String, String), action: String = "allow", skew: Duration = .seconds(5)) -> AuthSessions {
        let options = AuthSessionOptions(expirySkew: skew, cacheTokens: false, openURL: { url in
            // Like a browser: the page opens, the user signs in later.
            Task { await FormBrowser(transport: transport, base: base).signIn(url, user: user, action: action) }
        }, authorizationTimeout: .seconds(20))
        return AuthSessions(transport: transport, secrets: InMemorySecretStore(), options: options)
    }

    // 1. Public client, endpoints from OIDC discovery, PKCE.
    let publicFlow = Auth.oauth2(OAuth2Settings(grantType: "authorization_code", issuer: base, clientID: "specly-desktop",
                                                scope: "items:read"))
    let s1 = await sessions(("admin@specly.dev", "admin-pass")).session(for: AuthSessionKey(source: "live"))
    let r1 = try await s1.send(me, flow: publicFlow, resolver: resolver, options: TransportOptions())
    let body1 = String(decoding: r1.response.body, as: UTF8.self)
    print("[live oauth code] public client: \(r1.response.status) \(body1) exchanges \(r1.authExchanges.map(\.kind.rawValue))")
    #expect(r1.response.status == 200)
    #expect(body1.contains("admin@specly.dev") && body1.contains("bearer"))
    #expect(r1.authExchanges.map(\.kind) == [.discovery, .token])

    // 2. Confidential client with Basic auth, as member; a stale token is renewed with the refresh token, no browser.
    let confidential = Auth.oauth2(OAuth2Settings(grantType: "authorization_code", authorizationURL: base + "/oauth/authorize",
                                                  tokenURL: base + "/oauth/token", clientID: "specly-cli",
                                                  clientSecret: "cli-secret"))
    let s2 = await sessions(("member", "member-pass"), skew: .seconds(3600)).session(for: AuthSessionKey(source: "live"))
    let r2 = try await s2.send(me, flow: confidential, resolver: resolver, options: TransportOptions())
    print("[live oauth code] confidential: \(r2.response.status) \(String(decoding: r2.response.body, as: UTF8.self))")
    #expect(String(decoding: r2.response.body, as: UTF8.self).contains("member@specly.dev"))
    let r2b = try await s2.send(me, flow: confidential, resolver: resolver, options: TransportOptions())
    print("[live oauth code] stale token: \(r2b.response.status) exchanges \(r2b.authExchanges.map(\.kind.rawValue))")
    #expect(r2b.response.status == 200)
    #expect(r2b.authExchanges.map(\.kind) == [.refresh])

    // 3. The user presses Deny: access_denied comes back as a typed error.
    let s3 = await sessions(("admin", "admin-pass"), action: "deny").session(for: AuthSessionKey(source: "live"))
    do {
        _ = try await s3.send(me, flow: publicFlow, resolver: resolver, options: TransportOptions())
        Issue.record("deny should fail")
    } catch let e as AuthError {
        print("[live oauth code] deny: \(e.code.rawValue) \(e.oauthError ?? "-") \(e.message)")
        #expect(e.code == .authorizationFailed && e.oauthError == "access_denied")
    }

    // 4. The server's PKCE check: a code exchanged with another verifier is refused.
    let browser = FormBrowser(transport: transport, base: base)
    let pkce = PKCE(bytes: Array(repeating: 7, count: 32))
    let redirect = "http://127.0.0.1:9/never"
    let authorize = base + "/oauth/authorize?response_type=code&client_id=specly-desktop&redirect_uri="
        + FormBrowser.encode(redirect) + "&state=s1&code_challenge=" + pkce.challenge + "&code_challenge_method=S256"
    let authorizeURL = try #require(URL(string: authorize))
    let location = try #require(await browser.submit(authorizeURL, user: ("admin", "admin-pass"), action: "allow"))
    let code = try #require(URLComponents(string: location)?.queryItems?.first { $0.name == "code" }?.value)
    func exchange(_ verifier: String) async throws -> ResponseRecord {
        let fields = [Parameter(name: "grant_type", value: "authorization_code"), Parameter(name: "code", value: code),
                      Parameter(name: "redirect_uri", value: redirect), Parameter(name: "code_verifier", value: verifier),
                      Parameter(name: "client_id", value: "specly-desktop")]
        return try await transport.send(ResolvedRequest(method: "POST", url: base + "/oauth/token", headers: [],
                                                        body: .formURLEncoded(fields)),
                                        options: TransportOptions(), onEvent: { _ in })
    }
    let wrong = try await exchange(PKCE(bytes: Array(repeating: 8, count: 32)).verifier)
    print("[live oauth code] wrong verifier: \(wrong.status) \(String(decoding: wrong.body, as: UTF8.self))")
    #expect(wrong.status == 400 && String(decoding: wrong.body, as: UTF8.self).contains("code_verifier does not match"))
    let reused = try await exchange(pkce.verifier)
    print("[live oauth code] code reused after a failed exchange: \(reused.status)")
    #expect(reused.status == 400)

    // 5. Wrong password: the form again with 401, no redirect.
    let bad = await browser.submitResponse(authorizeURL, user: ("admin", "nope"), action: "allow")
    print("[live oauth code] wrong password: \(bad?.status ?? -1)")
    #expect(bad?.status == 401)
}

/// Reads the dev server's login form and posts it like a browser would. Posts only to the dev server.
struct FormBrowser: Sendable {
    let transport: NIOHTTPTransport
    let base: String

    /// Signs in and follows the redirect to the loopback listener.
    func signIn(_ url: URL, user: (String, String), action: String) async {
        guard let location = await submit(url, user: user, action: action) else { return }
        _ = try? await transport.send(ResolvedRequest(method: "GET", url: location, headers: [], body: .none),
                                      options: TransportOptions(), onEvent: { _ in })
    }

    /// The `Location` the form post redirects to.
    func submit(_ url: URL, user: (String, String), action: String) async -> String? {
        guard let r = await submitResponse(url, user: user, action: action), r.status == 302 else { return nil }
        return r.headers.first(named: "Location")
    }

    func submitResponse(_ url: URL, user: (String, String), action: String) async -> ResponseRecord? {
        // Only the dev server: a loopback host on its port (discovery names it localhost, the base may say 127.0.0.1).
        guard let port = URLComponents(string: base)?.port, url.port == port,
              ["localhost", "127.0.0.1"].contains(url.host ?? ""),
              let page = try? await transport.send(ResolvedRequest(method: "GET", url: url.absoluteString, headers: [], body: .none),
                                                   options: TransportOptions(), onEvent: { _ in }), page.status == 200
        else { return nil }
        var fields = Self.hiddenFields(String(decoding: page.body, as: UTF8.self))
        fields += [Parameter(name: "username", value: user.0), Parameter(name: "password", value: user.1),
                   Parameter(name: "action", value: action)]
        return try? await transport.send(ResolvedRequest(method: "POST", url: base + "/oauth/authorize", headers: [],
                                                         body: .formURLEncoded(fields)),
                                         options: TransportOptions(), onEvent: { _ in })
    }

    static func hiddenFields(_ html: String) -> [Parameter] {
        let pattern = #"<input type="hidden" name="([^"]*)" value="([^"]*)">"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let range = NSRange(html.startIndex..., in: html)
        return regex.matches(in: html, range: range).compactMap { m in
            guard let n = Range(m.range(at: 1), in: html), let v = Range(m.range(at: 2), in: html) else { return nil }
            return Parameter(name: String(html[n]), value: unescape(String(html[v])))
        }
    }

    static func unescape(_ text: String) -> String {
        text.replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    static func encode(_ text: String) -> String {
        var allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")
        allowed.insert(charactersIn: "-._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }
}
