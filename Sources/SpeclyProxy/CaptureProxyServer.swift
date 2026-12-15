import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import SpeclyCore
import SpeclyHTTP
import SpeclyOpenAPI

/// Runtime configuration for ``CaptureProxyServer``.
public struct CaptureProxyConfiguration: Codable, Equatable, Sendable {
    public var host: String
    /// Port to bind to (`8888` by default, `0` selects an ephemeral port).
    public var port: Int
    /// When `true`, HTTPS `CONNECT` tunnels matching host filters are MITM-decrypted using ``ProxyCertificateAuthority``.
    public var sslDecryptionEnabled: Bool
    /// Optional host allowlist for HTTPS decryption (empty = decrypt all non-excluded hosts).
    public var sslIncludeHosts: [String]
    /// Optional host denylist for HTTPS decryption (always passthrough tunnels).
    public var sslExcludeHosts: [String]
    /// Allow connecting to upstream HTTPS servers with self-signed or untrusted certificates.
    public var allowInsecureUpstreamTLS: Bool
    /// Maximum number of request/response body bytes stored in ``CapturedExchange`` previews.
    public var maxBodyCaptureBytes: Int

    public init(
        host: String = "127.0.0.1",
        port: Int = 8888,
        sslDecryptionEnabled: Bool = true,
        sslIncludeHosts: [String] = [],
        sslExcludeHosts: [String] = [],
        allowInsecureUpstreamTLS: Bool = false,
        maxBodyCaptureBytes: Int = 256 * 1024
    ) {
        self.host = host
        self.port = port
        self.sslDecryptionEnabled = sslDecryptionEnabled
        self.sslIncludeHosts = sslIncludeHosts
        self.sslExcludeHosts = sslExcludeHosts
        self.allowInsecureUpstreamTLS = allowInsecureUpstreamTLS
        self.maxBodyCaptureBytes = max(1024, maxBodyCaptureBytes)
    }
}

/// Errors raised by ``CaptureProxyServer``.
public enum CaptureProxyError: Error, LocalizedError, Sendable {
    case alreadyRunning(port: Int)
    case bindFailed(host: String, port: Int, reason: String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning(let port):
            "Capture proxy is already listening on port \(port)."
        case .bindFailed(let host, let port, let reason):
            "Could not bind capture proxy on \(host):\(port): \(reason)"
        }
    }
}

/// Local HTTP and MITM HTTPS capture proxy server built on SwiftNIO.
///
/// Uses `MultiThreadedEventLoopGroup.singleton` and fully async `start()` / `stop()` lifecycle
/// methods (never calling `.wait()` or `syncShutdownGracefully()`).
public actor CaptureProxyServer {
    public let certificateAuthority: ProxyCertificateAuthority

    private var serverChannel: Channel?
    private var configuration: CaptureProxyConfiguration
    private let runtime: ProxyRuntimeState
    private var subscribers: [UUID: AsyncStream<CapturedExchange>.Continuation] = [:]

    public private(set) var isRunning: Bool = false
    public private(set) var boundPort: Int?

    public init(
        configuration: CaptureProxyConfiguration = CaptureProxyConfiguration(),
        certificateAuthority: ProxyCertificateAuthority? = nil,
        mapLocalRules: [ProxyMapLocalRule] = [],
        openAPISpec: ParsedSpec? = nil
    ) throws {
        let ca = try certificateAuthority ?? ProxyCertificateAuthority()
        self.certificateAuthority = ca
        self.configuration = configuration
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(group: MultiThreadedEventLoopGroup.singleton, pool: pool)
        let matcher = openAPISpec.map { OpenAPITrafficMatcher(parsed: $0) }
        self.runtime = ProxyRuntimeState(
            configuration: configuration,
            certificateAuthority: ca,
            transport: transport,
            mapLocalRules: mapLocalRules,
            matcher: matcher
        )
    }

    /// Returns a live stream of captured exchanges emitted while the proxy runs.
    public func exchanges() -> AsyncStream<CapturedExchange> {
        let id = UUID()
        return AsyncStream { continuation in
            subscribers[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSubscriber(id) }
            }
        }
    }

    private func removeSubscriber(_ id: UUID) {
        subscribers.removeValue(forKey: id)
    }

    private func broadcast(_ exchange: CapturedExchange) {
        for continuation in subscribers.values {
            continuation.yield(exchange)
        }
    }

    // MARK: - Live Configuration Updates

    public func currentConfiguration() -> CaptureProxyConfiguration {
        configuration
    }

    public func setSSLDecryptionEnabled(_ enabled: Bool) {
        configuration.sslDecryptionEnabled = enabled
        runtime.setConfiguration(configuration)
    }

    public func setSSLHostFilters(include: [String], exclude: [String]) {
        configuration.sslIncludeHosts = include
        configuration.sslExcludeHosts = exclude
        runtime.setConfiguration(configuration)
    }

    public func setAllowInsecureUpstreamTLS(_ allow: Bool) {
        configuration.allowInsecureUpstreamTLS = allow
        runtime.setConfiguration(configuration)
    }

    public func setMapLocalRules(_ rules: [ProxyMapLocalRule]) {
        runtime.setMapLocalRules(rules)
    }

    public func mapLocalRules() -> [ProxyMapLocalRule] {
        runtime.snapshot().mapLocalRules
    }

    /// Attaches (or detaches when `nil`) an OpenAPI spec for live response validation on captured traffic.
    public func attachOpenAPISpec(_ parsed: ParsedSpec?) {
        runtime.setMatcher(parsed.map { OpenAPITrafficMatcher(parsed: $0) })
    }

    /// Attaches a pre-built `APISpec` and `ResponseValidator` for live response validation.
    public func attachOpenAPISpec(_ spec: APISpec, validator: ResponseValidator) {
        runtime.setMatcher(OpenAPITrafficMatcher(spec: spec, validator: validator))
    }

    // MARK: - Lifecycle

    /// Starts listening on `configuration.host` and `port` (or `configuration.port`), returning the actual bound port.
    @discardableResult
    public func start(port overridePort: Int? = nil) async throws -> Int {
        if isRunning, let boundPort {
            throw CaptureProxyError.alreadyRunning(port: boundPort)
        }

        if let overridePort {
            configuration.port = overridePort
            runtime.setConfiguration(configuration)
        }

        let runtime = self.runtime
        runtime.setEmitter { [weak self] exchange in
            Task { await self?.broadcast(exchange) }
        }

        let host = configuration.host
        let port = configuration.port

        let channel: Channel
        do {
            channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
                .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
                .childChannelInitializer { childChannel in
                    childChannel.eventLoop.makeCompletedFuture {
                        runtime.trackClientChannel(childChannel)
                        let sync = childChannel.pipeline.syncOperations
                        try sync.addHandler(ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .forwardBytes)), name: ProxyPipelineNames.httpDecoder)
                        try sync.addHandler(HTTPResponseEncoder(), name: ProxyPipelineNames.httpEncoder)
                        try sync.addHandler(ProxyHTTPHandler(mode: .plainOrConnect, runtime: runtime), name: ProxyPipelineNames.proxyHandler)
                    }
                }
                .bind(host: host, port: port)
                .get()
        } catch {
            throw CaptureProxyError.bindFailed(host: host, port: port, reason: "\(error)")
        }

        let actualPort = channel.localAddress?.port ?? port
        self.serverChannel = channel
        self.boundPort = actualPort
        self.isRunning = true
        return actualPort
    }

    /// Stops accepting new connections, closes active proxy tunnels, and releases pooled upstream connections.
    public func stop() async {
        let ch = serverChannel
        serverChannel = nil
        isRunning = false
        boundPort = nil

        if let ch {
            try? await ch.close().get()
        }

        let clients = runtime.drainClientChannels()
        for client in clients {
            try? await client.close().get()
        }
        runtime.transport.closeAllConnections()
    }
}

// MARK: - Internal Pipeline Names & Shared State

private enum ProxyPipelineNames {
    static let httpDecoder = "specly.proxy.httpDecoder"
    static let httpEncoder = "specly.proxy.httpEncoder"
    static let proxyHandler = "specly.proxy.handler"
    static let sslServer = "specly.proxy.sslServer"
}

private final class ProxyRuntimeState: @unchecked Sendable {
    struct Snapshot: Sendable {
        var configuration: CaptureProxyConfiguration
        var mapLocalRules: [ProxyMapLocalRule]
        var matcher: OpenAPITrafficMatcher?
        var emit: (@Sendable (CapturedExchange) -> Void)?
    }

    let certificateAuthority: ProxyCertificateAuthority
    let transport: NIOHTTPTransport

    private let lock = NSLock()
    private var configuration: CaptureProxyConfiguration
    private var mapLocalRules: [ProxyMapLocalRule]
    private var matcher: OpenAPITrafficMatcher?
    private var emitter: (@Sendable (CapturedExchange) -> Void)?
    private var clientChannels: [ObjectIdentifier: Channel] = [:]

    init(
        configuration: CaptureProxyConfiguration,
        certificateAuthority: ProxyCertificateAuthority,
        transport: NIOHTTPTransport,
        mapLocalRules: [ProxyMapLocalRule],
        matcher: OpenAPITrafficMatcher?
    ) {
        self.configuration = configuration
        self.certificateAuthority = certificateAuthority
        self.transport = transport
        self.mapLocalRules = mapLocalRules
        self.matcher = matcher
    }

    func setConfiguration(_ configuration: CaptureProxyConfiguration) {
        lock.withLock { self.configuration = configuration }
    }

    func setMapLocalRules(_ rules: [ProxyMapLocalRule]) {
        lock.withLock { self.mapLocalRules = rules }
    }

    func setMatcher(_ matcher: OpenAPITrafficMatcher?) {
        lock.withLock { self.matcher = matcher }
    }

    func setEmitter(_ emitter: @escaping @Sendable (CapturedExchange) -> Void) {
        lock.withLock { self.emitter = emitter }
    }

    func snapshot() -> Snapshot {
        lock.withLock {
            Snapshot(
                configuration: configuration,
                mapLocalRules: mapLocalRules,
                matcher: matcher,
                emit: emitter
            )
        }
    }

    func emit(_ exchange: CapturedExchange) {
        let callback = lock.withLock { emitter }
        callback?(exchange)
    }

    func trackClientChannel(_ channel: Channel) {
        let id = ObjectIdentifier(channel)
        lock.withLock {
            clientChannels[id] = channel
        }
        channel.closeFuture.whenComplete { [weak self] _ in
            self?.lock.withLock {
                _ = self?.clientChannels.removeValue(forKey: id)
            }
        }
    }

    func drainClientChannels() -> [Channel] {
        lock.withLock {
            let values = Array(clientChannels.values)
            clientChannels.removeAll()
            return values
        }
    }
}

// MARK: - SwiftNIO HTTP / CONNECT / MITM Handler

private final class ProxyHTTPHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    enum Mode: Sendable {
        case plainOrConnect
        case decryptedHTTPS(host: String, port: Int)
    }

    private let mode: Mode
    private let runtime: ProxyRuntimeState

    private var currentHead: HTTPRequestHead?
    private var currentBody = Data()
    private var upgrading = false

    init(mode: Mode, runtime: ProxyRuntimeState) {
        self.mode = mode
        self.runtime = runtime
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !upgrading else { return }
        let part = unwrapInboundIn(data)
        switch part {
        case .head(let head):
            currentHead = head
            currentBody.removeAll(keepingCapacity: true)
        case .body(var buffer):
            if let bytes = buffer.readBytes(length: buffer.readableBytes) {
                currentBody.append(contentsOf: bytes)
            }
        case .end:
            guard let head = currentHead else { return }
            let body = currentBody
            currentHead = nil
            currentBody.removeAll(keepingCapacity: false)

            if case .plainOrConnect = mode, head.method == .CONNECT {
                upgrading = true
                handleConnect(head: head, channel: context.channel)
            } else {
                handleHTTPRequest(head: head, body: body, channel: context.channel)
            }
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }

    // MARK: - CONNECT (MITM Decryption or Passthrough Tunnel)

    private func handleConnect(head: HTTPRequestHead, channel: Channel) {
        guard let (targetHost, targetPort) = Self.parseHostPort(head.uri, defaultPort: 443) else {
            sendImmediateTextError(on: channel, status: .badRequest, message: "Invalid CONNECT target: \(head.uri)")
            return
        }

        // Pause socket reads until pipeline upgrade finishes so TLS ClientHello bytes never hit the old HTTP decoder.
        _ = channel.setOption(.autoRead, value: false)

        let snap = runtime.snapshot()
        let shouldDecrypt = snap.configuration.sslDecryptionEnabled &&
            ProxyHostPattern.isAllowed(
                host: targetHost,
                includePatterns: snap.configuration.sslIncludeHosts,
                excludePatterns: snap.configuration.sslExcludeHosts
            )

        if shouldDecrypt {
            upgradeToMITM(targetHost: targetHost, targetPort: targetPort, channel: channel)
        } else {
            upgradeToPassthroughTunnel(targetHost: targetHost, targetPort: targetPort, requestHeaders: head.headers, channel: channel)
        }
    }

    private func upgradeToMITM(targetHost: String, targetPort: Int, channel: Channel) {
        let ca = runtime.certificateAuthority
        let runtime = self.runtime

        Task.detached(priority: .userInitiated) {
            let sslContextResult: Result<NIOSSLContext, Error> = Result {
                try ca.sslContext(forHost: targetHost)
            }

            channel.eventLoop.execute {
                switch sslContextResult {
                case .failure(let error):
                    let authority = Self.formatAuthority(host: targetHost, port: targetPort, defaultPort: 443)
                    runtime.emit(CapturedExchange(
                        scheme: "https",
                        host: targetHost,
                        port: targetPort,
                        method: "CONNECT",
                        path: "/",
                        fullURL: "https://\(authority)",
                        isHTTPS: true,
                        isTunnelOnly: true,
                        statusCode: 502,
                        statusReason: "Bad Gateway",
                        error: "TLS certificate minting failed: \(error.localizedDescription)"
                    ))
                    Self.writeRawAndClose(channel: channel, statusLine: "502 Bad Gateway", body: "Certificate error: \(error.localizedDescription)")

                case .success(let sslContext):
                    let pipeline = channel.pipeline
                    let removeEncoder = pipeline.removeHandler(name: ProxyPipelineNames.httpEncoder)
                    let removeDecoder = pipeline.removeHandler(name: ProxyPipelineNames.httpDecoder)
                    let removeProxy = pipeline.removeHandler(name: ProxyPipelineNames.proxyHandler)

                    removeEncoder.and(removeDecoder).and(removeProxy).whenComplete { removalResult in
                        switch removalResult {
                        case .failure:
                            channel.close(promise: nil)
                        case .success:
                            let established = channel.allocator.buffer(string: "HTTP/1.1 200 Connection Established\r\n\r\n")
                            channel.writeAndFlush(established).whenComplete { writeResult in
                                switch writeResult {
                                case .failure:
                                    channel.close(promise: nil)
                                case .success:
                                    do {
                                        let sync = channel.pipeline.syncOperations
                                        try sync.addHandler(NIOSSLServerHandler(context: sslContext), name: ProxyPipelineNames.sslServer)
                                        try sync.addHandler(ByteToMessageHandler(HTTPRequestDecoder(leftOverBytesStrategy: .dropBytes)), name: ProxyPipelineNames.httpDecoder)
                                        try sync.addHandler(HTTPResponseEncoder(), name: ProxyPipelineNames.httpEncoder)
                                        try sync.addHandler(ProxyHTTPHandler(mode: .decryptedHTTPS(host: targetHost, port: targetPort), runtime: runtime), name: ProxyPipelineNames.proxyHandler)
                                        _ = channel.setOption(.autoRead, value: true)
                                        channel.read()
                                    } catch {
                                        channel.close(promise: nil)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    private func upgradeToPassthroughTunnel(
        targetHost: String,
        targetPort: Int,
        requestHeaders: HTTPHeaders,
        channel: Channel
    ) {
        let start = Date()
        let runtime = self.runtime
        let capturedHeaders = requestHeaders.map { HTTPHeader($0.name, $0.value) }
        let authority = Self.formatAuthority(host: targetHost, port: targetPort, defaultPort: 443)

        ClientBootstrap(group: channel.eventLoop)
            .connectTimeout(.seconds(10))
            .channelOption(.tcpOption(.tcp_nodelay), value: 1)
            .connect(host: targetHost, port: targetPort)
            .whenComplete { result in
                let elapsedMs = max(0, Int((Date().timeIntervalSince(start) * 1000).rounded()))
                switch result {
                case .failure(let error):
                    runtime.emit(CapturedExchange(
                        scheme: "https",
                        host: targetHost,
                        port: targetPort,
                        method: "CONNECT",
                        path: "/",
                        fullURL: "https://\(authority)",
                        isHTTPS: true,
                        isTunnelOnly: true,
                        requestHeaders: capturedHeaders,
                        statusCode: 502,
                        statusReason: "Bad Gateway",
                        durationMs: elapsedMs,
                        error: "Upstream tunnel connect failed: \(error)"
                    ))
                    Self.writeRawAndClose(channel: channel, statusLine: "502 Bad Gateway", body: "Upstream connect failed")

                case .success(let upstream):
                    let pipeline = channel.pipeline
                    let removeEncoder = pipeline.removeHandler(name: ProxyPipelineNames.httpEncoder)
                    let removeDecoder = pipeline.removeHandler(name: ProxyPipelineNames.httpDecoder)
                    let removeProxy = pipeline.removeHandler(name: ProxyPipelineNames.proxyHandler)

                    removeEncoder.and(removeDecoder).and(removeProxy).whenComplete { removalResult in
                        switch removalResult {
                        case .failure:
                            upstream.close(promise: nil)
                            channel.close(promise: nil)
                        case .success:
                            let established = channel.allocator.buffer(string: "HTTP/1.1 200 Connection Established\r\n\r\n")
                            channel.writeAndFlush(established).whenComplete { writeResult in
                                switch writeResult {
                                case .failure:
                                    upstream.close(promise: nil)
                                    channel.close(promise: nil)
                                case .success:
                                    do {
                                        try channel.pipeline.syncOperations.addHandler(TunnelRelayHandler(peer: upstream))
                                        try upstream.pipeline.syncOperations.addHandler(TunnelRelayHandler(peer: channel))
                                        _ = channel.setOption(.autoRead, value: true)
                                        channel.read()
                                        runtime.emit(CapturedExchange(
                                            scheme: "https",
                                            host: targetHost,
                                            port: targetPort,
                                            method: "CONNECT",
                                            path: "/",
                                            fullURL: "https://\(authority)",
                                            isHTTPS: true,
                                            isTunnelOnly: true,
                                            requestHeaders: capturedHeaders,
                                            statusCode: 200,
                                            statusReason: "Connection Established",
                                            durationMs: elapsedMs
                                        ))
                                    } catch {
                                        upstream.close(promise: nil)
                                        channel.close(promise: nil)
                                    }
                                }
                            }
                        }
                    }
                }
            }
    }

    // MARK: - HTTP & Decrypted HTTPS Request Forwarding / Map Local

    private func handleHTTPRequest(head: HTTPRequestHead, body: Data, channel: Channel) {
        guard let target = Self.resolveTarget(head: head, mode: mode) else {
            sendImmediateTextError(on: channel, status: .badRequest, message: "Cannot determine target host for '\(head.uri)'")
            return
        }

        let start = Date()
        let method = head.method.rawValue
        let requestHeaders = head.headers.map { HTTPHeader($0.name, $0.value) }
        let keepAlive = head.isKeepAlive
        let runtime = self.runtime
        let snapshot = runtime.snapshot()
        let maxCapture = snapshot.configuration.maxBodyCaptureBytes
        let requestBodyPreview = Self.bodyPreview(data: body, maxBytes: maxCapture)

        // 1. Check enabled Map Local rules before hitting upstream.
        if let rule = snapshot.mapLocalRules.first(where: { $0.matches(method: method, host: target.host, path: target.path) }) {
            Task.detached(priority: .userInitiated) {
                do {
                    let mockedBody = try rule.resolveBodyData()
                    let status = HTTPResponseStatus(statusCode: rule.statusCode)
                    let responseHeaders: [HTTPHeader] = [
                        HTTPHeader("Content-Type", rule.contentType),
                        HTTPHeader("Content-Length", String(mockedBody.count)),
                        HTTPHeader("X-Specly-Map-Local", rule.name),
                    ]
                    let elapsedMs = max(0, Int((Date().timeIntervalSince(start) * 1000).rounded()))
                    let validation = snapshot.matcher?.validate(
                        method: method,
                        path: target.path,
                        status: rule.statusCode,
                        contentType: rule.contentType,
                        body: mockedBody
                    )

                    let exchange = CapturedExchange(
                        scheme: target.scheme,
                        host: target.host,
                        port: target.port,
                        method: method,
                        path: target.path,
                        fullURL: target.fullURL,
                        isHTTPS: target.scheme == "https",
                        isTunnelOnly: false,
                        mappedLocally: true,
                        matchedRuleName: rule.name,
                        requestHeaders: requestHeaders,
                        requestBodyPreview: requestBodyPreview,
                        requestBodyBytes: body.count,
                        statusCode: rule.statusCode,
                        statusReason: status.reasonPhrase,
                        responseHeaders: responseHeaders,
                        responseBodyPreview: Self.bodyPreview(data: mockedBody, maxBytes: maxCapture),
                        responseBodyBytes: mockedBody.count,
                        durationMs: elapsedMs,
                        specValidation: validation
                    )
                    runtime.emit(exchange)

                    Self.writeHTTPResponse(
                        on: channel,
                        status: status,
                        headers: responseHeaders,
                        body: method.uppercased() == "HEAD" ? Data() : mockedBody,
                        keepAlive: keepAlive
                    )
                } catch {
                    let elapsedMs = max(0, Int((Date().timeIntervalSince(start) * 1000).rounded()))
                    let errMsg = error.localizedDescription
                    let exchange = CapturedExchange(
                        scheme: target.scheme,
                        host: target.host,
                        port: target.port,
                        method: method,
                        path: target.path,
                        fullURL: target.fullURL,
                        isHTTPS: target.scheme == "https",
                        isTunnelOnly: false,
                        mappedLocally: true,
                        matchedRuleName: rule.name,
                        requestHeaders: requestHeaders,
                        requestBodyPreview: requestBodyPreview,
                        requestBodyBytes: body.count,
                        statusCode: 500,
                        statusReason: "Internal Server Error",
                        durationMs: elapsedMs,
                        error: errMsg
                    )
                    runtime.emit(exchange)
                    Self.writeHTTPResponse(
                        on: channel,
                        status: .internalServerError,
                        headers: [HTTPHeader("Content-Type", "text/plain; charset=utf-8")],
                        body: Data(errMsg.utf8),
                        keepAlive: false
                    )
                }
            }
            return
        }

        // 2. Forward upstream via NIOHTTPTransport.
        Task.detached(priority: .userInitiated) {
            let upstreamHeaders = Self.filterHopByHopHeaders(requestHeaders)
            let contentType = upstreamHeaders.first(named: "Content-Type")
            let upstreamBody: Body = body.isEmpty
                ? .none
                : .raw(content: String(decoding: body, as: UTF8.self), contentType: contentType)

            let resolved = ResolvedRequest(
                method: method,
                url: target.fullURL,
                headers: upstreamHeaders,
                body: upstreamBody
            )
            let options = TransportOptions(
                timeout: .seconds(60),
                connectTimeout: .seconds(15),
                allowInsecureTLS: snapshot.configuration.allowInsecureUpstreamTLS,
                httpVersion: .automatic,
                followRedirects: false,
                decompress: true,
                addDefaultHeaders: false,
                reuseConnections: true,
                proxy: .none
            )

            do {
                let record = try await runtime.transport.send(resolved, options: options)
                let elapsedMs = max(0, Int((Date().timeIntervalSince(start) * 1000).rounded()))
                let responseContentType = record.headers.first(named: "Content-Type")
                let validation = snapshot.matcher?.validate(
                    method: method,
                    path: target.path,
                    status: record.status,
                    contentType: responseContentType,
                    body: record.body
                )

                let clientHeaders = Self.prepareClientResponseHeaders(
                    record.headers,
                    bodyCount: record.body.count,
                    didDecompress: record.decodedContentEncoding != nil,
                    isHeadRequest: method.uppercased() == "HEAD"
                )
                let status = HTTPResponseStatus(statusCode: record.status, reasonPhrase: record.reason)

                let exchange = CapturedExchange(
                    scheme: target.scheme,
                    host: target.host,
                    port: target.port,
                    method: method,
                    path: target.path,
                    fullURL: target.fullURL,
                    isHTTPS: target.scheme == "https",
                    isTunnelOnly: false,
                    mappedLocally: false,
                    requestHeaders: requestHeaders,
                    requestBodyPreview: requestBodyPreview,
                    requestBodyBytes: body.count,
                    statusCode: record.status,
                    statusReason: record.reason.isEmpty ? status.reasonPhrase : record.reason,
                    responseHeaders: record.headers,
                    responseBodyPreview: Self.bodyPreview(data: record.body, maxBytes: maxCapture),
                    responseBodyBytes: record.body.count,
                    durationMs: elapsedMs,
                    specValidation: validation
                )
                runtime.emit(exchange)

                let noBodyStatus = record.status == 204 || record.status == 304 || (100..<200).contains(record.status)
                let payload = (method.uppercased() == "HEAD" || noBodyStatus) ? Data() : record.body
                Self.writeHTTPResponse(
                    on: channel,
                    status: status,
                    headers: clientHeaders,
                    body: payload,
                    keepAlive: keepAlive
                )
            } catch {
                let elapsedMs = max(0, Int((Date().timeIntervalSince(start) * 1000).rounded()))
                let errMsg = "\(error)"
                let exchange = CapturedExchange(
                    scheme: target.scheme,
                    host: target.host,
                    port: target.port,
                    method: method,
                    path: target.path,
                    fullURL: target.fullURL,
                    isHTTPS: target.scheme == "https",
                    isTunnelOnly: false,
                    mappedLocally: false,
                    requestHeaders: requestHeaders,
                    requestBodyPreview: requestBodyPreview,
                    requestBodyBytes: body.count,
                    statusCode: 502,
                    statusReason: "Bad Gateway",
                    durationMs: elapsedMs,
                    error: errMsg
                )
                runtime.emit(exchange)
                Self.writeHTTPResponse(
                    on: channel,
                    status: .badGateway,
                    headers: [HTTPHeader("Content-Type", "text/plain; charset=utf-8")],
                    body: Data("Proxy upstream error: \(errMsg)".utf8),
                    keepAlive: false
                )
            }
        }
    }

    // MARK: - HTTP Framing & Target Resolution Helpers

    private struct ResolvedTarget {
        let scheme: String
        let host: String
        let port: Int
        let path: String
        let fullURL: String
    }

    private static func resolveTarget(head: HTTPRequestHead, mode: Mode) -> ResolvedTarget? {
        switch mode {
        case .decryptedHTTPS(let tunnelHost, let tunnelPort):
            let path: String
            if head.uri.hasPrefix("http://") || head.uri.hasPrefix("https://"),
               let comps = URLComponents(string: head.uri) {
                var p = comps.percentEncodedPath.isEmpty ? "/" : comps.percentEncodedPath
                if let q = comps.percentEncodedQuery { p += "?" + q }
                path = p
            } else {
                path = head.uri.isEmpty ? "/" : (head.uri.hasPrefix("/") ? head.uri : "/" + head.uri)
            }
            let authority = formatAuthority(host: tunnelHost, port: tunnelPort, defaultPort: 443)
            return ResolvedTarget(
                scheme: "https",
                host: tunnelHost,
                port: tunnelPort,
                path: path,
                fullURL: "https://\(authority)\(path)"
            )

        case .plainOrConnect:
            if head.uri.lowercased().hasPrefix("http://") || head.uri.lowercased().hasPrefix("https://"),
               let comps = URLComponents(string: head.uri),
               let scheme = comps.scheme?.lowercased(),
               var host = comps.host, !host.isEmpty {
                if host.hasPrefix("[") && host.hasSuffix("]") {
                    host = String(host.dropFirst().dropLast())
                }
                let defaultPort = scheme == "https" ? 443 : 80
                let port = comps.port ?? defaultPort
                var path = comps.percentEncodedPath.isEmpty ? "/" : comps.percentEncodedPath
                if let q = comps.percentEncodedQuery { path += "?" + q }
                let authority = formatAuthority(host: host, port: port, defaultPort: defaultPort)
                return ResolvedTarget(
                    scheme: scheme,
                    host: host,
                    port: port,
                    path: path,
                    fullURL: "\(scheme)://\(authority)\(path)"
                )
            }
            guard let hostHeader = head.headers.first(name: "Host"),
                  let (host, port) = parseHostPort(hostHeader, defaultPort: 80) else {
                return nil
            }
            let path = head.uri.isEmpty ? "/" : (head.uri.hasPrefix("/") ? head.uri : "/" + head.uri)
            let authority = formatAuthority(host: host, port: port, defaultPort: 80)
            return ResolvedTarget(
                scheme: "http",
                host: host,
                port: port,
                path: path,
                fullURL: "http://\(authority)\(path)"
            )
        }
    }

    static func parseHostPort(_ raw: String, defaultPort: Int) -> (host: String, port: Int)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasPrefix("[") {
            guard let close = trimmed.firstIndex(of: "]") else { return nil }
            let host = String(trimmed[trimmed.index(after: trimmed.startIndex)..<close])
            let rest = trimmed[trimmed.index(after: close)...]
            if rest.isEmpty { return (host, defaultPort) }
            guard rest.hasPrefix(":"), let port = Int(rest.dropFirst()), (1...65535).contains(port) else {
                return nil
            }
            return (host, port)
        }
        if let colon = trimmed.lastIndex(of: ":"), !trimmed[..<colon].contains(":") {
            let host = String(trimmed[..<colon])
            guard !host.isEmpty, let port = Int(trimmed[trimmed.index(after: colon)...]), (1...65535).contains(port) else {
                return nil
            }
            return (host, port)
        }
        return (trimmed, defaultPort)
    }

    private static func formatAuthority(host: String, port: Int, defaultPort: Int) -> String {
        let hostText = host.contains(":") ? "[\(host)]" : host
        return port == defaultPort ? hostText : "\(hostText):\(port)"
    }

    private static let requestHopByHopHeaders: Set<String> = [
        "host",
        "connection",
        "proxy-connection",
        "proxy-authorization",
        "keep-alive",
        "transfer-encoding",
        "content-length",
        "te",
        "trailer",
        "upgrade",
    ]

    private static func filterHopByHopHeaders(_ headers: [HTTPHeader]) -> [HTTPHeader] {
        headers.filter { !requestHopByHopHeaders.contains($0.name.lowercased()) }
    }

    private static let responseHopByHopHeaders: Set<String> = [
        "connection",
        "proxy-connection",
        "keep-alive",
        "transfer-encoding",
        "content-length",
        "te",
        "trailer",
        "upgrade",
    ]

    private static func prepareClientResponseHeaders(
        _ headers: [HTTPHeader],
        bodyCount: Int,
        didDecompress: Bool,
        isHeadRequest: Bool
    ) -> [HTTPHeader] {
        var out: [HTTPHeader] = []
        var originalContentLength: String?
        for header in headers {
            let lower = header.name.lowercased()
            if lower == "content-length" {
                originalContentLength = header.value
                continue
            }
            if responseHopByHopHeaders.contains(lower) { continue }
            if didDecompress && lower == "content-encoding" { continue }
            out.append(header)
        }
        if isHeadRequest, let originalContentLength {
            out.append(HTTPHeader("Content-Length", originalContentLength))
        } else {
            out.append(HTTPHeader("Content-Length", String(bodyCount)))
        }
        return out
    }

    private static func bodyPreview(data: Data, maxBytes: Int) -> String {
        guard !data.isEmpty else { return "" }
        let slice = data.count > maxBytes ? data.prefix(maxBytes) : data
        if let text = String(data: slice, encoding: .utf8) {
            return text
        }
        return "<binary \(data.count) bytes>"
    }

    private func sendImmediateTextError(on channel: Channel, status: HTTPResponseStatus, message: String) {
        Self.writeHTTPResponse(
            on: channel,
            status: status,
            headers: [HTTPHeader("Content-Type", "text/plain; charset=utf-8")],
            body: Data(message.utf8),
            keepAlive: false
        )
    }

    private static func writeHTTPResponse(
        on channel: Channel,
        status: HTTPResponseStatus,
        headers: [HTTPHeader],
        body: Data,
        keepAlive: Bool
    ) {
        channel.eventLoop.execute {
            guard channel.isActive else { return }
            var nioHeaders = HTTPHeaders()
            var hasContentLength = false
            for header in headers {
                if header.name.caseInsensitiveCompare("Content-Length") == .orderedSame {
                    hasContentLength = true
                }
                nioHeaders.add(name: header.name, value: header.value)
            }
            if !hasContentLength {
                nioHeaders.replaceOrAdd(name: "Content-Length", value: String(body.count))
            }
            nioHeaders.replaceOrAdd(name: "Connection", value: keepAlive ? "keep-alive" : "close")

            let head = HTTPResponseHead(version: .http1_1, status: status, headers: nioHeaders)
            channel.write(HTTPServerResponsePart.head(head), promise: nil)
            if !body.isEmpty {
                var buf = channel.allocator.buffer(capacity: body.count)
                buf.writeBytes(body)
                channel.write(HTTPServerResponsePart.body(.byteBuffer(buf)), promise: nil)
            }
            let flushFuture = channel.writeAndFlush(HTTPServerResponsePart.end(nil))
            if !keepAlive {
                flushFuture.whenComplete { _ in
                    channel.close(promise: nil)
                }
            }
        }
    }

    private static func writeRawAndClose(channel: Channel, statusLine: String, body: String) {
        let payload = "HTTP/1.1 \(statusLine)\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
        let buf = channel.allocator.buffer(string: payload)
        channel.writeAndFlush(buf).whenComplete { _ in
            channel.close(promise: nil)
        }
    }
}

/// Bidirectionally relays raw TCP bytes for non-decrypted HTTPS `CONNECT` passthrough tunnels.
private final class TunnelRelayHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer

    private let peer: Channel

    init(peer: Channel) {
        self.peer = peer
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        peer.writeAndFlush(unwrapInboundIn(data), promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        peer.close(promise: nil)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        peer.close(promise: nil)
        context.close(promise: nil)
    }
}
