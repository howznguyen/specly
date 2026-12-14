import Foundation
import SpeclyCore
import SpeclyHTTP

/// One identity's auth state: one cookie jar, and one token state per auth flow.
///
/// Sends through the session get the token applied, a login or refresh first when there is no fresh token, and
/// exactly one resend after a 401. Concurrent sends that need a token share one login (or refresh) call.
public actor AuthSession {
    public nonisolated let key: AuthSessionKey
    /// The identity's cookies, used for the login calls and for every request sent through the session.
    public nonisolated let cookieJar: CookieJar

    private let transport: HTTPTransport
    private let secrets: SecretStore
    private let options: AuthSessionOptions

    private var states: [String: TokenState] = [:]
    /// Bumped each time a flow's token is replaced, so a 401 can tell whether another send already renewed it.
    private var generations: [String: Int] = [:]
    private var inFlight: [String: Task<Outcome, Error>] = [:]
    private var cacheChecked: Set<String> = []
    /// Endpoints read from discovery documents, by document URL.
    private var discovered: [String: (authorization: String?, token: String?)] = [:]

    struct Outcome: Sendable {
        var state: TokenState
        var exchanges: [AuthExchange]
        var generation: Int
    }

    public init(key: AuthSessionKey, transport: HTTPTransport, secrets: SecretStore, options: AuthSessionOptions = .init()) {
        self.key = key
        self.transport = transport
        self.secrets = secrets
        self.options = options
        self.cookieJar = CookieJar(now: options.now)
    }

    // MARK: Public API

    /// The current token state for `flow`, from memory or the cache. Nil before the first login.
    public func state(for flow: Auth) -> TokenState? {
        let k = AuthFlowKey.key(for: flow)
        loadCache(k)
        return states[k]
    }

    /// Applies the token for `flow`, logging in or refreshing first when there is no fresh token,
    /// or signs the request for AWS Signature v4.
    /// `resolver` resolves the flow's templates (identity and environment variables).
    public func authorize(_ request: ResolvedRequest, flow: Auth, resolver: VariableResolver) async throws -> ResolvedRequest {
        if case .awsSigV4(let settings) = flow {
            return try AWSSigV4Signer.sign(request, settings: settings, resolver: resolver, now: options.now()).request
        }
        return try await authorizeTracked(request, flow: flow, resolver: resolver, onEvent: { _ in }).request
    }

    /// Sends `request` with this session's cookie jar and identity.
    ///
    /// With a session `flow` (``Auth/login(_:)`` or ``Auth/oauth2(_:)``) the token is applied first. On a 401 the token
    /// is renewed (refresh, or a new login when there is no refresh token or the refresh fails) and the request is sent
    /// once more; a second 401 is returned as the response with ``AuthorizedResponse/unauthorizedAfterResend`` set
    /// (nothing more is sent). Failed login, refresh or token calls throw ``AuthError``. If another send already
    /// replaced the token this request was sent with, it is resent with the new token without another login.
    /// With ``Auth/awsSigV4(_:)``, the outgoing request is signed with AWS Signature Version 4 right before sending.
    /// `flow` nil (or static auth): only the cookie jar and identity apply.
    public func send(_ request: ResolvedRequest, flow: Auth?, resolver: VariableResolver, options sendOptions: TransportOptions,
                     onEvent: @escaping @Sendable (AuthEvent) -> Void = { _ in }) async throws -> AuthorizedResponse {
        var opts = sendOptions
        opts.cookieJar = cookieJar
        if let identity = key.identity { opts.identity = identity }
        let forward: @Sendable (TransportEvent) -> Void = { onEvent(.transport($0)) }
        if case .awsSigV4(let settings)? = flow {
            let signed = try AWSSigV4Signer.sign(
                request,
                settings: settings,
                resolver: resolver,
                fileRoot: opts.fileRoot,
                multipartBoundary: opts.multipartBoundary,
                now: options.now()
            ).request
            let response = try await transport.send(signed, options: opts, onEvent: forward)
            return AuthorizedResponse(response: response, authExchanges: [], resent: false)
        }
        guard let flow, flow.needsSession else {
            let response = try await transport.send(request, options: opts, onEvent: forward)
            return AuthorizedResponse(response: response, authExchanges: [], resent: false)
        }
        let first = try await authorizeTracked(request, flow: flow, resolver: resolver, onEvent: onEvent)
        var exchanges = first.exchanges
        let response = try await transport.send(first.request, options: opts, onEvent: forward)
        guard response.status == 401 else {
            return AuthorizedResponse(response: response, authExchanges: exchanges, resent: false)
        }
        onEvent(.unauthorizedResend)
        let k = AuthFlowKey.key(for: flow)
        let renewed = try await renew(k, flow: flow, resolver: resolver, after: first.generation, onEvent: onEvent)
        exchanges += renewed.exchanges
        let again = try TokenCalls.apply(Self.placement(flow), state: renewed.state, to: request, resolver: resolver)
        let second = try await transport.send(again, options: opts, onEvent: forward)
        return AuthorizedResponse(response: second, authExchanges: exchanges, resent: true,
                                  unauthorizedAfterResend: second.status == 401)
    }

    /// Logs in now (or fetches a new OAuth 2 token), even when the current token is fresh.
    @discardableResult
    public func login(flow: Auth, resolver: VariableResolver) async throws -> TokenState {
        let k = AuthFlowKey.key(for: flow)
        loadCache(k)
        if let task = inFlight[k] { return try await task.value.state }
        states[k]?.refreshToken = nil
        return try await renew(k, flow: flow, resolver: resolver, after: generations[k] ?? 0, onEvent: { _ in }).state
    }

    /// Drops the token of `flow` (nil: of every flow) from memory and from the cache.
    public func invalidate(flow: Auth?) {
        let keys = flow.map { [AuthFlowKey.key(for: $0)] } ?? Array(Set(states.keys).union(cacheChecked))
        for k in keys {
            states[k] = nil
            generations[k, default: 0] += 1
            if options.cacheTokens { try? secrets.removeSecret(for: cacheKey(k)) }
        }
    }

    /// Drops every token and clears the cookie jar.
    public func logout() {
        invalidate(flow: nil)
        cookieJar.removeAll()
    }

    /// Ends every browser sign-in this session is waiting for: their sends fail with ``AuthError/Code/cancelled``.
    public func cancelAuthorization() {
        for k in interactive { inFlight[k]?.cancel() }
    }

    /// Flows whose running call is a browser sign-in (or may become one).
    private var interactive: Set<String> = []

    // MARK: Token state

    private func authorizeTracked(_ request: ResolvedRequest, flow: Auth, resolver: VariableResolver,
                                  onEvent: @escaping @Sendable (AuthEvent) -> Void) async throws
        -> (request: ResolvedRequest, generation: Int, exchanges: [AuthExchange]) {
        let k = AuthFlowKey.key(for: flow)
        loadCache(k)
        let outcome: Outcome
        if let state = states[k], state.isFresh(at: options.now(), skew: options.expirySkew), inFlight[k] == nil {
            outcome = Outcome(state: state, exchanges: [], generation: generations[k] ?? 0)
        } else {
            outcome = try await renew(k, flow: flow, resolver: resolver, after: nil, onEvent: onEvent)
        }
        let applied = try TokenCalls.apply(Self.placement(flow), state: outcome.state, to: request, resolver: resolver)
        return (applied, outcome.generation, outcome.exchanges)
    }

    /// Gets a new token, or joins the call already running. `after`: the generation a 401 was sent with; when the token
    /// has been replaced since, the current one is returned without a call.
    private func renew(_ k: String, flow: Auth, resolver: VariableResolver, after: Int?,
                       onEvent: @escaping @Sendable (AuthEvent) -> Void) async throws -> Outcome {
        if let task = inFlight[k] { return try await task.value }
        if let after, let state = states[k], let current = generations[k], current != after {
            return Outcome(state: state, exchanges: [], generation: current)
        }
        let previous = states[k]
        let task = Task { try await self.obtain(k, flow: flow, previous: previous, resolver: resolver, onEvent: onEvent) }
        inFlight[k] = task
        let browser = Self.mayOpenBrowser(flow)
        if browser { interactive.insert(k) }
        defer {
            inFlight[k] = nil
            interactive.remove(k)
        }
        guard browser else { return try await task.value }
        // Cancelling the send that started a browser sign-in cancels the sign-in (and closes its listener).
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    static func mayOpenBrowser(_ flow: Auth) -> Bool {
        if case .oauth2(let s) = flow, s.grant == .authorizationCode { return true }
        return false
    }

    private func obtain(_ k: String, flow: Auth, previous: TokenState?, resolver: VariableResolver,
                        onEvent: @escaping @Sendable (AuthEvent) -> Void) async throws -> Outcome {
        var exchanges: [AuthExchange] = []
        let state: TokenState
        switch flow {
        case .login(let f):
            if let previous, previous.refreshToken != nil, f.refresh != nil {
                do {
                    state = try await loginCall(f, refresh: true, previous: previous, resolver: resolver, exchanges: &exchanges, onEvent)
                } catch let e as AuthError where e.code == .loginFailed || e.code == .extractionFailed {
                    state = try await loginCall(f, refresh: false, previous: nil, resolver: resolver, exchanges: &exchanges, onEvent)
                }
            } else {
                state = try await loginCall(f, refresh: false, previous: nil, resolver: resolver, exchanges: &exchanges, onEvent)
            }
        case .oauth2(let s):
            state = try await oauth(s, previous: previous, resolver: resolver, exchanges: &exchanges, onEvent)
        default:
            throw AuthError(.invalidFlow, "auth '\(flow.typeName)' needs no session")
        }
        states[k] = state
        let generation = (generations[k] ?? 0) + 1
        generations[k] = generation
        saveCache(k, state)
        return Outcome(state: state, exchanges: exchanges, generation: generation)
    }

    private func loginCall(_ f: LoginFlow, refresh: Bool, previous: TokenState?, resolver: VariableResolver,
                           exchanges: inout [AuthExchange], _ onEvent: @escaping @Sendable (AuthEvent) -> Void) async throws -> TokenState {
        let request = try TokenCalls.loginRequest(f, refresh: refresh, state: previous, resolver: resolver)
        let response = try await call(refresh ? .refresh : .login, request, exchanges: &exchanges, onEvent)
        return try TokenCalls.readLogin(response, flow: f, jar: cookieJar, previous: previous, now: options.now())
    }

    private func oauth(_ s: OAuth2Settings, previous: TokenState?, resolver: VariableResolver,
                       exchanges: inout [AuthExchange], _ onEvent: @escaping @Sendable (AuthEvent) -> Void) async throws -> TokenState {
        guard let grantKind = s.grant else {
            throw AuthError(.unsupportedGrant, "the OAuth 2 grant '\(s.grantType)' cannot be sent yet "
                + "(client_credentials, authorization_code and refresh_token can)")
        }
        let endpoints = try await self.endpoints(s, resolver: resolver, needsAuthorization: grantKind == .authorizationCode,
                                                 exchanges: &exchanges, onEvent)
        let tokenURL = try TokenCalls.tokenURLTemplate(s, discovered: endpoints.token)
        func grant(_ g: TokenCalls.OAuthGrant, _ kind: AuthExchange.Kind) async throws -> TokenState {
            let request = try TokenCalls.oauthRequest(s, tokenURL: tokenURL, grant: g, resolver: resolver)
            let response = try await call(kind, request, exchanges: &exchanges, onEvent)
            return try TokenCalls.readOAuth(response, previous: previous, jar: cookieJar, now: options.now())
        }
        switch grantKind {
        case .clientCredentials:
            if let token = previous?.refreshToken {
                do { return try await grant(.refreshToken(token), .refresh) } catch let e as AuthError where e.code == .loginFailed {}
            }
            return try await grant(.clientCredentials, .token)
        case .authorizationCode:
            if let token = previous?.refreshToken, !token.isEmpty {
                do { return try await grant(.refreshToken(token), .refresh) } catch let e as AuthError where e.code == .loginFailed {}
            }
            let authorizationURL = try endpoints.authorization.map { try resolver.resolve($0, location: "auth authorizationUrl") }
            guard let authorizationURL else { throw AuthError(.invalidFlow, "authorization_code needs authorizationUrl (or issuer)") }
            let (code, redirectURI, verifier) = try await signInInBrowser(s, authorizationURL: authorizationURL,
                                                                         resolver: resolver, onEvent)
            return try await grant(.authorizationCode(code: code, redirectURI: redirectURI, verifier: verifier), .token)
        case .refreshToken:
            // The last issued refresh token first, then the configured one.
            let configured = try s.refreshToken.map { try resolver.resolve($0, location: "auth refreshToken") }
            var candidates: [(String, AuthExchange.Kind)] = []
            if let t = previous?.refreshToken, !t.isEmpty { candidates.append((t, .refresh)) }
            if let t = configured, !t.isEmpty, t != previous?.refreshToken { candidates.append((t, .token)) }
            guard !candidates.isEmpty else { throw AuthError(.invalidFlow, "the refresh_token grant needs refreshToken") }
            var last: AuthError?
            for (token, kind) in candidates {
                do { return try await grant(.refreshToken(token), kind) } catch let e as AuthError where e.code == .loginFailed { last = e }
            }
            throw AuthError(.refreshFailed, last?.message ?? "refresh failed", response: last?.response,
                            oauthError: last?.oauthError, oauthErrorDescription: last?.oauthErrorDescription)
        }
    }

    /// The authorize and token URL templates: the configured ones, the rest from the issuer's discovery document
    /// (read once per session).
    private func endpoints(_ s: OAuth2Settings, resolver: VariableResolver, needsAuthorization: Bool,
                           exchanges: inout [AuthExchange], _ onEvent: @escaping @Sendable (AuthEvent) -> Void) async throws
        -> (authorization: String?, token: String?) {
        let authorization = s.authorizationURL.flatMap { $0.isEmpty ? nil : $0 }
        let token = s.tokenURL.flatMap { $0.isEmpty ? nil : $0 }
        guard let issuerTemplate = s.issuer, !issuerTemplate.isEmpty,
              token == nil || (needsAuthorization && authorization == nil) else { return (authorization, token) }
        let url = TokenCalls.discoveryURL(issuer: try resolver.resolve(issuerTemplate, location: "auth issuer"))
        if discovered[url] == nil {
            let request = ResolvedRequest(method: "GET", url: url, headers: [HTTPHeader("Accept", "application/json")], body: .none)
            let response = try await call(.discovery, request, exchanges: &exchanges, onEvent, failure: .discoveryFailed)
            discovered[url] = try TokenCalls.readDiscovery(response)
        }
        let found = discovered[url] ?? (nil, nil)
        let result = (authorization ?? found.authorization, token ?? found.token)
        if result.1 == nil { throw AuthError(.discoveryFailed, "the discovery document at \(url) has no token_endpoint") }
        if needsAuthorization, result.0 == nil {
            throw AuthError(.discoveryFailed, "the discovery document at \(url) has no authorization_endpoint")
        }
        return result
    }

    /// Opens the authorize URL through ``AuthSessionOptions/openURL`` and waits for the redirect on a loopback
    /// listener. Returns the code, the exact `redirect_uri` sent and the PKCE verifier.
    private func signInInBrowser(_ s: OAuth2Settings, authorizationURL: String, resolver: VariableResolver,
                                 _ onEvent: @escaping @Sendable (AuthEvent) -> Void) async throws
        -> (code: String, redirectURI: String, verifier: String?) {
        guard let openURL = options.openURL else {
            throw AuthError(.browserUnavailable, "this sign-in needs a browser (OAuth 2 authorization code), "
                + "which is not available here")
        }
        var fixed: (uri: String, port: Int, path: String)?
        if let template = s.redirectURI, !template.isEmpty {
            let uri = try resolver.resolve(template, location: "auth redirectUri")
            guard let parsed = OAuth2Redirect.parse(uri) else {
                throw AuthError(.invalidFlow, "redirectUri '\(uri)' is not a loopback redirect such as http://127.0.0.1:53682/callback")
            }
            fixed = (uri, parsed.port, parsed.path)
        }
        let listener: LoopbackListener
        do {
            listener = try await LoopbackListener.start(port: fixed?.port ?? 0, path: fixed?.path ?? AuthorizationCode.defaultPath)
        } catch {
            throw AuthError(.invalidFlow, "cannot listen for the sign-in redirect on 127.0.0.1:\(fixed?.port ?? 0): \(error)")
        }
        defer { listener.close() }
        let redirectURI = fixed?.uri ?? "http://127.0.0.1:\(listener.port)\(listener.path)"
        let pkce = s.pkce ? PKCE(bytes: options.randomBytes(32)) : nil
        let state = Base64URL.encode(options.randomBytes(16))
        let text = try AuthorizationCode.authorizeURL(s, authorizationURL: authorizationURL, redirectURI: redirectURI,
                                                      state: state, pkce: pkce, resolver: resolver)
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw AuthError(.invalidFlow, "authorizationUrl '\(text)' is not an http or https URL")
        }
        onEvent(.awaitingBrowser(url))
        do {
            try await openURL(url)
        } catch {
            if error is CancellationError || Task.isCancelled { throw AuthError(.cancelled, "the sign-in was cancelled") }
            throw AuthError(.browserUnavailable, "the browser could not be opened: \(error)")
        }
        let query: [URLQueryItem]
        do {
            query = try await listener.wait(timeout: options.authorizationTimeout)
        } catch LoopbackListener.Failure.timedOut {
            throw AuthError(.timedOut, "the browser sign-in did not finish within \(Int(options.authorizationTimeout.seconds)) s")
        } catch {
            throw AuthError(.cancelled, "the sign-in was cancelled")
        }
        let code = try AuthorizationCode.code(from: query, expectedState: state)
        return (code, redirectURI, pkce?.verifier)
    }

    /// One login, refresh, token or discovery call. Non-2xx throws `failure` (default
    /// ``AuthError/Code/loginFailed``) with the OAuth 2 error of the response.
    private func call(_ kind: AuthExchange.Kind, _ request: ResolvedRequest, exchanges: inout [AuthExchange],
                      _ onEvent: @escaping @Sendable (AuthEvent) -> Void, failure: AuthError.Code = .loginFailed) async throws
        -> ResponseRecord {
        var opts = options.transportOptions
        opts.cookieJar = cookieJar
        if let identity = key.identity { opts.identity = identity }
        onEvent(.loginStarted(kind))
        let response = try await transport.send(request, options: opts, onEvent: { _ in })
        let exchange = AuthExchange(kind: kind, response: response)
        exchanges.append(exchange)
        onEvent(.loginFinished(exchange))
        guard (200..<300).contains(response.status) else {
            let what = kind == .login ? "login" : "\(kind.rawValue) call"
            let (error, description) = TokenCalls.oauthError(response)
            throw AuthError(failure, TokenCalls.failureMessage(what, response), response: response,
                            oauthError: error, oauthErrorDescription: description)
        }
        return response
    }

    // MARK: Cache

    private func cacheKey(_ k: String) -> SecretKey {
        .authCache(collection: key.source, environment: key.environment, identity: key.identity, flowKey: k)
    }

    private func loadCache(_ k: String) {
        guard options.cacheTokens, !cacheChecked.contains(k) else { return }
        cacheChecked.insert(k)
        guard states[k] == nil, let text = try? secrets.secret(for: cacheKey(k)),
              let state = try? Self.decoder.decode(TokenState.self, from: Data(text.utf8)) else { return }
        states[k] = state
        if !state.cookies.isEmpty { cookieJar.insert(state.cookies) }
    }

    private func saveCache(_ k: String, _ state: TokenState) {
        cacheChecked.insert(k)
        guard options.cacheTokens, let data = try? Self.encoder.encode(state), let text = String(data: data, encoding: .utf8) else {
            return
        }
        // A read-only store (CI) keeps tokens in memory only.
        try? secrets.setSecret(text, for: cacheKey(k))
    }

    private static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .secondsSince1970
        return e
    }()

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }()

    static func placement(_ flow: Auth) -> TokenPlacement {
        switch flow {
        case .login(let f): f.apply
        case .oauth2(let s): s.apply
        default: .cookieJar
        }
    }
}

/// One ``AuthSession`` per key.
public actor AuthSessions {
    public nonisolated let transport: HTTPTransport
    public nonisolated let secrets: SecretStore
    public nonisolated let options: AuthSessionOptions
    private var sessions: [AuthSessionKey: AuthSession] = [:]

    public init(transport: HTTPTransport, secrets: SecretStore, options: AuthSessionOptions = .init()) {
        self.transport = transport
        self.secrets = secrets
        self.options = options
    }

    /// The session for `key`, created on first use.
    public func session(for key: AuthSessionKey) -> AuthSession {
        if let s = sessions[key] { return s }
        let s = AuthSession(key: key, transport: transport, secrets: secrets, options: options)
        sessions[key] = s
        return s
    }

    /// Forgets every session in memory (cookies and tokens). Cached tokens stay in the secret store.
    public func removeAll() {
        sessions.removeAll()
    }
}

/// Sends a collection request as an identity: resolves it with the identity's variables, picks the session and sends.
public struct AuthenticatedSender: Sendable {
    public let sessions: AuthSessions
    public let secrets: SecretStore

    public init(sessions: AuthSessions, secrets: SecretStore) {
        self.sessions = sessions
        self.secrets = secrets
    }

    /// - Parameter identity: nil uses the environment's `defaultIdentity`, else no identity. A name the environment
    ///   does not define fails with ``AuthError/Code/unknownIdentity``.
    public func send(_ request: Request, folders: [Folder], collection: SpeclyCollection, environment: Environment?,
                     identity: String?, options: TransportOptions = TransportOptions(),
                     onEvent: @escaping @Sendable (AuthEvent) -> Void = { _ in }) async throws -> AuthorizedResponse {
        var chosen: Identity?
        if let name = identity ?? environment?.defaultIdentity {
            guard let found = environment?.identity(named: name) else {
                throw AuthError(.unknownIdentity, "no identity named '\(name)' in environment '\(environment?.name ?? "")'")
            }
            chosen = found
        }
        let resolver = VariableResolver(request: request, folders: folders, collection: collection, environment: environment,
                                        identity: chosen, secrets: secrets)
        let resolved = try resolver.resolveRequestDeferringSessionAuth(request, folders: folders, collection: collection)
        let key = AuthSessionKey(source: collection.secretScope, environment: environment?.name, identity: chosen?.name)
        let session = await sessions.session(for: key)
        return try await session.send(resolved.request, flow: resolved.sessionAuth, resolver: resolver, options: options,
                                      onEvent: onEvent)
    }
}
