// `specly dev-auth-server`: a local server with every kind of auth Specly supports, for live checks.
// Hidden from help. Binds the loopback addresses only (127.0.0.1 and ::1). Fixed test credentials; see the dev auth server section of the round 4 report.
import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1

/// The dev server's state: users, tokens and sessions. Thread-safe.
final class DevAuthState: @unchecked Sendable {
    struct Token { var user: String; var scope: String?; var expires: Date }

    static let users = ["admin@specly.dev": "admin-pass", "member@specly.dev": "member-pass"]
    static let shortNames = ["admin": "admin@specly.dev", "member": "member@specly.dev"]
    static let apiKeys = ["specly-dev-key": "admin@specly.dev", "specly-member-key": "member@specly.dev"]
    static let clients = ["specly-cli": "cli-secret"]
    static let specBasic = ("spec", "spec-pass")
    /// A refresh token that is always accepted by `/oauth/token` (multi-use), for CI-style refresh_token grants.
    static let seedRefreshToken = "specly-dev-refresh"
    static let sessionCookie = "specly.session_token"

    let port: Int
    let tokenTTL: TimeInterval
    /// Authorization codes (`/oauth/authorize`).
    let codes = DevAuthCodes()
    private let lock = NSLock()
    private var access: [String: Token] = [:]
    private var refresh: [String: (user: String, scope: String?)] = [:]
    private var sessions: [String: String] = [:]

    init(port: Int, tokenTTL: TimeInterval) {
        self.port = port
        self.tokenTTL = tokenTTL
    }

    private func newToken(_ prefix: String) -> String { prefix + "-" + UUID().uuidString.lowercased().prefix(18) }

    func issue(user: String, scope: String?, withRefresh: Bool) -> (access: String, refresh: String?) {
        lock.withLock {
            let a = newToken("at")
            access[a] = Token(user: user, scope: scope, expires: Date().addingTimeInterval(tokenTTL))
            guard withRefresh else { return (a, nil) }
            let r = newToken("rt")
            refresh[r] = (user, scope)
            return (a, r)
        }
    }

    /// Single use: the token is consumed.
    func consumeRefresh(_ token: String) -> (user: String, scope: String?)? {
        lock.withLock {
            if token == Self.seedRefreshToken { return ("admin@specly.dev", "items:read") }
            return refresh.removeValue(forKey: token)
        }
    }

    func user(forAccess token: String) -> Token? {
        lock.withLock {
            guard let t = access[token] else { return nil }
            if t.expires < Date() { access[token] = nil; return nil }
            return t
        }
    }

    func newSession(user: String) -> String {
        lock.withLock {
            let s = newToken("sess")
            sessions[s] = user
            return s
        }
    }

    func user(forSession id: String) -> String? { lock.withLock { sessions[id] } }

    /// Invalidates one access token (its refresh token stays valid). True when it existed.
    func revoke(_ token: String) -> Bool { lock.withLock { access.removeValue(forKey: token) != nil } }

    /// Invalidates every access token and cookie session (of one user, or everyone). Refresh tokens stay valid.
    func revokeAll(user: String?) -> (tokens: Int, sessions: Int) {
        lock.withLock {
            let tokens = access.filter { user == nil || $0.value.user == user }.map(\.key)
            for t in tokens { access[t] = nil }
            let ended = sessions.filter { user == nil || $0.value == user }.map(\.key)
            for sid in ended { sessions[sid] = nil }
            return (tokens.count, ended.count)
        }
    }
    func endSession(_ id: String) { lock.withLock { _ = sessions.removeValue(forKey: id) } }
}

struct DevRequest {
    var method: String
    var path: String
    var query: [String: String]
    var headers: HTTPHeaders
    var body: Data

    var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }

    var form: [String: String] {
        var out: [String: String] = [:]
        for pair in String(decoding: body, as: UTF8.self).split(separator: "&") {
            let kv = pair.split(separator: "=", maxSplits: 1).map {
                String($0).replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String($0)
            }
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    func cookie(_ name: String) -> String? {
        for header in headers["Cookie"] {
            for pair in header.split(separator: ";") {
                let kv = pair.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if kv.count == 2 && kv[0] == name { return kv[1] }
            }
        }
        return nil
    }

    /// `(user, password)` from `Authorization: Basic`.
    var basic: (String, String)? {
        guard let h = headers.first(name: "Authorization"), h.lowercased().hasPrefix("basic "),
              let data = Data(base64Encoded: String(h.dropFirst(6))) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let dec = { (s: Substring) in String(s).removingPercentEncoding ?? String(s) }
        return (dec(text[..<colon]), dec(text[text.index(after: colon)...]))
    }

    var bearer: String? {
        guard let h = headers.first(name: "Authorization"), h.lowercased().hasPrefix("bearer ") else { return nil }
        return String(h.dropFirst(7)).trimmingCharacters(in: .whitespaces)
    }
}

struct DevReply {
    var status: HTTPResponseStatus
    var headers: [(String, String)] = []
    var body: Data = Data()

    static func json(_ status: HTTPResponseStatus, _ object: Any, headers: [(String, String)] = []) -> DevReply {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted])) ?? Data()
        return DevReply(status: status, headers: [("Content-Type", "application/json")] + headers, body: data)
    }

    static func unauthorized(_ challenge: String, _ message: String) -> DevReply {
        json(.unauthorized, ["error": "unauthorized", "message": message], headers: [("WWW-Authenticate", challenge)])
    }
}

enum DevAuthRoutes {
    static func handle(_ r: DevRequest, _ s: DevAuthState) -> DevReply {
        let base = "http://localhost:\(s.port)"
        switch (r.method, r.path) {
        case ("GET", "/"):
            return .json(.ok, ["name": "specly dev auth server", "spec": "\(base)/openapi.json"])
        case ("GET", "/openapi.json"):
            return .json(.ok, spec(base))
        case ("GET", "/private/openapi.json"):
            guard let (u, p) = r.basic, u == DevAuthState.specBasic.0, p == DevAuthState.specBasic.1 else {
                return .unauthorized("Basic realm=\"specly-spec\"", "this spec needs Basic auth")
            }
            return .json(.ok, spec(base))
        case ("GET", "/.well-known/openid-configuration"):
            return .json(.ok, [
                "issuer": base,
                "authorization_endpoint": "\(base)/oauth/authorize",
                "token_endpoint": "\(base)/oauth/token",
                "grant_types_supported": ["client_credentials", "authorization_code", "refresh_token"],
                "response_types_supported": ["code"],
                "code_challenge_methods_supported": ["S256"],
                "token_endpoint_auth_methods_supported": ["client_secret_basic", "client_secret_post", "none"],
                "scopes_supported": ["items:read", "items:write"],
            ])
        case ("POST", "/auth/login"):
            let body = r.json ?? [:]
            guard let user = login(body["username"] as? String ?? body["email"] as? String, body["password"] as? String) else {
                return .json(.unauthorized, ["error": "invalid_credentials"])
            }
            let t = s.issue(user: user, scope: nil, withRefresh: true)
            return .json(.ok, ["accessToken": t.access, "refreshToken": t.refresh ?? "", "expiresIn": Int(s.tokenTTL),
                               "tokenType": "Bearer", "user": ["email": user]])
        case ("POST", "/auth/refresh"):
            guard let token = r.json?["refreshToken"] as? String, let grant = s.consumeRefresh(token) else {
                return .json(.unauthorized, ["error": "invalid_refresh_token"])
            }
            let t = s.issue(user: grant.user, scope: grant.scope, withRefresh: true)
            return .json(.ok, ["accessToken": t.access, "refreshToken": t.refresh ?? "", "expiresIn": Int(s.tokenTTL),
                               "tokenType": "Bearer"])
        case ("GET", "/oauth/authorize"), ("POST", "/oauth/authorize"):
            return authorize(r, s)
        case ("POST", "/oauth/token"):
            return token(r, s)
        case ("POST", "/auth/revoke"):
            // The token from the body ({"accessToken"} or {"token"}), else the bearer token of this request.
            let body = r.json ?? [:]
            guard let t = body["accessToken"] as? String ?? body["token"] as? String ?? r.bearer else {
                return .json(.badRequest, ["error": "send {\"accessToken\": ...} or Authorization: Bearer"])
            }
            return .json(.ok, ["revoked": s.revoke(t) ? 1 : 0])
        case ("POST", "/auth/revoke-all"):
            let user = (r.json?["user"] as? String).map { DevAuthState.shortNames[$0] ?? $0 }
            let n = s.revokeAll(user: user)
            return .json(.ok, ["revokedTokens": n.tokens, "endedSessions": n.sessions])
        case ("POST", "/api/auth/sign-in/email"):
            let allowed = ["http://localhost:\(s.port)", "http://127.0.0.1:\(s.port)"]
            guard let origin = r.headers.first(name: "Origin"), allowed.contains(origin) else {
                return .json(.forbidden, ["error": "invalid_origin", "message": "Origin must be one of \(allowed)"])
            }
            let body = r.json ?? [:]
            guard let user = login(body["email"] as? String, body["password"] as? String) else {
                return .json(.unauthorized, ["error": "invalid_credentials"])
            }
            let sid = s.newSession(user: user)
            return .json(.ok, ["user": ["email": user]], headers: [
                ("Set-Cookie", "\(DevAuthState.sessionCookie)=\(sid); Path=/; HttpOnly; SameSite=Lax; Max-Age=3600"),
            ])
        case ("POST", "/api/auth/sign-out"):
            if let sid = r.cookie(DevAuthState.sessionCookie) { s.endSession(sid) }
            return .json(.ok, ["ok": true], headers: [("Set-Cookie", "\(DevAuthState.sessionCookie)=; Path=/; Max-Age=0")])
        case ("GET", "/api/me"), ("GET", "/api/items"), ("GET", "/api/admin/stats"):
            guard let (user, via) = authenticate(r, s) else {
                return .unauthorized("Bearer realm=\"specly-dev\"", "send a bearer token, X-API-Key, Basic or the session cookie")
            }
            switch r.path {
            case "/api/me": return .json(.ok, ["email": user, "via": via])
            case "/api/items":
                return .json(.ok, [["id": 1, "name": "Kettle", "owner": user], ["id": 2, "name": "Teapot", "owner": user]])
            default:
                guard user == "admin@specly.dev" else { return .json(.forbidden, ["error": "admin only"]) }
                return .json(.ok, ["users": 2, "items": 2])
            }
        default:
            return .json(.notFound, ["error": "not found", "path": r.path])
        }
    }

    /// `POST /api/upload`, after the whole body went through `sink`: auth like `/api/items`, then an echo of what
    /// arrived (per part for multipart: name, filename, content type, size, sha256).
    static func upload(_ r: DevRequest, _ s: DevAuthState, _ sink: inout DevUploadSink) -> DevReply {
        guard let (user, via) = authenticate(r, s) else {
            return .unauthorized("Bearer realm=\"specly-dev\"", "send a bearer token, X-API-Key, Basic or the session cookie")
        }
        var echo = sink.finish()
        echo["user"] = user
        echo["via"] = via
        if echo["error"] != nil { return .json(.badRequest, echo) }
        return .json(.ok, echo)
    }

    static func login(_ name: String?, _ password: String?) -> String? {
        guard let name, let password else { return nil }
        let email = DevAuthState.shortNames[name] ?? name
        return DevAuthState.users[email] == password ? email : nil
    }

    /// `(user, how)` from a bearer token, `X-API-Key`, Basic, or the session cookie.
    static func authenticate(_ r: DevRequest, _ s: DevAuthState) -> (String, String)? {
        if let t = r.bearer ?? r.query["access_token"], let token = s.user(forAccess: t) { return (token.user, "bearer") }
        if let key = r.headers.first(name: "X-API-Key"), let user = DevAuthState.apiKeys[key] { return (user, "apiKey") }
        if let (u, p) = r.basic, let user = login(u, p) { return (user, "basic") }
        if let sid = r.cookie(DevAuthState.sessionCookie), let user = s.user(forSession: sid) { return (user, "cookie") }
        return nil
    }

    static func token(_ r: DevRequest, _ s: DevAuthState) -> DevReply {
        let form = r.form
        var clientID = form["client_id"]
        var secret = form["client_secret"]
        if let (u, p) = r.basic { clientID = u; secret = p }
        // A public client sends only client_id, and may use the code and refresh grants.
        let isPublic = clientID.map(publicClients.contains) == true && (secret ?? "").isEmpty
            && form["grant_type"] != "client_credentials"
        guard let clientID, isPublic || DevAuthState.clients[clientID].map({ $0 == secret }) == true else {
            return .json(.unauthorized, ["error": "invalid_client"], headers: [("WWW-Authenticate", "Basic realm=\"oauth\"")])
        }
        let scope = form["scope"]
        switch form["grant_type"] {
        case "authorization_code":
            return exchangeCode(form, client: clientID, s)
        case "client_credentials":
            let t = s.issue(user: "client:\(clientID)", scope: scope, withRefresh: false)
            return .json(.ok, ["access_token": t.access, "token_type": "Bearer", "expires_in": Int(s.tokenTTL),
                               "scope": scope ?? "items:read"])
        case "refresh_token":
            guard let rt = form["refresh_token"], let grant = s.consumeRefresh(rt) else {
                return .json(.badRequest, ["error": "invalid_grant", "error_description": "unknown or used refresh token"])
            }
            let t = s.issue(user: grant.user, scope: grant.scope, withRefresh: true)
            return .json(.ok, ["access_token": t.access, "token_type": "Bearer", "expires_in": Int(s.tokenTTL),
                               "refresh_token": t.refresh ?? "", "scope": grant.scope ?? "items:read"])
        default:
            return .json(.badRequest, ["error": "unsupported_grant_type"])
        }
    }

    static func spec(_ base: String) -> [String: Any] {
        let secured: [[String: [String]]] = [["bearerLogin": []], ["apiKey": []], ["basic": []], ["oauth2": ["items:read"]],
                                             ["cookieSession": []]]
        func get(_ summary: String, _ id: String) -> [String: Any] {
            ["get": ["summary": summary, "operationId": id, "security": secured,
                     "responses": ["200": ["description": "OK"], "401": ["description": "Not signed in"]]]]
        }
        return [
            "openapi": "3.1.0",
            "info": ["title": "Specly dev auth server", "version": "1.0.0",
                     "description": "Local server for live auth checks. Access tokens expire quickly so refresh is visible."],
            "servers": [["url": base]],
            "paths": [
                "/auth/login": ["post": [
                    "summary": "Log in", "operationId": "login", "security": [] as [Any],
                    "requestBody": ["required": true, "content": ["application/json": ["schema": [
                        "type": "object", "required": ["username", "password"],
                        "properties": ["username": ["type": "string"], "password": ["type": "string", "format": "password"]],
                    ]]]],
                    "responses": ["200": ["description": "Tokens", "content": ["application/json": ["schema": [
                        "type": "object",
                        "properties": ["accessToken": ["type": "string"], "refreshToken": ["type": "string"],
                                       "expiresIn": ["type": "integer"], "tokenType": ["type": "string"]],
                    ]]]], "401": ["description": "Wrong credentials"]],
                ]],
                "/auth/refresh": ["post": [
                    "summary": "Refresh", "operationId": "refresh", "security": [] as [Any],
                    "requestBody": ["required": true, "content": ["application/json": ["schema": [
                        "type": "object", "required": ["refreshToken"], "properties": ["refreshToken": ["type": "string"]],
                    ]]]],
                    "responses": ["200": ["description": "New tokens"], "401": ["description": "Unknown or used refresh token"]],
                ]],
                "/auth/revoke": ["post": [
                    "summary": "Dev only: invalidate one access token (refresh token stays valid)", "operationId": "revoke",
                    "security": [] as [Any],
                    "requestBody": ["content": ["application/json": ["schema": [
                        "type": "object", "properties": ["accessToken": ["type": "string"]],
                    ]]]],
                    "responses": ["200": ["description": "{revoked: 0 or 1}"]],
                ]],
                "/auth/revoke-all": ["post": [
                    "summary": "Dev only: invalidate every access token and cookie session (optionally of one user)",
                    "operationId": "revokeAll", "security": [] as [Any],
                    "requestBody": ["content": ["application/json": ["schema": [
                        "type": "object", "properties": ["user": ["type": "string"]],
                    ]]]],
                    "responses": ["200": ["description": "{revokedTokens, endedSessions}"]],
                ]],
                "/api/auth/sign-in/email": ["post": [
                    "summary": "Cookie session sign-in (Better Auth style)", "operationId": "signInEmail", "security": [] as [Any],
                    "requestBody": ["required": true, "content": ["application/json": ["schema": [
                        "type": "object", "required": ["email", "password"],
                        "properties": ["email": ["type": "string", "format": "email"], "password": ["type": "string"]],
                    ]]]],
                    "responses": ["200": ["description": "Signed in, session cookie set"], "403": ["description": "Wrong Origin"]],
                ]],
                "/api/upload": ["post": [
                    "summary": "Upload echo: per part name, filename, content type, size and sha256",
                    "operationId": "upload", "security": secured,
                    "requestBody": ["required": true, "content": [
                        "multipart/form-data": [
                            "schema": [
                                "type": "object", "required": ["title", "file"],
                                "properties": [
                                    "title": ["type": "string", "description": "A text part"],
                                    "file": ["type": "string", "format": "binary", "description": "A file part"],
                                ],
                            ],
                            "encoding": ["file": ["contentType": "application/octet-stream"]],
                        ],
                        "application/octet-stream": ["schema": ["type": "string", "format": "binary"]],
                    ]],
                    "responses": [
                        "200": ["description": "What arrived", "content": ["application/json": ["schema": [
                            "type": "object",
                            "properties": [
                                "user": ["type": "string"], "via": ["type": "string"],
                                "contentType": ["type": ["string", "null"]], "size": ["type": "integer"],
                                "sha256": ["type": "string"],
                                "parts": ["type": "array", "items": ["type": "object", "properties": [
                                    "name": ["type": ["string", "null"]], "filename": ["type": "string"],
                                    "contentType": ["type": "string"], "size": ["type": "integer"], "sha256": ["type": "string"],
                                ]]],
                            ],
                        ]]]],
                        "400": ["description": "Malformed multipart body"],
                        "401": ["description": "Not signed in"],
                    ],
                ]],
                "/oauth/authorize": ["get": [
                    "summary": "OAuth 2 authorization code: the login form (loopback redirect_uri only, PKCE S256 required "
                        + "for the public client specly-desktop)",
                    "operationId": "authorize", "security": [] as [Any],
                    "parameters": [
                        ["name": "response_type", "in": "query", "required": true, "schema": ["const": "code"]],
                        ["name": "client_id", "in": "query", "required": true, "schema": ["type": "string"]],
                        ["name": "redirect_uri", "in": "query", "required": true, "schema": ["type": "string", "format": "uri"]],
                        ["name": "scope", "in": "query", "schema": ["type": "string"]],
                        ["name": "state", "in": "query", "schema": ["type": "string"]],
                        ["name": "code_challenge", "in": "query", "schema": ["type": "string"]],
                        ["name": "code_challenge_method", "in": "query", "schema": ["const": "S256"]],
                    ] as [Any],
                    "responses": ["200": ["description": "Login form (HTML)"], "302": ["description": "Back to redirect_uri"],
                                  "400": ["description": "Unknown client or a redirect_uri that is not loopback"]],
                ], "post": [
                    "summary": "OAuth 2 authorization code: submit the login form; redirects with code or error",
                    "operationId": "authorizeSubmit", "security": [] as [Any],
                    "requestBody": ["required": true, "content": ["application/x-www-form-urlencoded": ["schema": [
                        "type": "object",
                        "properties": ["username": ["type": "string"], "password": ["type": "string"],
                                       "action": ["enum": ["allow", "deny"]]],
                    ]]]],
                    "responses": ["302": ["description": "Back to redirect_uri with code, or error=access_denied"],
                                  "401": ["description": "Wrong credentials, the form again"]],
                ]],
                "/api/me": get("Who am I", "getMe"),
                "/api/items": get("List items", "listItems"),
                "/api/admin/stats": get("Admin only", "getAdminStats"),
            ],
            "components": ["securitySchemes": [
                "bearerLogin": ["type": "http", "scheme": "bearer", "bearerFormat": "opaque",
                                "description": "Token from POST /auth/login ($.accessToken, refresh via POST /auth/refresh)."],
                "apiKey": ["type": "apiKey", "in": "header", "name": "X-API-Key"],
                "basic": ["type": "http", "scheme": "basic"],
                "oauth2": ["type": "oauth2", "flows": [
                    "clientCredentials": [
                        "tokenUrl": "\(base)/oauth/token", "scopes": ["items:read": "Read items", "items:write": "Write items"],
                    ],
                    "authorizationCode": [
                        "authorizationUrl": "\(base)/oauth/authorize", "tokenUrl": "\(base)/oauth/token",
                        "scopes": ["items:read": "Read items", "items:write": "Write items"],
                    ],
                ]],
                "openId": ["type": "openIdConnect", "openIdConnectUrl": "\(base)/.well-known/openid-configuration"],
                "cookieSession": ["type": "apiKey", "in": "cookie", "name": DevAuthState.sessionCookie],
            ]],
        ]
    }
}

/// Collects one request and answers it.
final class DevAuthHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let state: DevAuthState
    private var head: HTTPRequestHead?
    private var body = Data()
    /// For `POST /api/upload`: the body is read through this, never kept.
    private var upload: DevUploadSink?

    init(state: DevAuthState) { self.state = state }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let h):
            head = h
            body = Data()
            let path = URLComponents(string: "http://localhost" + h.uri)?.path
            upload = h.method == .POST && path == "/api/upload"
                ? DevUploadSink(contentType: h.headers.first(name: "Content-Type")) : nil
        case .body(let buffer):
            if upload != nil {
                upload?.add(Array(buffer.readableBytesView))
            } else {
                body.append(contentsOf: buffer.readableBytesView)
            }
        case .end:
            guard let head else { return }
            let components = URLComponents(string: "http://localhost" + head.uri)
            var query: [String: String] = [:]
            for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
            let request = DevRequest(method: head.method.rawValue, path: components?.path ?? head.uri, query: query,
                                     headers: head.headers, body: body)
            let reply: DevReply
            if var sink = upload {
                reply = DevAuthRoutes.upload(request, state, &sink)
                upload = nil
            } else {
                reply = DevAuthRoutes.handle(request, state)
            }
            DevAuthServer.log("\(head.method.rawValue) \(head.uri) -> \(reply.status.code)")
            var headers = HTTPHeaders(reply.headers)
            headers.add(name: "Content-Length", value: String(reply.body.count))
            context.write(wrapOutboundOut(.head(HTTPResponseHead(version: head.version, status: reply.status, headers: headers))),
                          promise: nil)
            context.write(wrapOutboundOut(.body(.byteBuffer(context.channel.allocator.buffer(bytes: reply.body)))), promise: nil)
            context.writeAndFlush(wrapOutboundOut(.end(nil)), promise: nil)
            self.head = nil
        }
    }
}

enum DevAuthServer {
    /// One unbuffered line on standard output, so the request log shows up at once when piped.
    static func log(_ line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }

    /// Runs until the process is stopped.
    static func run(arguments: [String]) throws {
        var port = 18090
        var ttl: TimeInterval = 30
        var i = 0
        while i < arguments.count {
            switch arguments[i] {
            case "--port" where i + 1 < arguments.count: port = Int(arguments[i + 1]) ?? port; i += 1
            case "--token-ttl" where i + 1 < arguments.count: ttl = TimeInterval(arguments[i + 1]) ?? ttl; i += 1
            default: break
            }
            i += 1
        }
        let state = DevAuthState(port: port, tokenTTL: ttl)
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        let bootstrap = ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    try ch.pipeline.syncOperations.configureHTTPServerPipeline()
                    try ch.pipeline.syncOperations.addHandler(DevAuthHandler(state: state))
                }
            }
        // Loopback only, both families: `localhost` resolves to ::1 first on macOS.
        let channel = try bootstrap.bind(host: "127.0.0.1", port: port).wait()
        let channel6 = try? bootstrap.bind(host: "::1", port: port).wait()
        log("specly dev auth server on http://localhost:\(port) (loopback only\(channel6 == nil ? ", IPv4" : "")), "
            + "access tokens expire after \(Int(ttl)) s")
        log("spec: http://localhost:\(port)/openapi.json")
        try channel.closeFuture.wait()
    }
}
