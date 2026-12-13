import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1
import NIOWebSocket
import NIOSSL
import NIOTLS
import SpeclyCore

/// Configuration for a ``WebSocketClient`` connection.
public struct WebSocketOptions: Sendable {
    /// TCP connect timeout.
    public var connectTimeout: Duration
    /// Accept self-signed or untrusted TLS certificates. Off by default.
    public var allowInsecureTLS: Bool
    /// Maximum incoming WebSocket frame size in bytes (default 16 MiB).
    public var maxFrameSize: Int
    /// Optional subprotocols to request via `Sec-WebSocket-Protocol`.
    public var subprotocols: [String]
    /// Default `User-Agent` header when not specified on the request.
    public var userAgent: String
    /// Automatically reply to incoming `.ping` frames with a `.pong` carrying the same payload.
    public var autoReplyPing: Bool

    public init(
        connectTimeout: Duration = .seconds(10),
        allowInsecureTLS: Bool = false,
        maxFrameSize: Int = 16 << 20,
        subprotocols: [String] = [],
        userAgent: String = TransportOptions.defaultUserAgent,
        autoReplyPing: Bool = true
    ) {
        self.connectTimeout = connectTimeout
        self.allowInsecureTLS = allowInsecureTLS
        self.maxFrameSize = maxFrameSize
        self.subprotocols = subprotocols
        self.userAgent = userAgent
        self.autoReplyPing = autoReplyPing
    }
}

/// Standard RFC 6455 WebSocket close status codes.
public enum WebSocketCloseCode: UInt16, Codable, Equatable, Hashable, Sendable {
    case normalClosure = 1000
    case goingAway = 1001
    case protocolError = 1002
    case unacceptableData = 1003
    case noStatusReceived = 1005
    case abnormalClosure = 1006
    case invalidPayload = 1007
    case policyViolation = 1008
    case messageTooBig = 1009
    case mandatoryExtension = 1010
    case internalError = 1011
}

/// Metadata from the completed HTTP 101 WebSocket upgrade handshake.
public struct WebSocketHandshake: Equatable, Sendable {
    public var url: String
    public var status: Int
    public var headers: [HTTPHeader]
    public var subprotocol: String?
    public var remoteAddress: String?
    public var elapsedMs: Double

    public init(
        url: String,
        status: Int,
        headers: [HTTPHeader],
        subprotocol: String?,
        remoteAddress: String?,
        elapsedMs: Double
    ) {
        self.url = url
        self.status = status
        self.headers = headers
        self.subprotocol = subprotocol
        self.remoteAddress = remoteAddress
        self.elapsedMs = elapsedMs
    }
}

/// A single WebSocket frame / message observed on a connection.
public struct WebSocketMessage: Identifiable, Equatable, Hashable, Sendable, Codable {
    public enum Direction: String, Codable, Equatable, Hashable, Sendable {
        case sent
        case received
    }

    public enum FrameType: String, Codable, Equatable, Hashable, Sendable {
        case text
        case binary
        case ping
        case pong
        case close
    }

    public let id: UUID
    public var direction: Direction
    public var timestamp: Date
    public var elapsedMs: Double
    public var type: FrameType
    public var data: Data
    public var text: String?
    public var closeCode: UInt16?
    public var byteSize: Int

    public init(
        id: UUID = UUID(),
        direction: Direction,
        timestamp: Date = Date(),
        elapsedMs: Double = 0,
        type: FrameType,
        data: Data,
        text: String? = nil,
        closeCode: UInt16? = nil
    ) {
        self.id = id
        self.direction = direction
        self.timestamp = timestamp
        self.elapsedMs = elapsedMs
        self.type = type
        self.data = data
        self.text = text
        self.closeCode = closeCode
        self.byteSize = data.count
    }
}

/// Live bidirectional WebSocket connection returned by ``WebSocketClient/connect(url:headers:options:)``.
public final class WebSocketConnection: Sendable {
    /// Handshake details (101 status, headers, negotiated subprotocol, latency).
    public let handshake: WebSocketHandshake
    /// Incoming WebSocket messages (`.text`, `.binary`, `.ping`, `.pong`, `.close`) as they arrive.
    public let messages: AsyncThrowingStream<WebSocketMessage, Error>

    private let channel: Channel
    private let clock: Clock
    private let state: WSConnectionState

    init(
        handshake: WebSocketHandshake,
        channel: Channel,
        clock: Clock,
        state: WSConnectionState,
        messages: AsyncThrowingStream<WebSocketMessage, Error>
    ) {
        self.handshake = handshake
        self.channel = channel
        self.clock = clock
        self.state = state
        self.messages = messages
    }

    /// True while the underlying WebSocket channel is active and has not closed.
    public var isOpen: Bool {
        state.isOpen && channel.isActive
    }

    /// Full chronological transcript of both `.sent` and `.received` messages on this connection.
    public func recordedMessages() -> [WebSocketMessage] {
        state.transcript()
    }

    /// Sends a UTF-8 text frame and returns the recorded `.sent` message.
    @discardableResult
    public func sendText(_ text: String) async throws -> WebSocketMessage {
        try ensureOpen()
        let data = Data(text.utf8)
        let frame = makeClientFrame(opcode: .text, data: data)
        try await writeFrame(frame)
        let message = WebSocketMessage(
            direction: .sent,
            timestamp: Date(),
            elapsedMs: clock.ms(),
            type: .text,
            data: data,
            text: text
        )
        state.record(message)
        return message
    }

    /// Sends a binary frame and returns the recorded `.sent` message.
    @discardableResult
    public func sendBinary(_ data: Data) async throws -> WebSocketMessage {
        try ensureOpen()
        let frame = makeClientFrame(opcode: .binary, data: data)
        try await writeFrame(frame)
        let message = WebSocketMessage(
            direction: .sent,
            timestamp: Date(),
            elapsedMs: clock.ms(),
            type: .binary,
            data: data
        )
        state.record(message)
        return message
    }

    /// Sends a WebSocket ping control frame and returns the recorded `.sent` message.
    @discardableResult
    public func sendPing(_ data: Data = Data()) async throws -> WebSocketMessage {
        try ensureOpen()
        let frame = makeClientFrame(opcode: .ping, data: data)
        try await writeFrame(frame)
        let message = WebSocketMessage(
            direction: .sent,
            timestamp: Date(),
            elapsedMs: clock.ms(),
            type: .ping,
            data: data,
            text: data.isEmpty ? nil : String(decoding: data, as: UTF8.self)
        )
        state.record(message)
        return message
    }

    /// Sends a WebSocket close frame with `code` (default `.normalClosure` / 1000) and closes the channel.
    @discardableResult
    public func close(code: WebSocketCloseCode = .normalClosure, reason: String? = nil) async throws -> WebSocketMessage {
        let rawCode = code.rawValue
        var payload = Data()
        payload.append(UInt8((rawCode >> 8) & 0xFF))
        payload.append(UInt8(rawCode & 0xFF))
        if let reason, !reason.isEmpty {
            payload.append(Data(reason.utf8))
        }

        let alreadyClosed = state.markCloseSent()
        if !alreadyClosed && channel.isActive {
            let frame = makeClientFrame(opcode: .connectionClose, data: payload)
            try? await writeFrame(frame)
            try? await channel.close().get()
        }
        state.finishStream()

        let message = WebSocketMessage(
            direction: .sent,
            timestamp: Date(),
            elapsedMs: clock.ms(),
            type: .close,
            data: payload,
            text: reason,
            closeCode: rawCode
        )
        state.record(message)
        return message
    }

    private func ensureOpen() throws {
        guard state.isOpen && channel.isActive else {
            throw TransportError(.connectionClosed, "WebSocket connection is closed")
        }
    }

    private func writeFrame(_ frame: WebSocketFrame) async throws {
        do {
            try await channel.writeAndFlush(frame).get()
        } catch {
            throw ConnectionObserver.map(error)
        }
    }

    private func makeClientFrame(opcode: WebSocketOpcode, data: Data) -> WebSocketFrame {
        var buffer = channel.allocator.buffer(capacity: data.count)
        if !data.isEmpty {
            buffer.writeBytes(data)
        }
        return WebSocketFrame(
            fin: true,
            opcode: opcode,
            maskKey: Self.randomMaskKey(),
            data: buffer
        )
    }

    static func randomMaskKey() -> WebSocketMaskingKey {
        var rng = SystemRandomNumberGenerator()
        let bytes: [UInt8] = [
            UInt8.random(in: 0...255, using: &rng),
            UInt8.random(in: 0...255, using: &rng),
            UInt8.random(in: 0...255, using: &rng),
            UInt8.random(in: 0...255, using: &rng),
        ]
        return WebSocketMaskingKey(bytes)!
    }
}

/// SwiftNIO WebSocket client supporting `ws://` and `wss://` with TLS SNI, custom headers, and ping/pong.
public struct WebSocketClient: Sendable {
    private let group: EventLoopGroup

    public init(group: EventLoopGroup = MultiThreadedEventLoopGroup.singleton) {
        self.group = group
    }

    /// Connects to a `ws://` or `wss://` URL and performs the RFC 6455 HTTP upgrade handshake.
    public func connect(
        url: String,
        headers: [HTTPHeader] = [],
        options: WebSocketOptions = .init()
    ) async throws -> WebSocketConnection {
        let clock = Clock()
        let target = try Self.parse(url)

        for (i, h) in headers.enumerated() {
            if var issue = HeaderValidation.issues(name: h.name, value: h.value, skippingTemplates: false).first {
                issue.row = i
                var err = TransportError(.invalidHeader, issue.message)
                err.headerIssue = issue
                throw err
            }
        }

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

        // 2. Prepare TLS for wss://.
        let useTLS = target.scheme == "wss"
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

        // 4. Prepare AsyncThrowingStream for incoming frames & upgrade promise.
        let (messagesStream, messagesContinuation) = AsyncThrowingStream<WebSocketMessage, Error>.makeStream()
        let connState = WSConnectionState(continuation: messagesContinuation)
        let upgradePromise = eventLoop.makePromise(of: WebSocketHandshake.self)

        // Build upgrade HTTP request headers (excluding headers NIOWebSocketClientUpgrader manages).
        let managedUpgradeHeaders: Set<String> = ["upgrade", "connection", "sec-websocket-key", "sec-websocket-version"]
        var httpHeaders = HTTPHeaders()
        if !headers.contains(named: "Host") {
            httpHeaders.add(name: "Host", value: target.authority)
        }
        for header in headers where !managedUpgradeHeaders.contains(header.name.lowercased()) {
            httpHeaders.add(name: header.name, value: header.value)
        }
        if !headers.contains(named: "User-Agent") {
            httpHeaders.add(name: "User-Agent", value: options.userAgent)
        }
        if !options.subprotocols.isEmpty && !headers.contains(named: "Sec-WebSocket-Protocol") {
            httpHeaders.add(name: "Sec-WebSocket-Protocol", value: options.subprotocols.joined(separator: ", "))
        }
        let upgradeHead = HTTPRequestHead(
            version: .http1_1,
            method: .GET,
            uri: target.requestTarget,
            headers: httpHeaders
        )

        let remoteAddress = NIOHTTPTransport.describe(channel.remoteAddress)
        let autoReplyPing = options.autoReplyPing

        let upgrader = NIOWebSocketClientUpgrader(
            maxFrameSize: options.maxFrameSize,
            automaticErrorHandling: true,
            upgradePipelineHandler: { ch, responseHead in
                let responseHeaders = responseHead.headers.map { HTTPHeader($0.name, $0.value) }
                let handshake = WebSocketHandshake(
                    url: url,
                    status: Int(responseHead.status.code),
                    headers: responseHeaders,
                    subprotocol: responseHeaders.first(named: "Sec-WebSocket-Protocol"),
                    remoteAddress: remoteAddress,
                    elapsedMs: clock.ms()
                )
                return ch.eventLoop.makeCompletedFuture {
                    try ch.pipeline.syncOperations.addHandler(
                        WebSocketFrameHandler(clock: clock, state: connState, autoReplyPing: autoReplyPing)
                    )
                    upgradePromise.succeed(handshake)
                }
            }
        )

        let fallbackName = "specly.ws.httpFallback"
        let upgradeConfig: NIOHTTPClientUpgradeSendableConfiguration = (
            upgraders: [upgrader],
            completionHandler: { ctx in
                ctx.pipeline.syncOperations.removeHandler(name: fallbackName, promise: nil)
            }
        )

        do {
            if let sslContext {
                try await eventLoop.submit {
                    try channel.pipeline.syncOperations.addHandler(
                        try NIOSSLClientHandler(context: sslContext, serverHostname: serverName)
                    )
                }.get()
            }

            try await channel.pipeline.addHTTPClientHandlers(
                leftOverBytesStrategy: .forwardBytes,
                withClientUpgrade: upgradeConfig
            ).get()

            try await eventLoop.submit {
                try channel.pipeline.syncOperations.addHandler(
                    WebSocketUpgradeFallbackHandler(upgradePromise: upgradePromise),
                    name: fallbackName
                )
                channel.write(HTTPClientRequestPart.head(upgradeHead), promise: nil)
                channel.writeAndFlush(HTTPClientRequestPart.end(nil), promise: nil)
            }.get()

            let handshake = try await withTaskCancellationHandler {
                try await upgradePromise.futureResult.get()
            } onCancel: {
                eventLoop.execute {
                    upgradePromise.fail(TransportError(.cancelled, "WebSocket connection cancelled"))
                    channel.close(promise: nil)
                }
            }

            messagesContinuation.onTermination = { _ in
                connState.finishStream()
                channel.close(promise: nil)
            }

            return WebSocketConnection(
                handshake: handshake,
                channel: channel,
                clock: clock,
                state: connState,
                messages: messagesStream
            )
        } catch {
            connState.finishStream()
            channel.close(promise: nil)
            throw ConnectionObserver.map(error)
        }
    }

    // MARK: URL parsing

    struct Target {
        var scheme: String
        var host: String
        var port: Int
        var authority: String
        var requestTarget: String
    }

    static func parse(_ string: String) throws -> Target {
        guard let comps = URLComponents(string: string), comps.url != nil else {
            throw TransportError(.invalidURL, "'\(string)' is not a valid URL")
        }
        guard let scheme = comps.scheme?.lowercased(), scheme == "ws" || scheme == "wss" else {
            throw TransportError(.unsupportedScheme, "only ws and wss URLs can be connected (got '\(comps.scheme ?? "")')")
        }
        guard var host = comps.host, !host.isEmpty else {
            throw TransportError(.invalidURL, "'\(string)' has no host")
        }
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        let defaultPort = scheme == "wss" ? 443 : 80
        let port = comps.port ?? defaultPort
        let hostForHeader = host.contains(":") ? "[\(host)]" : host
        let authority = comps.port.map { "\(hostForHeader):\($0)" } ?? hostForHeader
        var target = comps.percentEncodedPath.isEmpty ? "/" : comps.percentEncodedPath
        if let q = comps.percentEncodedQuery {
            target += "?" + q
        }
        return Target(scheme: scheme, host: host, port: port, authority: authority, requestTarget: target)
    }
}

/// Shared lock-protected state between ``WebSocketConnection`` and its NIO frame handler.
final class WSConnectionState: @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncThrowingStream<WebSocketMessage, Error>.Continuation
    private var open = true
    private var closeSent = false
    private var streamFinished = false
    private var log: [WebSocketMessage] = []

    init(continuation: AsyncThrowingStream<WebSocketMessage, Error>.Continuation) {
        self.continuation = continuation
    }

    var isOpen: Bool {
        lock.withLock { open }
    }

    func record(_ message: WebSocketMessage) {
        lock.withLock { log.append(message) }
    }

    func transcript() -> [WebSocketMessage] {
        lock.withLock { log }
    }

    /// Marks close sent; returns `true` if close had already been sent.
    func markCloseSent() -> Bool {
        lock.withLock {
            let wasSent = closeSent
            closeSent = true
            open = false
            return wasSent
        }
    }

    func yieldReceived(_ message: WebSocketMessage) {
        let shouldYield: Bool = lock.withLock {
            log.append(message)
            return !streamFinished
        }
        if shouldYield {
            continuation.yield(message)
        }
    }

    func finishStream(throwing error: Error? = nil) {
        let shouldFinish: Bool = lock.withLock {
            open = false
            if streamFinished { return false }
            streamFinished = true
            return true
        }
        guard shouldFinish else { return }
        if let error {
            continuation.finish(throwing: error)
        } else {
            continuation.finish()
        }
    }
}

/// Captures non-101 HTTP responses or transport failures before WebSocket upgrade completes.
private final class WebSocketUpgradeFallbackHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart

    private let upgradePromise: EventLoopPromise<WebSocketHandshake>
    private var settled = false

    init(upgradePromise: EventLoopPromise<WebSocketHandshake>) {
        self.upgradePromise = upgradePromise
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .head(let head) = unwrapInboundIn(data), !settled {
            settled = true
            let reason = head.status.reasonPhrase.isEmpty ? "" : " \(head.status.reasonPhrase)"
            upgradePromise.fail(
                TransportError(.protocolError, "WebSocket upgrade rejected with HTTP \(head.status.code)\(reason)")
            )
            context.close(promise: nil)
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if !settled {
            settled = true
            upgradePromise.fail(ConnectionObserver.map(error))
        }
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !settled {
            settled = true
            upgradePromise.fail(TransportError(.connectionClosed, "connection closed before WebSocket upgrade completed"))
        }
        context.fireChannelInactive()
    }
}

/// Inbound WebSocket frame handler: reassembles fragmented frames, handles ping/pong and close.
private final class WebSocketFrameHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = WebSocketFrame

    private let clock: Clock
    private let state: WSConnectionState
    private let autoReplyPing: Bool

    private var fragmentOpcode: WebSocketOpcode?
    private var fragmentBuffer = ByteBuffer()

    init(clock: Clock, state: WSConnectionState, autoReplyPing: Bool) {
        self.clock = clock
        self.state = state
        self.autoReplyPing = autoReplyPing
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        let payloadBuffer = frame.unmaskedData

        switch frame.opcode {
        case .text:
            if frame.fin {
                let bytes = Data(payloadBuffer.readableBytesView)
                emit(.text, data: bytes, text: String(decoding: bytes, as: UTF8.self))
            } else {
                fragmentOpcode = .text
                fragmentBuffer.clear()
                var copy = payloadBuffer
                fragmentBuffer.writeBuffer(&copy)
            }

        case .binary:
            if frame.fin {
                let bytes = Data(payloadBuffer.readableBytesView)
                emit(.binary, data: bytes)
            } else {
                fragmentOpcode = .binary
                fragmentBuffer.clear()
                var copy = payloadBuffer
                fragmentBuffer.writeBuffer(&copy)
            }

        case .continuation:
            guard let opcode = fragmentOpcode else { return }
            var copy = payloadBuffer
            fragmentBuffer.writeBuffer(&copy)
            if frame.fin {
                let bytes = Data(fragmentBuffer.readableBytesView)
                fragmentBuffer.clear()
                fragmentOpcode = nil
                if opcode == .text {
                    emit(.text, data: bytes, text: String(decoding: bytes, as: UTF8.self))
                } else {
                    emit(.binary, data: bytes)
                }
            }

        case .ping:
            let bytes = Data(payloadBuffer.readableBytesView)
            emit(.ping, data: bytes, text: bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self))
            if autoReplyPing {
                var pongBuf = context.channel.allocator.buffer(capacity: bytes.count)
                if !bytes.isEmpty { pongBuf.writeBytes(bytes) }
                let pong = WebSocketFrame(
                    fin: true,
                    opcode: .pong,
                    maskKey: WebSocketConnection.randomMaskKey(),
                    data: pongBuf
                )
                context.writeAndFlush(NIOAny(pong), promise: nil)
            }

        case .pong:
            let bytes = Data(payloadBuffer.readableBytesView)
            emit(.pong, data: bytes, text: bytes.isEmpty ? nil : String(decoding: bytes, as: UTF8.self))

        case .connectionClose:
            let bytes = Data(payloadBuffer.readableBytesView)
            var code: UInt16?
            var reason: String?
            if bytes.count >= 2 {
                code = (UInt16(bytes[bytes.startIndex]) << 8) | UInt16(bytes[bytes.startIndex + 1])
                if bytes.count > 2 {
                    reason = String(decoding: bytes.dropFirst(2), as: UTF8.self)
                }
            }
            emit(.close, data: bytes, text: reason, closeCode: code)

            // Echo close frame per RFC 6455 section 5.5.1 if we didn't initiate the close.
            if !state.markCloseSent() {
                var closeBuf = context.channel.allocator.buffer(capacity: 2)
                if let code {
                    closeBuf.writeInteger(code)
                }
                let ack = WebSocketFrame(
                    fin: true,
                    opcode: .connectionClose,
                    maskKey: WebSocketConnection.randomMaskKey(),
                    data: closeBuf
                )
                let ctx = NIOLoopBound(context, eventLoop: context.eventLoop)
                context.writeAndFlush(NIOAny(ack)).whenComplete { _ in
                    ctx.value.close(promise: nil)
                }
            } else {
                context.close(promise: nil)
            }
            state.finishStream()

        default:
            break
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if let sslError = error as? NIOSSLError, case .uncleanShutdown = sslError, !state.isOpen {
            state.finishStream()
            context.close(promise: nil)
            return
        }
        state.finishStream(throwing: ConnectionObserver.map(error))
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        state.finishStream()
        context.fireChannelInactive()
    }

    private func emit(
        _ type: WebSocketMessage.FrameType,
        data: Data,
        text: String? = nil,
        closeCode: UInt16? = nil
    ) {
        let message = WebSocketMessage(
            direction: .received,
            timestamp: Date(),
            elapsedMs: clock.ms(),
            type: type,
            data: data,
            text: text,
            closeCode: closeCode
        )
        state.yieldReceived(message)
    }
}
