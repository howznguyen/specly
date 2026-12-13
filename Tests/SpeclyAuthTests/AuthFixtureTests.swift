import Foundation
import Testing
import Yams
import SpeclyCore
import SpeclyHTTP
import SpeclyAuth
import SpeclyTestSupport

// Runs fixtures/auth/*.yaml over a scripted transport. The schema is in fixtures/auth/README.md.

// MARK: Case file

struct AuthCase: Decodable {
    struct Reply: Decodable {
        var status: Int
        var headers: [HTTPHeader]?
        /// A JSON body (Content-Type: application/json is added).
        var json: YAMLJSON?
        var body: String?
        var delayMs: Int?
    }

    struct Step: Decodable {
        var advance: Double?
        var `as`: String?
        var concurrent: Int?
        var request: ResolvedRequest?
        /// A request path in `collection`, sent through AuthenticatedSender (identity `as`, else the default identity).
        var send: String?
        /// `login`, `invalidate` or `logout` instead of a request.
        var action: String?
        var expect: StepExpect?
    }

    struct StepExpect: Decodable {
        var status: Int?
        var resent: Bool?
        var unauthorizedAfterResend: Bool?
        var authExchanges: [String]?
        /// The session's events for this send, in order (single sends only): `loginStarted:<kind>`,
        /// `loginFinished:<kind>`, `unauthorizedResend`, `upload:<sent>/<total>`. Other transport events are left out.
        var events: [String]?
        var error: String?
        var errorStatus: Int?
        /// The OAuth 2 `error` the AuthError carries.
        var oauthError: String?
    }

    /// What the scripted browser does with one authorize URL (``AuthSessionOptions/openURL``).
    struct BrowserStep: Decodable {
        /// The authorize URL expected, with `{{port}}` for the listener's port.
        var expectAuthorizeUrl: String?
        /// Paths requested on the listener before the redirect (they get 404 and the sign-in keeps waiting).
        var stray: [String]?
        /// The redirect's query, `{{state}}` being the authorize URL's state. Absent: the browser does nothing.
        var redirectQuery: String?
        /// Calls ``AuthSession/cancelAuthorization()`` instead.
        var cancel: Bool?
        /// `openURL` throws instead.
        var fail: Bool?
    }

    struct StateExpect: Decodable {
        var accessToken: String?
        var refreshToken: String?
        var tokenType: String?
        var scope: String?
        /// Unix seconds, or -1 for "no expiry".
        var expiresAt: Double?
        var cookies: [String]?
    }

    struct CacheExpect: Decodable {
        var key: SecretKey
        var state: StateExpect?
        /// True: the key must not be in the store.
        var absent: Bool?
    }

    var description: String?
    /// A collection folder relative to fixtures/collection/, for `send` steps; `collectionEnvironment` names its environment.
    var collection: String?
    var collectionEnvironment: String?
    var source: String?
    var environment: Environment?
    var identities: [Identity]?
    var secrets: [String: String]?
    var now: Double
    var expirySkew: Double?
    var cacheTokens: Bool?
    var flow: Auth?
    var flowKey: String?
    /// TokenState JSON (dates as unix seconds) stored under the flow's cache key before the first step.
    var cache: [String: YAMLJSON]?
    var routes: [String: [Reply]]
    /// One entry per browser sign-in, in order. Absent: no `openURL` (no browser).
    var browser: [BrowserStep]?
    /// Hex byte strings returned in order by `randomBytes` (PKCE verifier, then state).
    var random: [String]?
    var authorizationTimeoutMs: Int?
    var steps: [Step]
    var expectRequests: [YAMLJSON]?
    var expectState: [String: StateExpect]?
    var expectCache: [CacheExpect]?
}

/// Any YAML value, kept as a JSON-compatible tree for comparison.
struct YAMLJSON: Decodable, @unchecked Sendable {
    var value: Any

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { value = NSNull() }
        else if let b = try? c.decode(Bool.self) { value = b }
        else if let i = try? c.decode(Int.self) { value = i }
        else if let d = try? c.decode(Double.self) { value = d }
        else if let s = try? c.decode(String.self) { value = s }
        else if let a = try? c.decode([YAMLJSON].self) { value = a.map(\.value) }
        else { value = try c.decode([String: YAMLJSON].self).mapValues(\.value) }
    }

    var data: Data { (try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed])) ?? Data() }
}

func canonical(_ object: Any) -> String {
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted, .fragmentsAllowed])) ?? Data()
    return String(decoding: data, as: UTF8.self)
}

// MARK: Scripted transport

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ unix: Double) { current = Date(timeIntervalSince1970: unix) }
    var now: Date { lock.withLock { current } }
    func advance(_ seconds: Double) { lock.withLock { current = current.addingTimeInterval(seconds) } }
}

/// Answers from per-route queues (`METHOD /path`), records every request as the transport would send it
/// (cookies from the jar merged into `Cookie`), and stores `Set-Cookie` in the jar.
final class ScriptedTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var routes: [String: [AuthCase.Reply]]
    private(set) var received: [ResolvedRequest] = []

    init(routes: [String: [AuthCase.Reply]]) { self.routes = routes }

    var requests: [ResolvedRequest] { lock.withLock { received } }

    func send(_ request: ResolvedRequest, options: TransportOptions,
              onEvent: @escaping @Sendable (TransportEvent) -> Void) async throws -> ResponseRecord {
        var sent = request
        let url = URL(string: request.url)
        if let jar = options.cookieJar, let url, let jarCookie = jar.cookieHeader(for: url) {
            if let i = sent.headers.firstIndex(where: { $0.name.caseInsensitiveCompare("Cookie") == .orderedSame }) {
                sent.headers[i].value += "; " + jarCookie
            } else {
                sent.headers.append(HTTPHeader("Cookie", jarCookie))
            }
        }
        let route = request.method + " " + (url?.path ?? "")
        let reply: AuthCase.Reply? = lock.withLock {
            received.append(sent)
            guard var queue = routes[route], !queue.isEmpty else { return nil }
            let r = queue.removeFirst()
            routes[route] = queue
            return r
        }
        guard let reply else {
            throw TransportError(.connect, "no reply scripted for \(route)")
        }
        // Upload progress as the real transport reports it for a body: 0, then the whole length.
        if let total = try? RequestBodyEncoder.plan(request.body, fileRoot: nil, boundary: "B").length, total > 0 {
            onEvent(.uploadProgress(UploadProgress(sent: 0, total: total)))
            onEvent(.uploadProgress(UploadProgress(sent: total, total: total)))
        }
        if let ms = reply.delayMs { try await Task.sleep(for: .milliseconds(ms)) }
        var headers = reply.headers ?? []
        var body = Data()
        if let json = reply.json {
            body = json.data
            headers.append(HTTPHeader("Content-Type", "application/json"))
        } else if let text = reply.body {
            body = Data(text.utf8)
        }
        if let jar = options.cookieJar, let url {
            jar.store(setCookieHeaders: headers.values(named: "Set-Cookie"), from: url)
        }
        let record = SentRequest(method: sent.method, url: sent.url, httpVersion: "HTTP/1.1", headers: sent.headers, head: nil, body: Data())
        return ResponseRecord(status: reply.status, reason: "", httpVersion: "HTTP/1.1", alpn: nil, remoteAddress: nil,
                              sent: record, headers: headers, body: body, decodedContentEncoding: nil,
                              wireBodySize: body.count, timings: Timings())
    }
}

/// A session's events rendered as text (see `StepExpect.events`).
final class EventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    var items: [String] { lock.withLock { list } }

    @Sendable func add(_ e: AuthEvent) {
        let text: String?
        switch e {
        case .loginStarted(let k): text = "loginStarted:\(k.rawValue)"
        case .loginFinished(let x): text = "loginFinished:\(x.kind.rawValue)"
        case .unauthorizedResend: text = "unauthorizedResend"
        case .awaitingBrowser: text = "awaitingBrowser"
        case .transport(.uploadProgress(let p)): text = "upload:\(p.sent)/\(p.total.map(String.init) ?? "?")"
        case .transport: text = nil
        }
        if let text { lock.withLock { list.append(text) } }
    }
}

// MARK: Runner

@Suite("auth: fixtures")
struct AuthFixtureTests {
    static var files: [String] {
        ((try? Fixtures.files(in: "auth", ext: "yaml")) ?? []).map(\.lastPathComponent)
    }

    @Test(.timeLimit(.minutes(1)), arguments: files)
    func runs(_ file: String) async throws {
        let spec = try YAMLDecoder().decode(AuthCase.self, from: Fixtures.data("auth/\(file)"))
        let source = spec.source ?? "fixture"
        let clock = TestClock(spec.now)
        let transport = ScriptedTransport(routes: spec.routes)
        let store = InMemorySecretStore(Dictionary(uniqueKeysWithValues: (spec.secrets ?? [:]).map {
            (SecretKey(collection: source, environment: spec.environment?.name ?? "", name: $0.key), $0.value)
        }))
        let browser = ScriptedBrowser(steps: spec.browser ?? [], random: spec.random ?? [])
        var openURL: (@Sendable (URL) async throws -> Void)?
        if spec.browser != nil { openURL = { @Sendable url in try await browser.open(url) } }
        let options = AuthSessionOptions(expirySkew: .milliseconds(Int((spec.expirySkew ?? 5) * 1000)),
                                         cacheTokens: spec.cacheTokens ?? true, now: { clock.now },
                                         openURL: openURL,
                                         authorizationTimeout: .milliseconds(spec.authorizationTimeoutMs ?? 5000),
                                         randomBytes: { browser.randomBytes($0) })
        let sessions = AuthSessions(transport: transport, secrets: store, options: options)
        let flowKey = spec.flow.map(AuthFlowKey.key(for:))
        if let expected = spec.flowKey { #expect(flowKey == expected, "\(file): flowKey is \(flowKey ?? "nil")") }

        // Live mode: no collection on disk, only a synthetic collection named after the source.
        let collection = SpeclyCollection(name: source)
        let identities = spec.identities ?? []
        func identity(_ name: String?) -> Identity? {
            guard let name = name ?? identities.first?.name else { return nil }
            return identities.first { $0.name == name }
        }
        func cacheKey(_ identity: String?) -> SecretKey? {
            flowKey.map { .authCache(collection: source, environment: spec.environment?.name, identity: identity, flowKey: $0) }
        }
        if let cache = spec.cache, let key = cacheKey(identity(nil)?.name) {
            try store.setSecret(String(decoding: YAMLJSON(value: cache.mapValues(\.value)).data, as: UTF8.self), for: key)
        }

        for (i, step) in spec.steps.enumerated() {
            if let s = step.advance { clock.advance(s) }
            let id = identity(step.as)
            let resolver = VariableResolver(request: nil, folders: [], collection: collection, environment: spec.environment,
                                            identity: id, secrets: store)
            let session = await sessions.session(for: AuthSessionKey(source: source, environment: spec.environment?.name,
                                                                      identity: id?.name))
            browser.session = session
            if let action = step.action {
                switch action {
                case "login": _ = try await session.login(flow: try #require(spec.flow), resolver: resolver)
                case "invalidate": await session.invalidate(flow: spec.flow)
                case "logout": await session.logout()
                default: Issue.record("\(file) step \(i): unknown action \(action)")
                }
                continue
            }
            if let path = step.send {
                let col = try CollectionReader().read(at: Fixtures.url("collection/\(try #require(spec.collection))"))
                let found = try #require(col.request(at: path), "\(file): no request \(path)")
                let env = spec.collectionEnvironment.flatMap { col.environment(named: $0) }
                let sender = AuthenticatedSender(sessions: sessions, secrets: store)
                do {
                    let r = try await sender.send(found.request, folders: found.folders, collection: col, environment: env,
                                                  identity: step.as)
                    #expect(step.expect?.error == nil, "\(file) step \(i): expected error \(step.expect?.error ?? "")")
                    if let s = step.expect?.status { #expect(r.response.status == s, "\(file) step \(i): status") }
                    if let k = step.expect?.authExchanges { #expect(r.authExchanges.map(\.kind.rawValue) == k, "\(file) step \(i)") }
                } catch let e as AuthError {
                    #expect(step.expect?.error == e.code.rawValue, "\(file) step \(i): \(e)")
                }
                continue
            }
            let request = try #require(step.request, "\(file) step \(i): request, send or action")
            let copies = step.concurrent ?? 1
            let events = EventLog()
            let results = await withTaskGroup(of: Result<AuthorizedResponse, Error>.self) { group in
                for _ in 0..<copies {
                    group.addTask {
                        do {
                            return .success(try await session.send(request, flow: spec.flow, resolver: resolver,
                                                                   options: TransportOptions(), onEvent: events.add))
                        } catch {
                            return .failure(error)
                        }
                    }
                }
                var out: [Result<AuthorizedResponse, Error>] = []
                for await r in group { out.append(r) }
                return out
            }
            guard let expect = step.expect else { continue }
            for result in results {
                switch result {
                case .success(let r):
                    #expect(expect.error == nil, "\(file) step \(i): expected error \(expect.error ?? "")")
                    if let s = expect.status { #expect(r.response.status == s, "\(file) step \(i): status") }
                    if let s = expect.resent { #expect(r.resent == s, "\(file) step \(i): resent") }
                    #expect(r.unauthorizedAfterResend == (expect.unauthorizedAfterResend ?? false),
                            "\(file) step \(i): unauthorizedAfterResend")
                    if let kinds = expect.authExchanges, copies == 1 {
                        #expect(r.authExchanges.map(\.kind.rawValue) == kinds, "\(file) step \(i): auth exchanges")
                    }
                    if let list = expect.events, copies == 1 {
                        #expect(events.items == list, "\(file) step \(i): events \(events.items)")
                    }
                case .failure(let e):
                    let code: String
                    var status: Int?
                    switch e {
                    case let a as AuthError:
                        code = a.code.rawValue
                        status = a.response?.status
                        if let o = expect.oauthError { #expect(a.oauthError == o, "\(file) step \(i): oauthError \(a)") }
                    case let r as ResolutionError: code = "resolution:" + (r.issues.first?.kind.rawValue ?? "")
                    case let t as TransportError: code = "transport:" + t.code.rawValue
                    default: code = "\(e)"
                    }
                    #expect(expect.error == code, "\(file) step \(i): got error \(e)")
                    if let s = expect.errorStatus { #expect(status == s, "\(file) step \(i): error status") }
                }
            }
        }

        if let expected = spec.expectRequests {
            let actual = transport.requests.map { browser.normalizePorts(Self.requestJSON($0)) }
            #expect(actual.count == expected.count, "\(file): request count \(actual.count), expected \(expected.count)")
            for (n, (a, e)) in zip(actual, expected).enumerated() {
                #expect(canonical(a) == canonical(e.value), "\(file): request \(n)")
            }
        }
        for problem in browser.problems { Issue.record("\(file): \(problem)") }
        #expect(browser.opened == (spec.browser ?? []).count, "\(file): browser sign-ins \(browser.opened)")
        for (name, expected) in spec.expectState ?? [:] {
            let idName: String? = name == "-" ? nil : name
            let session = await sessions.session(for: AuthSessionKey(source: source, environment: spec.environment?.name,
                                                                      identity: idName))
            let state = await session.state(for: try #require(spec.flow))
            Self.check(state, expected, "\(file): state of \(name)", jar: session.cookieJar)
        }
        for c in spec.expectCache ?? [] {
            let text = try store.secret(for: c.key)
            if c.absent == true {
                #expect(text == nil, "\(file): cache \(c.key) should be absent")
                continue
            }
            let data = try #require(text.map { Data($0.utf8) }, "\(file): no cache at \(c.key)")
            let d = JSONDecoder()
            d.dateDecodingStrategy = .secondsSince1970
            let state = try d.decode(TokenState.self, from: data)
            if let e = c.state { Self.check(state, e, "\(file): cache \(c.key)", jar: nil) }
        }
    }

    static func check(_ state: TokenState?, _ e: AuthCase.StateExpect, _ label: String, jar: CookieJar?) {
        guard let state else { Issue.record("\(label): no state"); return }
        if let v = e.accessToken { #expect(state.accessToken == v, "\(label) accessToken") }
        if let v = e.refreshToken { #expect(state.refreshToken == v, "\(label) refreshToken") }
        if let v = e.tokenType { #expect(state.tokenType == v, "\(label) tokenType") }
        if let v = e.scope { #expect(state.scope == v, "\(label) scope") }
        if let v = e.expiresAt {
            #expect(state.expiresAt?.timeIntervalSince1970 == (v < 0 ? nil : v), "\(label) expiresAt")
        }
        if let v = e.cookies { #expect(state.cookies.map { "\($0.name)=\($0.value)" } == v, "\(label) cookies") }
    }

    /// The request in the fixture's shape: `{method, url, headers: [{name, value}], body}`; `body` only when not none,
    /// form fields without `enabled`.
    static func requestJSON(_ r: ResolvedRequest) -> Any {
        var out: [String: Any] = ["method": r.method, "url": r.url, "headers": r.headers.map { ["name": $0.name, "value": $0.value] }]
        switch r.body {
        case .none: break
        case .json(let s): out["body"] = ["type": "json", "content": s]
        case .formURLEncoded(let fields): out["body"] = ["type": "form", "fields": fields.map { ["name": $0.name, "value": $0.value] }]
        case .raw(let s, let ct): out["body"] = ["type": "raw", "content": s, "contentType": ct ?? ""]
        default: out["body"] = ["type": r.body.typeName]
        }
        return out
    }
}

extension YAMLJSON {
    init(value: Any) { self.value = value }
}

/// Stands in for the user's browser: checks the authorize URL, then calls the loopback listener like a browser would
/// after the sign-in (GET to the redirect URI), or cancels, or does nothing.
final class ScriptedBrowser: @unchecked Sendable {
    private let lock = NSLock()
    private var steps: [AuthCase.BrowserStep]
    private var random: [String]
    private var ports: [Int] = []
    private var list: [String] = []
    private var count = 0
    private var current: AuthSession?

    init(steps: [AuthCase.BrowserStep], random: [String]) {
        self.steps = steps
        self.random = random
    }

    var session: AuthSession? {
        get { lock.withLock { current } }
        set { lock.withLock { current = newValue } }
    }
    var problems: [String] { lock.withLock { list } }
    var opened: Int { lock.withLock { count } }

    func randomBytes(_ n: Int) -> [UInt8] {
        let hex: String? = lock.withLock { random.isEmpty ? nil : random.removeFirst() }
        guard let hex else { return AuthSessionOptions.systemRandomBytes(n) }
        var out: [UInt8] = []
        var i = hex.startIndex
        while i < hex.endIndex, let j = hex.index(i, offsetBy: 2, limitedBy: hex.endIndex) {
            out.append(UInt8(hex[i..<j], radix: 16) ?? 0)
            i = j
        }
        if out.count != n { lock.withLock { list.append("random: \(hex) is \(out.count) bytes, \(n) asked") } }
        return out
    }

    func open(_ url: URL) async throws {
        let step: AuthCase.BrowserStep? = lock.withLock {
            count += 1
            return steps.isEmpty ? nil : steps.removeFirst()
        }
        guard let step else {
            lock.withLock { list.append("unexpected browser sign-in \(url)") }
            return
        }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let redirect = query.first { $0.name == "redirect_uri" }?.value ?? ""
        let state = query.first { $0.name == "state" }?.value ?? ""
        if let port = URLComponents(string: redirect)?.port { lock.withLock { ports.append(port) } }
        // normalizePorts takes the lock itself, so it runs outside it.
        let shown = normalizePorts(url.absoluteString) as? String ?? url.absoluteString
        if let expected = step.expectAuthorizeUrl, shown != expected {
            lock.withLock { list.append("authorize URL \(shown)\n  expected \(expected)") }
        }
        if step.fail == true { throw URLError(.cannotOpenFile) }
        if step.cancel == true {
            await session?.cancelAuthorization()
            return
        }
        guard let redirectQuery = step.redirectQuery else { return }
        // The listener is on 127.0.0.1 also when the redirect says localhost.
        guard var target = URLComponents(string: redirect) else {
            lock.withLock { list.append("bad redirect_uri \(redirect)") }
            return
        }
        target.host = "127.0.0.1"
        target.query = nil
        let origin = "http://127.0.0.1:\(target.port ?? 80)"
        let strays = step.stray ?? []
        let finalURL = (target.string ?? redirect) + "?" + redirectQuery.replacingOccurrences(of: "{{state}}", with: state)
        // Like a browser: the sign-in happens after the page opened, so the redirect comes later.
        Task {
            let transport = NIOHTTPTransport()
            for path in strays {
                let r = try? await transport.send(ResolvedRequest(method: "GET", url: origin + path, headers: [], body: .none),
                                                  options: TransportOptions(), onEvent: { _ in })
                if r?.status != 404 { self.lock.withLock { self.list.append("stray \(path) got \(r?.status ?? -1)") } }
            }
            let r = try? await transport.send(ResolvedRequest(method: "GET", url: finalURL, headers: [], body: .none),
                                              options: TransportOptions(), onEvent: { _ in })
            if r?.status != 200 { self.lock.withLock { self.list.append("redirect got \(r?.status ?? -1)") } }
        }
    }

    /// Replaces the listener ports seen in `127.0.0.1:<port>` (also percent-encoded) with `{{port}}`.
    func normalizePorts(_ value: Any) -> Any {
        let seen = lock.withLock { ports }
        guard !seen.isEmpty else { return value }
        let data = (try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed])) ?? Data()
        var text = String(decoding: data, as: UTF8.self)
        for port in seen {
            text = text.replacingOccurrences(of: "127.0.0.1:\(port)", with: "127.0.0.1:{{port}}")
                .replacingOccurrences(of: "127.0.0.1%3A\(port)", with: "127.0.0.1%3A{{port}}")
        }
        return (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed])) ?? value
    }
}
