import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1
import NIOSSL
import NIOTLS
import SpeclyCore

/// Configuration for an ``SSEClient`` streaming connection.
public struct SSEOptions: Sendable {
    /// TCP connect timeout.
    public var connectTimeout: Duration
    /// Accept self-signed or untrusted TLS certificates. Off by default.
    public var allowInsecureTLS: Bool
    /// Add default `User-Agent` when not present on the request.
    public var addDefaultHeaders: Bool
    public var userAgent: String
    /// Optional cookie jar for sending and storing cookies.
    public var cookieJar: CookieJar?
    /// Root directory for resolving relative file bodies.
    public var fileRoot: URL?
    /// Optional `Last-Event-ID` header value for resuming a stream.
    public var lastEventID: String?

    public init(
        connectTimeout: Duration = .seconds(10),
        allowInsecureTLS: Bool = false,
        addDefaultHeaders: Bool = true,
        userAgent: String = TransportOptions.defaultUserAgent,
        cookieJar: CookieJar? = nil,
        fileRoot: URL? = nil,
        lastEventID: String? = nil
    ) {
        self.connectTimeout = connectTimeout
        self.allowInsecureTLS = allowInsecureTLS
        self.addDefaultHeaders = addDefaultHeaders
        self.userAgent = userAgent
        self.cookieJar = cookieJar
        self.fileRoot = fileRoot
        self.lastEventID = lastEventID
    }

    public init(from options: TransportOptions, lastEventID: String? = nil) {
        self.init(
            connectTimeout: options.connectTimeout,
            allowInsecureTLS: options.allowInsecureTLS,
            addDefaultHeaders: options.addDefaultHeaders,
            userAgent: options.userAgent,
            cookieJar: options.cookieJar,
            fileRoot: options.fileRoot,
            lastEventID: lastEventID
        )
    }
}

/// Initial HTTP response metadata emitted as soon as response headers arrive for an SSE stream.
public struct SSEStreamResponse: Equatable, Sendable {
    public var status: Int
    public var reason: String
    public var httpVersion: String
    public var headers: [HTTPHeader]
    /// Time to first response byte in milliseconds.
    public var ttfbMs: Double
    public var remoteAddress: String?
    public var sent: SentRequest

    /// True when the response declares `Content-Type: text/event-stream`.
    public var isEventStream: Bool {
        headers.first(named: "Content-Type")?.lowercased().contains("text/event-stream") ?? false
    }

    public init(
        status: Int,
        reason: String,
        httpVersion: String,
        headers: [HTTPHeader],
        ttfbMs: Double,
        remoteAddress: String?,
        sent: SentRequest
    ) {
        self.status = status
        self.reason = reason
        self.httpVersion = httpVersion
        self.headers = headers
        self.ttfbMs = ttfbMs
        self.remoteAddress = remoteAddress
        self.sent = sent
    }
}

/// Incremental items emitted by ``SSEClient`` as bytes arrive over the wire.
public enum SSEStreamItem: Sendable {
    /// Emitted immediately when HTTP response headers arrive.
    case opened(SSEStreamResponse)
    /// Emitted immediately as each complete SSE frame is parsed from incoming chunks.
    case event(SSEEvent, receivedAt: Date, elapsedMs: Double)
    /// Emitted when the server cleanly closes the stream.
    case completed(totalEvents: Int, totalBytes: Int, elapsedMs: Double)
}

/// Incremental SwiftNIO Server-Sent Events (`text/event-stream`) client.
///
/// Streams response headers and parsed ``SSEEvent`` items over an `AsyncThrowingStream`
/// directly as chunks arrive from the socket — never buffering until EOF. Supports GET, POST
/// (e.g. OpenAI / Anthropic chat completions), custom headers, request bodies, `Last-Event-ID`,
/// TLS SNI, and clean cancellation that immediately closes the underlying NIO channel.
public struct SSEClient: Sendable {
    private let group: EventLoopGroup

    public init(group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) {
        self.group = group
    }

    /// Opens an SSE stream for a ``ResolvedRequest``.
    ///
    /// Cancelling the consuming task (or dropping the stream) closes the underlying NIO channel.
    public func stream(_ request: ResolvedRequest, options: SSEOptions = .init()) -> AsyncThrowingStream<SSEStreamItem, Error> {
        AsyncThrowingStream { continuation in
            let channelBox = SSEChannelBox()
            let group = self.group

            let task = Task {
                do {
                    try await Self.run(
                        request: request,
                        options: options,
                        group: group,
                        channelBox: channelBox,
                        continuation: continuation
                    )
                } catch is CancellationError {
                    channelBox.close()
                    continuation.finish()
                } catch {
                    channelBox.close()
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
                channelBox.close()
            }
        }
    }

    /// Convenience overload for streaming directly from a URL, method, headers, and raw body bytes.
    public func stream(
        url: String,
        method: String = "GET",
        headers: [HTTPHeader] = [],
        body: Data? = nil,
        lastEventID: String? = nil,
        options: SSEOptions = .init()
    ) -> AsyncThrowingStream<SSEStreamItem, Error> {
        var opts = options
        if let lastEventID { opts.lastEventID = lastEventID }
        let bodyValue: Body
        if let body, !body.isEmpty {
            let contentType = headers.first(named: "Content-Type") ?? "application/json"
            bodyValue = .raw(content: String(decoding: body, as: UTF8.self), contentType: contentType)
        } else {
            bodyValue = .none
        }
        let req = ResolvedRequest(method: method, url: url, headers: headers, body: bodyValue)
        return stream(req, options: opts)
    }

    // MARK: Connection & pipeline

    private static func run(
        request: ResolvedRequest,
        options: SSEOptions,
        group: EventLoopGroup,
        channelBox: SSEChannelBox,
        continuation: AsyncThrowingStream<SSEStreamItem, Error>.Continuation
    ) async throws {
        let clock = Clock()
        let target = try NIOHTTPTransport.parse(request.url)
        let bodyPlan = try RequestBodyEncoder.plan(request.body, fileRoot: options.fileRoot)
        let bodyBytes = try bodyPlan.readAll()

        let headers = try buildHeaders(
            for: request,
            target: target,
            bodyContentType: bodyPlan.contentType,
            bodyLength: Int64(bodyBytes.count),
            options: options
        )

        try Task.checkCancellation()

        // 1. Resolve DNS off the event loop.
        let addresses: [SocketAddress]
        do {
            addresses = try await NIOThreadPool.singleton.runIfActive {
                try AddressResolution.resolveAll(host: target.host, port: target.port)
            }
        } catch {
            throw TransportError(.dns, "cannot resolve '\(target.host)': \(error)")
        }

        try Task.checkCancellation()

        // 2. Prepare TLS configuration for HTTPS.
        let useTLS = target.scheme == "https"
        let sslContext: NIOSSLContext?
        if useTLS {
            var tls = TLSConfiguration.makeClientConfiguration()
            tls.applicationProtocols = ["http/1.1"]
            if options.allowInsecureTLS { tls.certificateVerification = .none }
            do {
                sslContext = try NIOSSLContext(configuration: tls)
            } catch {
                throw TransportError(.tls, "TLS setup failed: \(error)")
            }
        } else {
            sslContext = nil
        }

        let serverName: String? = (target.host.contains(":") || target.host.allSatisfy { $0.isNumber || $0 == "." })
            ? nil
            : target.host

        // 3. Connect TCP socket.
        let eventLoop = group.next()
        let connectNanos = Int64(options.connectTimeout.components.seconds) * 1_000_000_000
            + options.connectTimeout.components.attoseconds / 1_000_000_000
        let channel: Channel
        do {
            channel = try await ClientBootstrap(group: eventLoop)
                .connectTimeout(.nanoseconds(connectNanos))
                .channelOption(.tcpOption(.tcp_nodelay), value: 1)
                .resolver(ResolvedAddresses(addresses, loop: eventLoop))
                .connect(host: target.host, port: target.port)
                .get()
        } catch {
            throw TransportError(.connect, "cannot connect to \(target.authority): \(error)")
        }

        // If cancelled while connecting, close immediately and stop.
        guard channelBox.install(channel) else {
            return
        }

        // Build exact HTTP/1.1 wire head so we record SentRequest verbatim.
        let method = request.method.uppercased()
        var headText = "\(method) \(target.requestTarget) HTTP/1.1\r\n"
        for h in headers {
            headText += "\(h.name): \(h.value)\r\n"
        }
        headText += "\r\n"
        let sentRequest = SentRequest(
            method: method,
            url: request.url,
            httpVersion: "HTTP/1.1",
            headers: headers,
            head: headText,
            body: bodyBytes
        )
        let remote = NIOHTTPTransport.describe(channel.remoteAddress)

        // 4. Install pipeline and flush the HTTP request.
        var nioHeaders = HTTPHeaders()
        for h in headers {
            nioHeaders.add(name: h.name, value: h.value)
        }
        let requestHead = HTTPRequestHead(
            version: .http1_1,
            method: HTTPMethod(rawValue: method),
            uri: target.requestTarget,
            headers: nioHeaders
        )

        try await eventLoop.submit {
            let sync = channel.pipeline.syncOperations
            if let sslContext {
                try sync.addHandler(try NIOSSLClientHandler(context: sslContext, serverHostname: serverName))
            }
            try sync.addHandler(HTTPRequestEncoder())
            try sync.addHandler(ByteToMessageHandler(HTTPResponseDecoder(leftOverBytesStrategy: .dropBytes)))
            try sync.addHandler(
                SSEChannelHandler(
                    clock: clock,
                    sent: sentRequest,
                    remoteAddress: remote,
                    cookieJar: options.cookieJar,
                    url: target.url,
                    continuation: continuation
                )
            )
            channel.write(HTTPClientRequestPart.head(requestHead), promise: nil)
            if !bodyBytes.isEmpty {
                var bodyBuf = channel.allocator.buffer(capacity: bodyBytes.count)
                bodyBuf.writeBytes(bodyBytes)
                channel.write(HTTPClientRequestPart.body(.byteBuffer(bodyBuf)), promise: nil)
            }
            channel.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
        }.get()
    }

    private static func buildHeaders(
        for request: ResolvedRequest,
        target: NIOHTTPTransport.Target,
        bodyContentType: String?,
        bodyLength: Int64,
        options: SSEOptions
    ) throws -> [HTTPHeader] {
        var user = request.headers
        for (i, h) in user.enumerated() {
            if var issue = HeaderValidation.issues(name: h.name, value: h.value, skippingTemplates: false).first {
                issue.row = i
                var err = TransportError(.invalidHeader, issue.message)
                err.headerIssue = issue
                throw err
            }
        }

        if let jarCookie = options.cookieJar?.cookieHeader(for: target.url) {
            if let i = user.firstIndex(where: { $0.name.caseInsensitiveCompare("Cookie") == .orderedSame }) {
                let own = Set(user[i].value.split(separator: ";").compactMap {
                    $0.split(separator: "=").first?.trimmingCharacters(in: .whitespaces)
                })
                let extra = jarCookie.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { pair in !own.contains(pair.split(separator: "=").first.map(String.init) ?? "") }
                if !extra.isEmpty {
                    user[i].value += "; " + extra.joined(separator: "; ")
                }
            } else {
                user.append(HTTPHeader("Cookie", jarCookie))
            }
        }

        var out: [HTTPHeader] = []
        if !user.contains(named: "Host") {
            out.append(HTTPHeader("Host", target.authority))
        }
        out.append(contentsOf: user)

        if !user.contains(named: "Accept") {
            out.append(HTTPHeader("Accept", "text/event-stream"))
        }
        if !user.contains(named: "Cache-Control") {
            out.append(HTTPHeader("Cache-Control", "no-cache"))
        }
        if let lastID = options.lastEventID, !lastID.isEmpty, !user.contains(named: "Last-Event-ID") {
            out.append(HTTPHeader("Last-Event-ID", lastID))
        }
        if options.addDefaultHeaders && !user.contains(named: "User-Agent") {
            out.append(HTTPHeader("User-Agent", options.userAgent))
        }
        // Prevent intermediaries from buffering compressed chunks.
        if !user.contains(named: "Accept-Encoding") {
            out.append(HTTPHeader("Accept-Encoding", "identity"))
        }
        if let ct = bodyContentType, !user.contains(named: "Content-Type") {
            out.append(HTTPHeader("Content-Type", ct))
        }
        if !user.contains(named: "Content-Length") && !user.contains(named: "Transfer-Encoding") {
            if bodyLength > 0 || ["POST", "PUT", "PATCH"].contains(request.method.uppercased()) {
                out.append(HTTPHeader("Content-Length", String(bodyLength)))
            }
        }
        return out
    }
}

/// Thread-safe holder so cancellation can close the NIO channel even if cancel races with connect.
private final class SSEChannelBox: @unchecked Sendable {
    private let lock = NSLock()
    private var channel: Channel?
    private var closed = false

    /// Stores `channel` unless already closed; returns `false` if already closed (and closes `channel`).
    func install(_ channel: Channel) -> Bool {
        let shouldClose: Bool = lock.withLock {
            if closed { return true }
            self.channel = channel
            return false
        }
        if shouldClose {
            channel.close(promise: nil)
            return false
        }
        return true
    }

    func close() {
        let ch: Channel? = lock.withLock {
            closed = true
            let current = channel
            channel = nil
            return current
        }
        ch?.close(promise: nil)
    }
}

/// NIO inbound handler that parses incoming HTTP response chunks directly into ``SSEEvent`` items.
private final class SSEChannelHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart

    private let clock: Clock
    private let sent: SentRequest
    private let remoteAddress: String?
    private let cookieJar: CookieJar?
    private let url: URL
    private let continuation: AsyncThrowingStream<SSEStreamItem, Error>.Continuation

    private var parser = SSEParser()
    private var headReceived = false
    private var finished = false
    private var totalEvents = 0
    private var totalBytes = 0

    init(
        clock: Clock,
        sent: SentRequest,
        remoteAddress: String?,
        cookieJar: CookieJar?,
        url: URL,
        continuation: AsyncThrowingStream<SSEStreamItem, Error>.Continuation
    ) {
        self.clock = clock
        self.sent = sent
        self.remoteAddress = remoteAddress
        self.cookieJar = cookieJar
        self.url = url
        self.continuation = continuation
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !finished else { return }
        switch unwrapInboundIn(data) {
        case .head(let head):
            if head.status.code >= 100 && head.status.code < 200 && head.status.code != 101 {
                return
            }
            headReceived = true
            let headers = head.headers.map { HTTPHeader($0.name, $0.value) }
            if let cookieJar {
                cookieJar.store(setCookieHeaders: headers.values(named: "Set-Cookie"), from: url)
            }
            let version = "HTTP/\(head.version.major).\(head.version.minor)"
            let response = SSEStreamResponse(
                status: Int(head.status.code),
                reason: head.status.reasonPhrase,
                httpVersion: version,
                headers: headers,
                ttfbMs: clock.ms(),
                remoteAddress: remoteAddress,
                sent: sent
            )
            continuation.yield(.opened(response))

        case .body(let buffer):
            guard buffer.readableBytes > 0 else { return }
            totalBytes += buffer.readableBytes
            let events = parser.feed(buffer.readableBytesView)
            if !events.isEmpty {
                let now = Date()
                let elapsed = clock.ms()
                for event in events {
                    totalEvents += 1
                    continuation.yield(.event(event, receivedAt: now, elapsedMs: elapsed))
                }
            }

        case .end:
            completeCleanly(context: context)
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !finished {
            if headReceived {
                completeCleanly(context: context)
            } else {
                fail(TransportError(.connectionClosed, "the server closed the connection before sending SSE headers"), context: context)
            }
        }
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if let sslError = error as? NIOSSLError, case .uncleanShutdown = sslError, headReceived {
            completeCleanly(context: context)
            return
        }
        fail(ConnectionObserver.map(error), context: context)
    }

    private func completeCleanly(context: ChannelHandlerContext) {
        guard !finished else { return }
        finished = true
        _ = parser.finish()
        continuation.yield(.completed(totalEvents: totalEvents, totalBytes: totalBytes, elapsedMs: clock.ms()))
        continuation.finish()
        context.close(promise: nil)
    }

    private func fail(_ error: Error, context: ChannelHandlerContext) {
        guard !finished else { return }
        finished = true
        continuation.finish(throwing: error)
        context.close(promise: nil)
    }
}
