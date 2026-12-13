import Testing
import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1
import NIOWebSocket
import NIOSSL
import SpeclyCore
@testable import SpeclyHTTP

@Suite("WebSocket Client")
struct WebSocketClientTests {

    @Test("Upgrades ws:// with custom headers, receives initial push, echoes text & binary, handles ping/pong and clean close")
    func fullBidirectionalSession() async throws {
        let server = try await TestWebSocketServer.start(useTLS: false, pushOnConnect: "welcome-push")
        defer { Task { await server.stop() } }

        let client = WebSocketClient()
        let connection = try await client.connect(
            url: "ws://127.0.0.1:\(server.port)/ws/chat?room=general",
            headers: [
                HTTPHeader("Authorization", "Bearer ws-secret"),
                HTTPHeader("X-Client", "SpeclyTests"),
            ],
            options: WebSocketOptions(subprotocols: ["chat.v1"])
        )

        #expect(connection.handshake.status == 101)
        #expect(connection.handshake.subprotocol == "chat.v1")
        #expect(connection.isOpen)

        // Verify upgrade request headers reached the server.
        let upgradeHeaders = server.upgradeHeaders
        #expect(upgradeHeaders.first(named: "Authorization") == "Bearer ws-secret")
        #expect(upgradeHeaders.first(named: "X-Client") == "SpeclyTests")
        #expect(server.upgradeURI == "/ws/chat?room=general")

        var iterator = connection.messages.makeAsyncIterator()

        // 1. Server-initiated push delivered right after upgrade.
        let welcome = try await iterator.next()
        #expect(welcome?.direction == .received)
        #expect(welcome?.type == .text)
        #expect(welcome?.text == "welcome-push")
        #expect(welcome?.byteSize == "welcome-push".utf8.count)

        // 2. Bidirectional text echo.
        let sentText = try await connection.sendText("hello specly")
        #expect(sentText.direction == .sent)
        #expect(sentText.type == .text)
        #expect(sentText.text == "hello specly")
        #expect(sentText.byteSize == 12)

        let echoedText = try await iterator.next()
        #expect(echoedText?.direction == .received)
        #expect(echoedText?.type == .text)
        #expect(echoedText?.text == "echo: hello specly")

        // 3. Bidirectional binary echo.
        let binaryPayload = Data([0x00, 0x01, 0x7F, 0x80, 0xFE, 0xFF])
        let sentBinary = try await connection.sendBinary(binaryPayload)
        #expect(sentBinary.direction == .sent)
        #expect(sentBinary.type == .binary)
        #expect(sentBinary.byteSize == 6)

        let echoedBinary = try await iterator.next()
        #expect(echoedBinary?.direction == .received)
        #expect(echoedBinary?.type == .binary)
        #expect(echoedBinary?.data == binaryPayload)
        #expect(echoedBinary?.byteSize == 6)

        // 4. Client ping -> server pong.
        let pingPayload = Data("ping-42".utf8)
        let sentPing = try await connection.sendPing(pingPayload)
        #expect(sentPing.direction == .sent)
        #expect(sentPing.type == .ping)

        let receivedPong = try await iterator.next()
        #expect(receivedPong?.direction == .received)
        #expect(receivedPong?.type == .pong)
        #expect(receivedPong?.data == pingPayload)

        // 5. Server-initiated ping -> client receives ping & auto-replies pong.
        try await connection.sendText("trigger-server-ping")
        let serverPing = try await iterator.next()
        #expect(serverPing?.direction == .received)
        #expect(serverPing?.type == .ping)
        #expect(serverPing?.text == "srv-ping")

        let serverSawPong = await server.waitForPong(expected: Data("srv-ping".utf8), timeoutMs: 2000)
        #expect(serverSawPong)

        // 6. Clean close with code 1000 and reason.
        let sentClose = try await connection.close(code: .normalClosure, reason: "done")
        #expect(sentClose.direction == .sent)
        #expect(sentClose.type == .close)
        #expect(sentClose.closeCode == 1000)
        #expect(!connection.isOpen)

        let serverClose = await server.waitForClose(timeoutMs: 2000)
        #expect(serverClose?.code == 1000)
        #expect(serverClose?.reason == "done")

        // Transcript records both sent and received messages.
        let transcript = connection.recordedMessages()
        #expect(transcript.contains { $0.direction == .sent && $0.type == .text && $0.text == "hello specly" })
        #expect(transcript.contains { $0.direction == .received && $0.type == .text && $0.text == "echo: hello specly" })
        #expect(transcript.contains { $0.direction == .sent && $0.type == .binary })
        #expect(transcript.contains { $0.direction == .received && $0.type == .pong })
    }

    @Test("Connects over wss:// with TLS SNI and echoes text")
    func wssSecureConnection() async throws {
        let server = try await TestWebSocketServer.start(useTLS: true, pushOnConnect: nil)
        defer { Task { await server.stop() } }

        let client = WebSocketClient()
        let connection = try await client.connect(
            url: "wss://127.0.0.1:\(server.port)/secure",
            options: WebSocketOptions(allowInsecureTLS: true)
        )

        #expect(connection.handshake.status == 101)
        try await connection.sendText("tls-hello")

        var iterator = connection.messages.makeAsyncIterator()
        let reply = try await iterator.next()
        #expect(reply?.type == .text)
        #expect(reply?.text == "echo: tls-hello")

        try await connection.close()
    }

    @Test("Fails cleanly when server rejects WebSocket upgrade with non-101 HTTP status")
    func rejectedUpgradeThrowsProtocolError() async throws {
        let server = try await TestWebSocketServer.start(useTLS: false, rejectUpgrade: true)
        defer { Task { await server.stop() } }

        let client = WebSocketClient()
        do {
            _ = try await client.connect(url: "ws://127.0.0.1:\(server.port)/denied")
            Issue.record("Expected WebSocket upgrade rejection to throw")
        } catch let error as TransportError {
            #expect(error.code == .protocolError)
            #expect(error.message.contains("403"))
        }
    }
}

// MARK: - In-process NIO WebSocket test server

private final class TestWebSocketServer: @unchecked Sendable {
    struct CloseInfo: Sendable {
        var code: UInt16?
        var reason: String?
    }

    private let lock = NSLock()
    private var channel: Channel?
    private var _upgradeHeaders: [HTTPHeader] = []
    private var _upgradeURI = ""
    private var _receivedPongs: [Data] = []
    private var _closeInfo: CloseInfo?

    var port: Int = 0
    var upgradeHeaders: [HTTPHeader] { lock.withLock { _upgradeHeaders } }
    var upgradeURI: String { lock.withLock { _upgradeURI } }

    func recordUpgrade(uri: String, headers: HTTPHeaders) {
        lock.withLock {
            _upgradeURI = uri
            _upgradeHeaders = headers.map { HTTPHeader($0.name, $0.value) }
        }
    }

    func recordPong(_ data: Data) {
        lock.withLock { _receivedPongs.append(data) }
    }

    func recordClose(_ info: CloseInfo) {
        lock.withLock { _closeInfo = info }
    }

    func waitForPong(expected: Data, timeoutMs: Int) async -> Bool {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if lock.withLock({ _receivedPongs.contains(expected) }) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return lock.withLock { _receivedPongs.contains(expected) }
    }

    func waitForClose(timeoutMs: Int) async -> CloseInfo? {
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(timeoutMs) * 1_000_000
        while DispatchTime.now().uptimeNanoseconds < deadline {
            if let info = lock.withLock({ _closeInfo }) { return info }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return lock.withLock { _closeInfo }
    }

    static func start(useTLS: Bool, pushOnConnect: String? = nil, rejectUpgrade: Bool = false) async throws -> TestWebSocketServer {
        let server = TestWebSocketServer()
        var sslContext: NIOSSLContext?
        if useTLS {
            let identity = try SelfSignedIdentity.shared()
            var cfg = TLSConfiguration.makeServerConfiguration(
                certificateChain: [.certificate(identity.certificate)],
                privateKey: .privateKey(identity.key)
            )
            cfg.applicationProtocols = ["http/1.1"]
            sslContext = try NIOSSLContext(configuration: cfg)
        }
        let ctx = sslContext

        let ch = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
            .childChannelInitializer { child in
                let upgrader = NIOWebSocketServerUpgrader(
                    shouldUpgrade: { _, head in
                        server.recordUpgrade(uri: head.uri, headers: head.headers)
                        if rejectUpgrade {
                            return child.eventLoop.makeSucceededFuture(nil)
                        }
                        var extra = HTTPHeaders()
                        if let proto = head.headers.first(name: "Sec-WebSocket-Protocol")?
                            .split(separator: ",").first?.trimmingCharacters(in: .whitespaces) {
                            extra.add(name: "Sec-WebSocket-Protocol", value: proto)
                        }
                        return child.eventLoop.makeSucceededFuture(extra)
                    },
                    upgradePipelineHandler: { ch, _ in
                        ch.eventLoop.makeCompletedFuture {
                            try ch.pipeline.syncOperations.addHandler(
                                EchoWebSocketHandler(server: server, pushOnConnect: pushOnConnect)
                            )
                        }
                    }
                )
                let upgradeConfig: NIOHTTPServerUpgradeSendableConfiguration = (
                    upgraders: [upgrader],
                    completionHandler: { ctx in
                        ctx.pipeline.syncOperations.removeHandler(name: "httpReject", promise: nil)
                    }
                )

                return child.eventLoop.makeCompletedFuture {
                    if let ctx {
                        try child.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: ctx))
                    }
                }.flatMap {
                    child.pipeline.configureHTTPServerPipeline(withServerUpgrade: upgradeConfig)
                }.flatMap {
                    child.eventLoop.makeCompletedFuture {
                        try child.pipeline.syncOperations.addHandler(RejectHTTPHandler(), name: "httpReject")
                    }
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()

        server.channel = ch
        server.port = ch.localAddress?.port ?? 0
        return server
    }

    func stop() async {
        try? await channel?.close().get()
    }
}

private final class RejectHTTPHandler: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .end = unwrapInboundIn(data) {
            var headers = HTTPHeaders()
            headers.add(name: "Content-Length", value: "0")
            headers.add(name: "Connection", value: "close")
            let head = HTTPResponseHead(version: .http1_1, status: .forbidden, headers: headers)
            context.write(wrapOutboundOut(.head(head)), promise: nil)
            let ctx = NIOLoopBound(context, eventLoop: context.eventLoop)
            context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in
                ctx.value.close(promise: nil)
            }
        }
    }
}

private final class EchoWebSocketHandler: ChannelInboundHandler {
    typealias InboundIn = WebSocketFrame
    typealias OutboundOut = WebSocketFrame

    private let server: TestWebSocketServer
    private let pushOnConnect: String?

    init(server: TestWebSocketServer, pushOnConnect: String?) {
        self.server = server
        self.pushOnConnect = pushOnConnect
    }

    func handlerAdded(context: ChannelHandlerContext) {
        if let push = pushOnConnect {
            var buf = context.channel.allocator.buffer(capacity: push.utf8.count)
            buf.writeString(push)
            context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .text, data: buf)), promise: nil)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let frame = unwrapInboundIn(data)
        let payload = frame.unmaskedData

        switch frame.opcode {
        case .text:
            let text = String(buffer: payload)
            if text == "trigger-server-ping" {
                var buf = context.channel.allocator.buffer(capacity: 8)
                buf.writeString("srv-ping")
                context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .ping, data: buf)), promise: nil)
                return
            }
            let reply = "echo: \(text)"
            var buf = context.channel.allocator.buffer(capacity: reply.utf8.count)
            buf.writeString(reply)
            context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .text, data: buf)), promise: nil)

        case .binary:
            context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .binary, data: payload)), promise: nil)

        case .ping:
            context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .pong, data: payload)), promise: nil)

        case .pong:
            server.recordPong(Data(payload.readableBytesView))

        case .connectionClose:
            let bytes = Data(payload.readableBytesView)
            var code: UInt16?
            var reason: String?
            if bytes.count >= 2 {
                code = (UInt16(bytes[bytes.startIndex]) << 8) | UInt16(bytes[bytes.startIndex + 1])
                if bytes.count > 2 {
                    reason = String(decoding: bytes.dropFirst(2), as: UTF8.self)
                }
            }
            server.recordClose(.init(code: code, reason: reason))
            context.writeAndFlush(wrapOutboundOut(WebSocketFrame(fin: true, opcode: .connectionClose, data: payload)), promise: nil)
            context.close(promise: nil)

        default:
            break
        }
    }
}
