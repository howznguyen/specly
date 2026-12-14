import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1
import NIOHTTP2
import NIOSSL
import NIOHTTPCompression
import SpeclyCore

/// The SwiftNIO transport: instrumented connections, so every phase is measured and the request head is
/// recorded as written, kept open in a ``ConnectionPool`` between requests.
///
/// - HTTP/1.1 over TCP or TLS; HTTP/2 when ALPN picks `h2` (``HTTPVersionPreference/automatic``).
/// - Connection reuse: an idle HTTP/1.1 connection (keep-alive, one exchange at a time) or the shared
///   HTTP/2 connection (multiplexed streams) for the same scheme, host, port, TLS settings and identity.
///   A reused hop has ``ResponseRecord/reused`` set and no connect marks. A reused connection that turns out
///   closed before any response byte is retried once on a fresh connection for idempotent methods.
///   ``TransportOptions/reuseConnections`` turns this off per request.
/// - `gzip` and `deflate` decoding through NIOHTTPCompression. Brotli (`br`) is not available in the
///   package's dependencies; such bodies are returned undecoded with ``ResponseRecord/decodedContentEncoding`` nil.
/// - Redirects are reported, not followed, unless ``TransportOptions/followRedirects`` is set.
public struct NIOHTTPTransport: HTTPTransport {
    let group: EventLoopGroup
    /// Where connections are kept between requests.
    public let pool: ConnectionPool

    /// Uses the shared NIO event loop group and ``ConnectionPool/shared``.
    public init() {
        self.init(group: MultiThreadedEventLoopGroup.singleton, pool: .shared)
    }

    public init(group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton, pool: ConnectionPool) {
        self.group = group
        self.pool = pool
    }

    public init(group: EventLoopGroup) {
        self.init(group: group, pool: .shared)
    }

    /// Closes every pooled connection of this transport's pool.
    public func closeAllConnections() {
        pool.closeAll()
    }

    public func send(_ request: ResolvedRequest, options: TransportOptions,
                     onEvent: @escaping @Sendable (TransportEvent) -> Void) async throws -> ResponseRecord {
        guard let timeout = options.timeout else {
            do {
                return try await sendFollowingRedirects(request, options: options, onEvent: onEvent)
            } catch is CancellationError {
                throw TransportError(.cancelled, "the request was cancelled")
            }
        }
        return try await withThrowingTaskGroup(of: ResponseRecord.self) { group in
            group.addTask { try await self.sendFollowingRedirects(request, options: options, onEvent: onEvent) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw TransportError(.timeout, "no complete response within \(Self.format(timeout))")
            }
            defer { group.cancelAll() }
            do {
                // Safe: two tasks were added.
                guard let first = try await group.next() else { throw TransportError(.cancelled, "cancelled") }
                return first
            } catch is CancellationError {
                throw TransportError(.cancelled, "the request was cancelled")
            }
        }
    }

    static func format(_ d: Duration) -> String {
        let ms = d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000
        return "\(ms) ms"
    }

    private func sendFollowingRedirects(_ request: ResolvedRequest, options: TransportOptions,
                                        onEvent: @escaping @Sendable (TransportEvent) -> Void) async throws -> ResponseRecord {
        var current = request
        var history: [ResponseRecord] = []
        while true {
            var record = try await exchange(current, options: options, onEvent: onEvent)
            if let jar = options.cookieJar, let url = URL(string: current.url) {
                jar.store(setCookieHeaders: record.headers.values(named: "Set-Cookie"), from: url)
            }
            guard options.followRedirects, [301, 302, 303, 307, 308].contains(record.status),
                  let location = record.headers.first(named: "Location") else {
                record.redirects = history
                return record
            }
            guard history.count < options.maxRedirects else {
                throw TransportError(.tooManyRedirects, "more than \(options.maxRedirects) redirects")
            }
            guard let base = URL(string: current.url), let next = URL(string: location, relativeTo: base)?.absoluteURL else {
                throw TransportError(.invalidURL, "bad Location header '\(location)'")
            }
            onEvent(.redirect(record))
            history.append(record)
            current = Self.redirected(current, status: record.status, to: next, from: base)
        }
    }

    /// The next request of a redirect (RFC 9110 section 15.4): 303, and 301/302 after POST, become GET without a body;
    /// credentials and cookies set by hand are dropped when the origin changes.
    static func redirected(_ r: ResolvedRequest, status: Int, to next: URL, from base: URL) -> ResolvedRequest {
        var out = r
        out.url = next.absoluteString
        let toGET = (status == 303 && r.method != "HEAD") || ((status == 301 || status == 302) && r.method == "POST")
        if toGET {
            out.method = "GET"
            out.body = .none
            out.headers.removeAll { ["content-type", "content-length"].contains($0.name.lowercased()) }
        }
        let sameOrigin = next.scheme == base.scheme && next.host == base.host && next.port == base.port
        if !sameOrigin {
            out.headers.removeAll { ["authorization", "cookie", "proxy-authorization"].contains($0.name.lowercased()) }
        }
        return out
    }

    // MARK: One hop

    struct Target {
        var scheme: String
        var host: String
        var port: Int
        var authority: String
        var requestTarget: String
        var url: URL
    }

    static func parse(_ string: String) throws -> Target {
        guard let comps = URLComponents(string: string), let url = comps.url else {
            throw TransportError(.invalidURL, "'\(string)' is not a valid URL")
        }
        guard let scheme = comps.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            throw TransportError(.unsupportedScheme, "only http and https URLs can be sent (got '\(comps.scheme ?? "")')")
        }
        guard var host = comps.host, !host.isEmpty else { throw TransportError(.invalidURL, "'\(string)' has no host") }
        if host.hasPrefix("[") && host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        let defaultPort = scheme == "https" ? 443 : 80
        let port = comps.port ?? defaultPort
        let hostForHeader = host.contains(":") ? "[\(host)]" : host
        let authority = comps.port.map { "\(hostForHeader):\($0)" } ?? hostForHeader
        var target = comps.percentEncodedPath.isEmpty ? "/" : comps.percentEncodedPath
        if let q = comps.percentEncodedQuery { target += "?" + q }
        return Target(scheme: scheme, host: host, port: port, authority: authority, requestTarget: target, url: url)
    }

    /// The request headers in wire order: Host first (unless set), the request's own headers, then the
    /// defaults it does not set (User-Agent, Accept, Accept-Encoding), Cookie from the jar, Content-Type, Content-Length.
    static func headers(for request: ResolvedRequest, target: Target, body: BodyPlan,
                        options: TransportOptions) throws -> [HTTPHeader] {
        try planHeaders(for: request, authority: target.authority, url: target.url, contentType: body.contentType,
                        length: body.length, options: options).map(\.header)
    }

    /// The headers this transport writes for `request` (HTTP/1.1 order and spelling), each with its origin, without
    /// sending anything. Body files are checked and measured as for a send (a bad path throws its `bodyFile*` error).
    public static func plannedHeaders(for request: ResolvedRequest, options: TransportOptions) throws -> [PlannedHeader] {
        let target = try parse(request.url)
        let body = try RequestBodyEncoder.plan(request.body, fileRoot: options.fileRoot, boundary: options.multipartBoundary)
        return try planHeaders(for: request, authority: target.authority, url: target.url, contentType: body.contentType,
                               length: body.length, options: options)
    }

    /// As ``plannedHeaders(for:options:)`` with the body's content type and length given (nil length: no
    /// `Content-Length`, for a body whose file cannot be measured).
    public static func plannedHeaders(for request: ResolvedRequest, contentType: String?, length: Int64?,
                                      options: TransportOptions) throws -> [PlannedHeader] {
        let target = try parse(request.url)
        return try planHeaders(for: request, authority: target.authority, url: target.url, contentType: contentType,
                               length: length, options: options)
    }

    static func planHeaders(for request: ResolvedRequest, authority: String, url: URL, contentType: String?, length: Int64?,
                            options: TransportOptions) throws -> [PlannedHeader] {
        var user = request.headers
        // The same rule as the headers table (HeaderValidation), on the resolved text: names are RFC 9110 tokens, values
        // have no CR, LF, NUL or other control character (tab allowed). Refused before anything is sent.
        for (i, h) in user.enumerated() {
            if var issue = HeaderValidation.issues(name: h.name, value: h.value, skippingTemplates: false).first {
                issue.row = i
                var e = TransportError(.invalidHeader, issue.message)
                e.headerIssue = issue
                throw e
            }
        }
        var appended: [Int: [String]] = [:]
        let jarCookie = options.cookieJar?.cookieHeader(for: url)
        if let jarCookie, let i = user.firstIndex(where: { $0.name.caseInsensitiveCompare("Cookie") == .orderedSame }) {
            let own = Set(user[i].value.split(separator: ";").compactMap { $0.split(separator: "=").first?.trimmingCharacters(in: .whitespaces) })
            let extra = jarCookie.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { pair in !own.contains(pair.split(separator: "=").first.map(String.init) ?? "") }
            if !extra.isEmpty {
                user[i].value += "; " + extra.joined(separator: "; ")
                appended[i] = extra
            }
        }
        var out: [PlannedHeader] = []
        if !user.contains(named: "Host") { out.append(PlannedHeader(HTTPHeader("Host", authority), .host)) }
        for (i, h) in user.enumerated() { out.append(PlannedHeader(h, .request(i), appendedCookies: appended[i] ?? [])) }
        if options.addDefaultHeaders {
            if !user.contains(named: "User-Agent") { out.append(PlannedHeader(HTTPHeader("User-Agent", options.userAgent), .userAgent)) }
            if !user.contains(named: "Accept") { out.append(PlannedHeader(HTTPHeader("Accept", "*/*"), .accept)) }
            if options.decompress && !user.contains(named: "Accept-Encoding") {
                out.append(PlannedHeader(HTTPHeader("Accept-Encoding", "gzip, deflate"), .acceptEncoding))
            }
        }
        if let jarCookie, !user.contains(named: "Cookie") { out.append(PlannedHeader(HTTPHeader("Cookie", jarCookie), .cookieJar)) }
        if let ct = contentType, !user.contains(named: "Content-Type") {
            out.append(PlannedHeader(HTTPHeader("Content-Type", ct), .contentType))
        }
        if let length, !user.contains(named: "Content-Length") && !user.contains(named: "Transfer-Encoding") {
            if length > 0 || ["POST", "PUT", "PATCH"].contains(request.method.uppercased()) {
                out.append(PlannedHeader(HTTPHeader("Content-Length", String(length)), .contentLength))
            }
        }
        return out
    }

    /// Methods safe to send again after a reused connection died before answering (RFC 9110 section 9.2.2).
    static let idempotentMethods: Set<String> = ["GET", "HEAD", "OPTIONS", "TRACE", "PUT", "DELETE"]

    /// Everything a hop needs, prepared once (and again unchanged if a stale connection forces a retry).
    struct Prepared {
        var request: ResolvedRequest
        var target: Target
        var head: HTTPRequestHead
        /// Planned once; each hop (and retry) reads its files afresh.
        var body: BodyPlan
        var decode: Bool
        var key: PoolKey
        /// The request lets the connection stay open afterwards.
        var requestAllowsReuse: Bool
        /// Active proxy mode for this target (`.none` when direct or bypassed).
        var activeProxy: ProxyConfiguration.Mode
        /// Matched client certificate / custom CA config for this target, if any.
        var clientCertificate: ClientCertificateConfig?
    }

    private func exchange(_ request: ResolvedRequest, options: TransportOptions,
                          onEvent: @escaping @Sendable (TransportEvent) -> Void) async throws -> ResponseRecord {
        let target = try Self.parse(request.url)
        let activeProxy = options.proxy.activeMode(forHost: target.host, port: target.port)
        let clientCert = ClientCertificateConfig.match(in: options.clientCertificates, host: target.host, port: target.port)
        // Files are checked and measured here, before anything is sent; they are read while sending.
        let body = try RequestBodyEncoder.plan(request.body, fileRoot: options.fileRoot, boundary: options.multipartBoundary)
        var headerList = try Self.headers(for: request, target: target, body: body, options: options)
        let useHTTPForwardProxy: Bool
        if target.scheme == "http", case .http(_, _, let username, let password, _) = activeProxy {
            useHTTPForwardProxy = true
            if let proxyAuth = HTTPConnectProxyHandler.proxyAuthorizationHeader(username: username, password: password),
               !headerList.contains(named: "Proxy-Authorization") {
                headerList.append(HTTPHeader("Proxy-Authorization", proxyAuth))
            }
        } else {
            useHTTPForwardProxy = false
        }
        let head = Self.requestHead(request, target: target, headers: headerList, absoluteURI: useHTTPForwardProxy)
        let key = PoolKey(scheme: target.scheme, host: target.host.lowercased(), port: target.port,
                          allowInsecureTLS: options.allowInsecureTLS, httpVersion: options.httpVersion,
                          identity: options.identity, cookieJar: options.cookieJar.map(ObjectIdentifier.init),
                          proxy: activeProxy, clientCertificate: clientCert)
        // Framing set by hand may not match the body we send; never keep such a connection.
        let handFraming = request.headers.contains(named: "Content-Length") || request.headers.contains(named: "Transfer-Encoding")
        let wantsClose = head.headers[canonicalForm: "Connection"].contains { $0.lowercased() == "close" }
        let prepared = Prepared(request: request, target: target, head: head, body: body,
                                decode: options.decompress && head.headers.contains(name: "Accept-Encoding"), key: key,
                                requestAllowsReuse: options.reuseConnections && !handFraming && !wantsClose,
                                activeProxy: activeProxy, clientCertificate: clientCert)
        try Task.checkCancellation()

        var clock = Clock()
        guard options.reuseConnections else {
            // A fresh connection outside the pool (and outside its per-key cap), closed afterwards.
            return try await sendOnNewConnection(prepared, options: options, onEvent: onEvent, clock: clock,
                                                 slot: nil, pending: nil, dequeued: nil)
        }
        let retryable = Self.idempotentMethods.contains(request.method.uppercased())
        // HTTPS with ALPN may turn out HTTP/2: concurrent first sends share one connect.
        let coalesce = key.scheme == "https" && key.httpVersion == .automatic
        var allowReuse = true
        while true {
            let waited = WaitFlag()
            let route: ConnectionPool.Route
            do {
                route = try await pool.route(key, allowReuse: allowReuse, coalesce: coalesce, onWait: { waited.set() })
            } catch is CancellationError {
                throw TransportError(.cancelled, "the request was cancelled while waiting for a connection")
            }
            let dequeued = waited.value ? clock.ms() : nil
            do {
                switch route {
                case .http2(let conn):
                    return try await sendHTTP2(prepared, on: conn, reused: true, shared: true, options: options, onEvent: onEvent,
                                               clock: clock, dequeued: dequeued)
                case .http1(let conn):
                    return try await sendHTTP1(prepared, on: conn, reused: true, options: options, onEvent: onEvent,
                                               clock: clock, dequeued: dequeued)
                case .connect(let slot, let pending):
                    return try await sendOnNewConnection(prepared, options: options, onEvent: onEvent, clock: clock,
                                                         slot: slot, pending: pending, dequeued: dequeued)
                }
            } catch let e as TransportError where allowReuse && retryable && e.isStaleConnection {
                // The reused connection was dead: once more, on a fresh connection, as a new hop.
                allowReuse = false
                clock = Clock()
            }
        }
    }

    /// Opens a connection and runs the exchange on it.
    /// - Parameters:
    ///   - slot: The per-key HTTP/1.1 slot this connect holds (nil outside the pool). Released if the connect fails
    ///     or ALPN picks h2; otherwise it stays with the connection until it closes.
    ///   - pending: Other sends waiting for this connect's outcome.
    private func sendOnNewConnection(_ p: Prepared, options: TransportOptions,
                                     onEvent: @escaping @Sendable (TransportEvent) -> Void, clock: Clock,
                                     slot: ConnectionSlot?, pending: PendingConnect?, dequeued: Double?) async throws -> ResponseRecord {
        let pool = self.pool
        var settled = false
        do {
            let (conn, state) = try await connect(p, options: options, onEvent: onEvent, clock: clock, dequeued: dequeued)
            if conn.isHTTP2 {
                let shared = options.reuseConnections && pool.registerHTTP2(conn)
                if shared {
                    try await conn.channel.eventLoop.submit { conn.core.onGoAway = { pool.goingAway(conn) } }.get()
                }
                if let slot { pool.release(slot) }
                if let pending { pool.finish(pending, .success(shared ? .http2(conn) : .retry)) }
                settled = true
                return try await sendHTTP2(p, on: conn, reused: false, shared: shared, options: options, onEvent: onEvent,
                                           clock: clock, dequeued: dequeued, state: state)
            }
            if let slot { pool.attach(slot, to: conn) }
            if options.reuseConnections { pool.markHTTP1(p.key) }
            if let pending { pool.finish(pending, .success(.http1)) }
            settled = true
            return try await sendHTTP1(p, on: conn, reused: false, options: options, onEvent: onEvent,
                                       clock: clock, dequeued: dequeued, state: state)
        } catch {
            if !settled {
                if let slot { pool.release(slot) }
                if let pending {
                    // Someone else's cancellation or timeout is not a connect failure: the waiters try again.
                    let cancelled = error is CancellationError || (error as? TransportError)?.code == .cancelled
                    pool.finish(pending, cancelled ? .success(.retry) : .failure(error))
                }
            }
            throw error
        }
    }

    /// DNS, TCP connect, optional proxy tunnel, and TLS, with the protocol handlers installed for the ALPN result.
    private func connect(_ p: Prepared, options: TransportOptions, onEvent: @escaping @Sendable (TransportEvent) -> Void,
                         clock: Clock, dequeued: Double?) async throws -> (PooledConnection, ExchangeState) {
        // 1. DNS, on NIO's blocking pool so the phase is measured on its own.
        // When using a proxy, resolve the proxy endpoint (not the target host).
        let targetHost = p.target.host
        let dialHost: String
        let dialPort: Int
        let dialAuthority: String
        switch p.activeProxy {
        case .none:
            dialHost = targetHost
            dialPort = p.target.port
            dialAuthority = p.target.authority
        case .http(let proxyHost, let proxyPort, _, _, _), .socks5(let proxyHost, let proxyPort, _, _):
            dialHost = proxyHost
            dialPort = proxyPort
            dialAuthority = proxyHost.contains(":") ? "[\(proxyHost)]:\(proxyPort)" : "\(proxyHost):\(proxyPort)"
        }
        // Every address, so the connect can fall back between them (Happy Eyeballs, below).
        let addresses: [SocketAddress]
        do {
            addresses = try await NIOThreadPool.singleton.runIfActive {
                try AddressResolution.resolveAll(host: dialHost, port: dialPort)
            }
        } catch {
            throw TransportError(.dns, "cannot resolve '\(dialHost)': \(error)")
        }
        let dnsDone = clock.ms()
        onEvent(.dnsResolved(address: Self.describe(addresses.first) ?? dialHost))
        try Task.checkCancellation()

        let eventLoop = group.next()
        let state = ExchangeState(clock: clock, eventLoop: eventLoop, url: p.request.url, decode: p.decode,
                                  maxBodySize: options.maxBodySize, captureLimit: options.sentBodyCaptureLimit, onEvent: onEvent)
        state.dequeued = dequeued
        state.dnsDone = dnsDone
        // The exchange functions settle the state on success; on any failure here, settle its promises now
        // (NIO traps on promises that are never completed).
        var handedOver = false
        defer {
            if !handedOver { eventLoop.execute { state.fail(TransportError(.cancelled, "the exchange ended")) } }
        }
        let useTLS = p.target.scheme == "https"
        let sslContext: NIOSSLContext?
        if useTLS {
            var tls = TLSConfiguration.makeClientConfiguration()
            tls.applicationProtocols = options.httpVersion == .automatic ? ["h2", "http/1.1"] : ["http/1.1"]
            if let clientCert = p.clientCertificate {
                try clientCert.apply(to: &tls)
            }
            if options.allowInsecureTLS { tls.certificateVerification = .none }
            do { sslContext = try NIOSSLContext(configuration: tls) } catch { throw TransportError(.tls, "TLS setup failed: \(error)") }
        } else {
            sslContext = nil
        }

        let proxySSLContext: NIOSSLContext?
        let proxyServerName: String?
        if case .http(let proxyHost, _, _, _, true) = p.activeProxy {
            var proxyTLS = TLSConfiguration.makeClientConfiguration()
            proxyTLS.applicationProtocols = ["http/1.1"]
            if options.allowInsecureTLS { proxyTLS.certificateVerification = .none }
            do {
                proxySSLContext = try NIOSSLContext(configuration: proxyTLS)
            } catch {
                throw TransportError(.tls, "proxy TLS setup failed: \(error)")
            }
            proxyServerName = Self.sniServerName(for: proxyHost)
        } else {
            proxySSLContext = nil
            proxyServerName = nil
        }

        let serverName = Self.sniServerName(for: targetHost)
        let core = ConnectionCore(opening: state)
        let pool = self.pool
        // Runs on the event loop: at connect for http://, inside the TLS handshake event for https://.
        // The handlers belong to the connection and serve each exchange through `core.slot`.
        let configure: @Sendable (ChannelPipeline.SynchronousOperations, String?) throws -> Void = { sync, alpn in
            if alpn == "h2" {
                core.multiplexer = try sync.configureHTTP2Pipeline(
                    mode: .client, connectionConfiguration: .init(), streamConfiguration: .init()
                ) { $0.eventLoop.makeSucceededVoidFuture() }
                try sync.addHandler(HTTP2ConnectionWatcher(core: core))
            } else {
                try sync.addHandler(HTTP1RequestWriter(slot: core.slot))
                try sync.addHandler(ByteToMessageHandler(HTTPResponseDecoder(leftOverBytesStrategy: .dropBytes)))
                try sync.addHandler(WireBodyCounter(slot: core.slot))
                try sync.addHandler(SwitchableDecompressor(slot: core.slot))
                try sync.addHandler(ResponseCollector(slot: core.slot))
            }
        }

        // 2. Connect, racing the resolved addresses (RFC 8305 via NIO's connector: IPv6 first, the next address after
        // 250 ms or when an attempt fails, the first connection wins and the others are closed). The attempts carry no
        // handlers, so a losing connection never touches this exchange; the winner gets them below.
        let channel: Channel
        do {
            channel = try await ClientBootstrap(group: eventLoop)
                .connectTimeout(.nanoseconds(Int64(options.connectTimeout.components.seconds) * 1_000_000_000
                                             + options.connectTimeout.components.attoseconds / 1_000_000_000))
                .channelOption(.tcpOption(.tcp_nodelay), value: 1)
                .resolver(ResolvedAddresses(addresses, loop: eventLoop))
                .connect(host: dialHost, port: dialPort).get()
        } catch {
            throw TransportError(.connect, "cannot connect to \(dialAuthority): \(error)")
        }

        // 2b. Optional TLS to the proxy itself (HTTPS proxy) and tunnel handshake (HTTP CONNECT or SOCKS5).
        if let proxySSLContext {
            do {
                try await eventLoop.submit {
                    try channel.pipeline.syncOperations.addHandler(
                        try NIOSSLClientHandler(context: proxySSLContext, serverHostname: proxyServerName)
                    )
                }.get()
            } catch {
                channel.close(promise: nil)
                throw TransportError(.tls, "cannot set up proxy TLS: \(error)")
            }
        }

        var tunnelLeftover: ByteBuffer? = nil
        switch p.activeProxy {
        case .http(_, _, let username, let password, _) where useTLS:
            let tunnelPromise = eventLoop.makePromise(of: ByteBuffer?.self)
            do {
                try await eventLoop.submit {
                    let handler = HTTPConnectProxyHandler(
                        targetHost: p.target.host,
                        targetPort: p.target.port,
                        username: username,
                        password: password,
                        promise: tunnelPromise
                    )
                    try channel.pipeline.syncOperations.addHandler(handler)
                }.get()
                tunnelLeftover = try await withTaskCancellationHandler {
                    try await tunnelPromise.futureResult.get()
                } onCancel: {
                    eventLoop.execute {
                        tunnelPromise.fail(TransportError(.cancelled, "the request was cancelled"))
                        channel.close(promise: nil)
                    }
                }
            } catch {
                channel.close(promise: nil)
                throw error
            }
        case .socks5(_, _, let username, let password):
            let tunnelPromise = eventLoop.makePromise(of: ByteBuffer?.self)
            do {
                try await eventLoop.submit {
                    let handler = SOCKS5ProxyHandler(
                        targetHost: p.target.host,
                        targetPort: p.target.port,
                        username: username,
                        password: password,
                        promise: tunnelPromise
                    )
                    try channel.pipeline.syncOperations.addHandler(handler)
                }.get()
                tunnelLeftover = try await withTaskCancellationHandler {
                    try await tunnelPromise.futureResult.get()
                } onCancel: {
                    eventLoop.execute {
                        tunnelPromise.fail(TransportError(.cancelled, "the request was cancelled"))
                        channel.close(promise: nil)
                    }
                }
            } catch {
                channel.close(promise: nil)
                throw error
            }
        default:
            break
        }

        // Install the handlers on the winner; target TLS starts as the handler is added to the active channel.
        let leftoverToFire = tunnelLeftover
        do {
            try await eventLoop.submit {
                if state.connected == nil { state.connected = clock.ms() }
                let sync = channel.pipeline.syncOperations
                if let sslContext {
                    try sync.addHandler(try NIOSSLClientHandler(context: sslContext, serverHostname: serverName))
                }
                try sync.addHandler(ConnectionObserver(core: core, configure: configure))
                if sslContext == nil { try configure(sync, nil) }
                if let leftoverToFire, leftoverToFire.readableBytes > 0 {
                    channel.pipeline.fireChannelRead(leftoverToFire)
                }
            }.get()
        } catch {
            channel.close(promise: nil)
            throw TransportError(.tls, "cannot set up the connection: \(error)")
        }
        onEvent(.connected)

        // 3. Wait for TLS (the handlers are already in place); ALPN picks the protocol.
        let alpn: String?
        do {
            alpn = useTLS ? try await withTaskCancellationHandler {
                try await state.handshake.futureResult.get()
            } onCancel: {
                eventLoop.execute {
                    state.fail(TransportError(.cancelled, "the request was cancelled"))
                    channel.close(promise: nil)
                }
            } : nil
        } catch {
            channel.close(promise: nil)
            throw error
        }
        let conn = PooledConnection(id: pool.makeID(), key: p.key, channel: channel, core: core,
                                    epoch: pool.currentEpoch, isHTTP2: alpn == "h2", alpn: alpn)
        pool.track(conn)
        handedOver = true
        return (conn, state)
    }

    /// One exchange on an HTTP/1.1 connection, then the connection goes back to the pool or is closed.
    private func sendHTTP1(_ p: Prepared, on conn: PooledConnection, reused: Bool, options: TransportOptions,
                           onEvent: @escaping @Sendable (TransportEvent) -> Void, clock: Clock, dequeued: Double?,
                           state given: ExchangeState? = nil) async throws -> ResponseRecord {
        let channel = conn.channel
        let eventLoop = channel.eventLoop
        let state = given ?? Self.newState(p, clock: clock, eventLoop: eventLoop, dequeued: dequeued, options: options, onEvent: onEvent)
        // Settles the hop's promises on every exit (a no-op after success).
        defer { eventLoop.execute { state.fail(TransportError(.cancelled, "the exchange ended")) } }
        if reused { onEvent(.connectionReused(id: conn.id)) }
        let head = p.head
        let upload = BodyUpload(p.body, allocator: channel.allocator, onEvent: onEvent)
        let core = conn.core
        do {
            let record: ResponseRecord = try await withTaskCancellationHandler {
                try await eventLoop.submit {
                    guard channel.isActive else {
                        throw TransportError(.connectionClosed, "the pooled connection was already closed")
                    }
                    core.slot.state = state
                    upload.writeStart(head: head, to: channel)
                }.get()
                upload.startStreaming(to: channel, state: state, closing: channel)
                try await upload.waitForResponse(state)
                return try await eventLoop.submit {
                    core.slot.state = nil
                    return try Self.record(state: state, alpn: conn.alpn,
                                           remote: channel.remoteAddress, decoded: p.decode, reused: reused, connectionID: conn.id)
                }.get()
            } onCancel: {
                upload.cancel()
                eventLoop.execute {
                    state.fail(TransportError(.cancelled, "the request was cancelled"))
                    channel.close(promise: nil)
                }
            }
            // A response that came before the whole body was sent leaves the connection mid-request.
            if p.requestAllowsReuse && upload.isComplete && Self.responseAllowsReuse(record) {
                pool.checkinHTTP1(conn)
            } else {
                channel.close(promise: nil)
            }
            return record
        } catch {
            channel.close(promise: nil)
            let receivedNothing: Bool = (try? await eventLoop.submit { state.responseHead == nil && state.firstByte == nil }.get()) ?? false
            if reused, receivedNothing, var t = error as? TransportError, t.code == .connectionClosed || t.code == .protocolError {
                t.isStaleConnection = true
                throw t
            }
            throw error
        }
    }

    /// One exchange on a stream of an HTTP/2 connection.
    private func sendHTTP2(_ p: Prepared, on conn: PooledConnection, reused: Bool, shared: Bool, options: TransportOptions,
                           onEvent: @escaping @Sendable (TransportEvent) -> Void, clock: Clock, dequeued: Double?,
                           state given: ExchangeState? = nil) async throws -> ResponseRecord {
        let channel = conn.channel
        let eventLoop = channel.eventLoop
        let state = given ?? Self.newState(p, clock: clock, eventLoop: eventLoop, dequeued: dequeued, options: options, onEvent: onEvent)
        defer {
            eventLoop.execute { state.fail(TransportError(.cancelled, "the exchange ended")) }
            if shared { pool.releaseHTTP2(conn) } else { channel.close(promise: nil) }
        }
        if reused { onEvent(.connectionReused(id: conn.id)) }
        let core = conn.core
        let target = p.target
        let head = p.head
        let streamBox = StreamBox()
        let upload = BodyUpload(p.body, allocator: channel.allocator, onEvent: onEvent)
        let hasBody = p.body.length > 0
        do {
            return try await withTaskCancellationHandler {
                let stream = try await eventLoop.flatSubmit { () -> EventLoopFuture<Channel> in
                    guard channel.isActive, let multiplexer = core.multiplexer else {
                        return eventLoop.makeFailedFuture(TransportError(.connectionClosed, "the HTTP/2 connection is closed"))
                    }
                    return multiplexer.createStreamChannel { stream in
                        stream.eventLoop.makeCompletedFuture {
                            let slot = StateSlot(state)
                            let sync = stream.pipeline.syncOperations
                            try sync.addHandler(HTTP2StreamCodec(state: state, scheme: target.scheme, authority: target.authority,
                                                                 hasBody: hasBody))
                            try sync.addHandler(WireBodyCounter(slot: slot))
                            try sync.addHandler(SwitchableDecompressor(slot: slot))
                            try sync.addHandler(ResponseCollector(slot: slot))
                        }
                    }
                }.get()
                streamBox.set(stream)
                try await stream.eventLoop.submit { upload.writeStart(head: head, to: stream) }.get()
                upload.startStreaming(to: stream, state: state, closing: stream)
                try await upload.waitForResponse(state)
                // The server answered before the whole body was sent: reset only this stream.
                if !upload.isComplete { stream.close(promise: nil) }
                return try await eventLoop.submit {
                    try Self.record(state: state, alpn: "h2", remote: channel.remoteAddress, decoded: p.decode,
                                    reused: reused, connectionID: conn.id)
                }.get()
            } onCancel: {
                upload.cancel()
                eventLoop.execute {
                    state.fail(TransportError(.cancelled, "the request was cancelled"))
                    // Only this stream; the connection serves other requests.
                    streamBox.get()?.close(promise: nil)
                }
            }
        } catch {
            let receivedNothing: Bool = (try? await eventLoop.submit { state.responseHead == nil && state.firstByte == nil }.get()) ?? false
            if reused, receivedNothing, var t = error as? TransportError, t.code == .connectionClosed || t.code == .protocolError {
                t.isStaleConnection = true
                throw t
            }
            throw error
        }
    }

    static func newState(_ p: Prepared, clock: Clock, eventLoop: EventLoop, dequeued: Double?, options: TransportOptions,
                         onEvent: @escaping @Sendable (TransportEvent) -> Void) -> ExchangeState {
        let state = ExchangeState(clock: clock, eventLoop: eventLoop, url: p.request.url, decode: p.decode,
                                  maxBodySize: options.maxBodySize, captureLimit: options.sentBodyCaptureLimit, onEvent: onEvent)
        state.dequeued = dequeued
        return state
    }

    /// The response lets the connection carry another exchange: HTTP/1.1, no `Connection: close`, not a protocol switch.
    /// (EOF-delimited bodies end with the connection closing, which the pool sees.)
    static func responseAllowsReuse(_ r: ResponseRecord) -> Bool {
        guard r.httpVersion == "HTTP/1.1", r.status != 101 else { return false }
        return !r.headers.values(named: "Connection").contains { v in
            v.split(separator: ",").contains { $0.trimmingCharacters(in: .whitespaces).lowercased() == "close" }
        }
    }

    static func requestHead(_ request: ResolvedRequest, target: Target, headers: [HTTPHeader], absoluteURI: Bool = false) -> HTTPRequestHead {
        var h = HTTPHeaders()
        for x in headers { h.add(name: x.name, value: x.value) }
        let uri = absoluteURI ? "\(target.scheme)://\(target.authority)\(target.requestTarget)" : target.requestTarget
        return HTTPRequestHead(version: .http1_1, method: HTTPMethod(rawValue: request.method), uri: uri, headers: h)
    }

    static func sniServerName(for host: String) -> String? {
        (host.contains(":") || host.allSatisfy { $0.isNumber || $0 == "." }) ? nil : host
    }

    static func describe(_ address: SocketAddress?) -> String? {
        guard let address, let ip = address.ipAddress, let port = address.port else { return nil }
        return ip.contains(":") ? "[\(ip)]:\(port)" : "\(ip):\(port)"
    }

    static func record(state: ExchangeState, alpn: String?, remote: SocketAddress?, decoded: Bool,
                       reused: Bool, connectionID: Int) throws -> ResponseRecord {
        guard let head = state.responseHead, let sent = state.sent else {
            throw TransportError(.protocolError, "no response")
        }
        let version = head.version.major == 2 ? "HTTP/2" : "HTTP/\(head.version.major).\(head.version.minor)"
        let encoding = head.headers.first(name: "Content-Encoding")?.lowercased().trimmingCharacters(in: .whitespaces)
        let didDecode = decoded && (encoding == "gzip" || encoding == "deflate" || encoding == "x-gzip")
        return ResponseRecord(
            status: Int(head.status.code), reason: head.version.major == 2 ? "" : head.status.reasonPhrase, httpVersion: version, alpn: alpn,
            remoteAddress: describe(remote), sent: sent, headers: head.headers.map { HTTPHeader($0.name, $0.value) },
            body: Data(state.body.readableBytesView), decodedContentEncoding: didDecode ? encoding : nil,
            wireBodySize: state.wireBodySize,
            timings: Timings(dequeued: state.dequeued, dnsResolved: state.dnsDone, connected: state.connected, tlsHandshakeDone: state.tlsDone,
                             requestSent: state.requestSent, firstByte: state.firstByte, completed: state.finished),
            reused: reused, connectionID: connectionID)
    }
}

/// Holds a stream channel for the cancellation handler.
final class StreamBox: @unchecked Sendable {
    private let lock = NSLock()
    private var channel: Channel?
    func set(_ c: Channel) { lock.withLock { channel = c } }
    func get() -> Channel? { lock.withLock { channel } }
}

/// Set once from the pool when a send had to wait for a connection.
final class WaitFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    func set() { lock.withLock { flag = true } }
    var value: Bool { lock.withLock { flag } }
}
