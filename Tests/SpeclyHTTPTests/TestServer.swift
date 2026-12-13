import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1
import NIOHTTP2
import NIOSSL
import X509
import Crypto
import SpeclyCore

// An in-process HTTP server driven by the `server:` block of a fixture case. HTTP/1.1 responses are
// written as raw bytes from the fixture (no NIO encoder adds anything), and each request's raw head is kept.

struct HeaderSpec: Codable, Equatable, Sendable {
    var name: String
    var value: String
}

struct RouteSpec: Decodable, Sendable {
    var method: String?
    var path: String
    var status: Int?
    var reason: String?
    var headers: [HeaderSpec]?
    var body: String?
    var bodyBase64: String?
    /// HTTP/1.1: written with chunked framing, one flush per chunk. The fixture lists Transfer-Encoding itself.
    var chunks: [String]?
    var chunkDelayMs: Int?
    /// Wait before writing the response head.
    var delayMs: Int?
    /// Close the connection after the body (EOF-delimited when the route sends no Content-Length or chunking).
    var closeAfterBody: Bool?
    /// HTTP/1.1: when this is not the first request on its connection, close the connection without answering
    /// (a keep-alive connection the server dropped). Such requests are not recorded.
    var closeOnReuse: Bool?
    /// HTTP/2: after answering, send GOAWAY on the connection (no new streams; the connection stays open).
    var goAwayAfter: Bool?
    /// HTTP/1.1: answer as soon as the request head arrives (before reading the body, which is then read and
    /// dropped); the connection stays open.
    var respondOnHead: Bool?

    var bodyData: Data {
        if let b = bodyBase64 { return Data(base64Encoded: b) ?? Data() }
        return Data((body ?? "").utf8)
    }
}

struct ServerSpec: Decodable, Sendable {
    /// Listen address, default `127.0.0.1`; `::1` for an IPv6-only server.
    var bind: String?
    var tls: Bool?
    var http2: Bool?
    /// Never read from accepted connections (the client's writes back up once the socket buffers are full).
    var stallReads: Bool?
    var routes: [RouteSpec]?
}

struct ReceivedRequest: Sendable {
    var rawHead: String?
    var method: String
    var uri: String
    var headers: [HTTPHeader]
    /// The body, when it is at most ``BodyDigest/keepLimit`` bytes (else empty; see the size and digest).
    var body: Data
    var bodySize: Int
    /// Lower-case hex SHA-256 of the whole body.
    var bodySHA256: String
}

/// Hashes a request body as it arrives, keeping only a small one.
struct BodyDigest {
    static let keepLimit = 1 << 20
    private var hasher = SHA256()
    private(set) var size = 0
    private(set) var kept = Data()

    mutating func add(_ bytes: ByteBufferView) {
        bytes.withContiguousStorageIfAvailable { hasher.update(bufferPointer: UnsafeRawBufferPointer($0)) }
            ?? hasher.update(data: Data(bytes))
        size += bytes.count
        if size <= Self.keepLimit { kept.append(contentsOf: bytes) } else { kept = Data() }
    }

    var hex: String { hasher.finalize().map { String(format: "%02x", $0) }.joined() }
}

final class TestServer: @unchecked Sendable {
    private let lock = NSLock()
    private var _routes: [RouteSpec] = []
    private var _received: [ReceivedRequest] = []
    private var _connections = 0
    private var channel: Channel?
    let useTLS: Bool
    var port: Int = 0

    var routes: [RouteSpec] {
        get { lock.withLock { _routes } }
        set { lock.withLock { _routes = newValue } }
    }

    var received: [ReceivedRequest] { lock.withLock { _received } }
    /// TCP connections accepted so far.
    var connectionCount: Int { lock.withLock { _connections } }
    func connectionAccepted() { lock.withLock { _connections += 1 } }

    func record(_ r: ReceivedRequest) { lock.withLock { _received.append(r) } }

    func route(method: String, uri: String) -> RouteSpec {
        let path = String(uri.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first ?? "")
        return routes.first { $0.path == path && ($0.method == nil || $0.method == method) }
            ?? RouteSpec(path: path, status: 404, headers: [HeaderSpec(name: "Content-Length", value: "0")])
    }

    private init(useTLS: Bool) { self.useTLS = useTLS }

    static func start(_ spec: ServerSpec) async throws -> TestServer {
        let server = TestServer(useTLS: spec.tls ?? false)
        var sslContext: NIOSSLContext?
        if spec.tls ?? false {
            let identity = try SelfSignedIdentity.shared()
            var cfg = TLSConfiguration.makeServerConfiguration(certificateChain: [.certificate(identity.certificate)],
                                                               privateKey: .privateKey(identity.key))
            cfg.applicationProtocols = (spec.http2 ?? false) ? ["h2", "http/1.1"] : ["http/1.1"]
            sslContext = try NIOSSLContext(configuration: cfg)
        }
        let http2 = spec.http2 ?? false
        let context = sslContext
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
            .childChannelOption(.autoRead, value: !(spec.stallReads ?? false))
            .childChannelInitializer { ch in
                server.connectionAccepted()
                return ch.eventLoop.makeCompletedFuture {
                    if let context { try ch.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: context)) }
                }.flatMap {
                    if http2 {
                        return ch.configureHTTP2SecureUpgrade(
                            h2ChannelConfigurator: { conn in
                                conn.configureHTTP2Pipeline(mode: .server) { stream in
                                    stream.eventLoop.makeCompletedFuture {
                                        try stream.pipeline.syncOperations.addHandler(HTTP2FramePayloadToHTTP1ServerCodec())
                                        try stream.pipeline.syncOperations.addHandler(H2Responder(server: server))
                                    }
                                }.map { _ in }
                            },
                            http1ChannelConfigurator: { conn in Self.addHTTP1(conn, server: server) })
                    }
                    return Self.addHTTP1(ch, server: server)
                }
            }
            .bind(host: spec.bind ?? "127.0.0.1", port: 0).get()
        server.channel = channel
        server.port = channel.localAddress?.port ?? 0
        return server
    }

    private static func addHTTP1(_ ch: Channel, server: TestServer) -> EventLoopFuture<Void> {
        ch.eventLoop.makeCompletedFuture {
            let recorder = RawRecorder()
            try ch.pipeline.syncOperations.addHandler(recorder)
            try ch.pipeline.syncOperations.addHandler(ByteToMessageHandler(HTTPRequestDecoder()))
            try ch.pipeline.syncOperations.addHandler(H1Responder(server: server, recorder: recorder))
        }
    }

    func stop() async {
        try? await channel?.close().get()
    }
}

/// Keeps the raw bytes of the request being received.
final class RawRecorder: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    var bytes: [UInt8] = []
    /// A request head was taken and its body is being read: body bytes are not kept (the responder hashes them).
    var inBody = false

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if !inBody { bytes.append(contentsOf: unwrapInboundIn(data).readableBytesView) }
        context.fireChannelRead(data)
    }

    /// The head of the oldest pending request; drops it from the buffer and stops keeping bytes until ``endBody()``.
    func takeHead() -> String? {
        let marker: [UInt8] = [13, 10, 13, 10]
        guard bytes.count >= 4 else { return nil }
        for i in 0...(bytes.count - 4) where Array(bytes[i..<i + 4]) == marker {
            let head = String(decoding: bytes[0..<i + 4], as: UTF8.self)
            bytes.removeFirst(i + 4)
            inBody = true
            return head
        }
        return nil
    }

    /// The request (head and body) ended: start keeping bytes for the next one. The client never pipelines, so
    /// what is left in the buffer belongs to this request's body.
    func endBody() {
        bytes.removeAll()
        inBody = false
    }
}

final class H1Responder: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = ByteBuffer
    let server: TestServer
    let recorder: RawRecorder
    private var head: HTTPRequestHead?
    private var rawHead: String?
    private var body = BodyDigest()
    private var requestsOnConnection = 0
    private var answeredEarly = false

    init(server: TestServer, recorder: RawRecorder) {
        self.server = server
        self.recorder = recorder
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let h):
            head = h
            body = BodyDigest()
            rawHead = recorder.takeHead()
            let early = server.route(method: h.method.rawValue, uri: h.uri)
            answeredEarly = early.respondOnHead == true
            if answeredEarly { respond(context: context, route: early, isHead: false) }
        case .body(let b):
            body.add(b.readableBytesView)
        case .end:
            guard let h = head else { return }
            requestsOnConnection += 1
            let raw = rawHead
            recorder.endBody()
            let route = server.route(method: h.method.rawValue, uri: h.uri)
            if route.closeOnReuse == true && requestsOnConnection > 1 {
                context.close(promise: nil)
                return
            }
            server.record(ReceivedRequest(rawHead: raw, method: h.method.rawValue, uri: h.uri,
                                          headers: h.headers.map { HTTPHeader($0.name, $0.value) }, body: body.kept,
                                          bodySize: body.size, bodySHA256: body.hex))
            if answeredEarly { answeredEarly = false; return }
            respond(context: context, route: route, isHead: h.method == .HEAD)
        }
    }

    private func respond(context: ChannelHandlerContext, route: RouteSpec, isHead: Bool) {
        let ctx = NIOLoopBound(context, eventLoop: context.eventLoop)
        let status = route.status ?? 200
        var text = "HTTP/1.1 \(status) \(route.reason ?? HTTPResponseStatus(statusCode: status).reasonPhrase)\r\n"
        for h in route.headers ?? [] { text += "\(h.name): \(h.value)\r\n" }
        text += "\r\n"
        let headText = text
        let write: @Sendable () -> Void = {
            let context = ctx.value
            context.writeAndFlush(NIOAny(context.channel.allocator.buffer(string: headText)), promise: nil)
            if isHead { return }
            if let chunks = route.chunks {
                H1Responder.writeChunks(chunks, delay: route.chunkDelayMs ?? 0, context: ctx, close: route.closeAfterBody ?? false)
            } else {
                var b = context.channel.allocator.buffer(capacity: route.bodyData.count)
                b.writeBytes(route.bodyData)
                let done = context.writeAndFlush(NIOAny(b))
                if route.closeAfterBody ?? false { done.whenComplete { _ in ctx.value.close(promise: nil) } }
            }
        }
        if let delay = route.delayMs, delay > 0 {
            context.eventLoop.scheduleTask(in: .milliseconds(Int64(delay))) { write() }
        } else {
            write()
        }
    }

    private static func writeChunks(_ chunks: [String], delay: Int, context ctx: NIOLoopBound<ChannelHandlerContext>, close: Bool) {
        let context = ctx.value
        guard let first = chunks.first else {
            let done = context.writeAndFlush(NIOAny(context.channel.allocator.buffer(string: "0\r\n\r\n")))
            if close { done.whenComplete { _ in ctx.value.close(promise: nil) } }
            return
        }
        let size = String(first.utf8.count, radix: 16)
        context.writeAndFlush(NIOAny(context.channel.allocator.buffer(string: "\(size)\r\n\(first)\r\n")), promise: nil)
        let rest = Array(chunks.dropFirst())
        context.eventLoop.scheduleTask(in: .milliseconds(Int64(delay))) {
            writeChunks(rest, delay: delay, context: ctx, close: close)
        }
    }
}

final class H2Responder: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart
    let server: TestServer
    private var head: HTTPRequestHead?
    private var body = BodyDigest()

    init(server: TestServer) { self.server = server }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let h): head = h
        case .body(let b): body.add(b.readableBytesView)
        case .end:
            guard let h = head else { return }
            server.record(ReceivedRequest(rawHead: nil, method: h.method.rawValue, uri: h.uri,
                                          headers: h.headers.map { HTTPHeader($0.name, $0.value) }, body: body.kept,
                                          bodySize: body.size, bodySHA256: body.hex))
            let route = server.route(method: h.method.rawValue, uri: h.uri)
            var headers = HTTPHeaders()
            for x in route.headers ?? [] { headers.add(name: x.name, value: x.value) }
            let head = HTTPServerResponsePart.head(HTTPResponseHead(version: .http2, status: .init(statusCode: route.status ?? 200), headers: headers))
            var b = context.channel.allocator.buffer(capacity: 0)
            b.writeBytes(route.bodyData)
            let body = HTTPServerResponsePart.body(.byteBuffer(b))
            let ctx = NIOLoopBound(context, eventLoop: context.eventLoop)
            let goAway = route.goAwayAfter ?? false
            let write: @Sendable () -> Void = {
                ctx.value.write(NIOAny(head), promise: nil)
                ctx.value.write(NIOAny(body), promise: nil)
                ctx.value.writeAndFlush(NIOAny(HTTPServerResponsePart.end(nil)), promise: nil)
                if goAway, let connection = ctx.value.channel.parent {
                    let frame = HTTP2Frame(streamID: .rootStream, payload: .goAway(lastStreamID: .maxID, errorCode: .noError, opaqueData: nil))
                    connection.writeAndFlush(frame, promise: nil)
                }
            }
            // The connection's SETTINGS went out long before; only this stream's response waits.
            if let delay = route.delayMs, delay > 0 {
                context.eventLoop.scheduleTask(in: .milliseconds(Int64(delay))) { write() }
            } else {
                write()
            }
        }
    }
}

/// A self-signed certificate for `localhost` / 127.0.0.1, generated once per test process (no key files in the repo).
struct SelfSignedIdentity: @unchecked Sendable {
    let certificate: NIOSSLCertificate
    let key: NIOSSLPrivateKey

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cached: SelfSignedIdentity?

    static func shared() throws -> SelfSignedIdentity {
        try lock.withLock {
            if let c = cached { return c }
            let c = try make()
            cached = c
            return c
        }
    }

    private static func make() throws -> SelfSignedIdentity {
        let privateKey = P256.Signing.PrivateKey()
        let name = try DistinguishedName {
            CommonName("Specly test server")
        }
        let now = Date()
        let cert = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(privateKey.publicKey),
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(86400),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                SubjectAlternativeNames([.dnsName("localhost")])
            },
            issuerPrivateKey: .init(privateKey))
        let pem = try cert.serializeAsPEM().pemString
        return SelfSignedIdentity(
            certificate: try NIOSSLCertificate(bytes: Array(pem.utf8), format: .pem),
            key: try NIOSSLPrivateKey(bytes: Array(privateKey.pemRepresentation.utf8), format: .pem))
    }
}
