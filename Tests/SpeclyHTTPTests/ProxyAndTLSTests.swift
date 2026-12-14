import Crypto
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import Testing
import X509
import SpeclyCore
import SpeclyHTTP

@Suite("Proxy, TLS, mTLS, and CookieJar")
struct ProxyAndTLSTests {

    // MARK: - Proxy Bypass Unit Tests

    @Test func proxyBypassHostMatching() {
        let proxy = ProxyConfiguration.http(
            host: "proxy.corp.local",
            port: 8080,
            username: "alice",
            password: "super-secret-password",
            bypassHosts: ["localhost", "127.0.0.1", ".internal.corp", "*.dev.local", "exact.example.com:8443"]
        )

        #expect(proxy.shouldBypass(host: "localhost"))
        #expect(proxy.shouldBypass(host: "LOCALHOST"))
        #expect(proxy.shouldBypass(host: "127.0.0.1"))
        #expect(proxy.shouldBypass(host: "api.internal.corp"))
        #expect(proxy.shouldBypass(host: "internal.corp"))
        #expect(proxy.shouldBypass(host: "app.dev.local"))
        #expect(!proxy.shouldBypass(host: "dev.local"))
        #expect(proxy.shouldBypass(host: "exact.example.com", port: 8443))
        #expect(!proxy.shouldBypass(host: "exact.example.com", port: 443))
        #expect(!proxy.shouldBypass(host: "public.example.com"))

        // Proxy description must never leak credentials.
        let desc = String(describing: proxy)
        #expect(!desc.contains("super-secret-password"))
        #expect(!desc.contains("alice"))
        #expect(desc.contains("<redacted>"))
    }

    // MARK: - HTTP Forward Proxy (Plain HTTP) & Credential Redaction

    @Test func httpForwardProxyAndCredentialRedaction() async throws {
        let target = try await TestServer.start(ServerSpec())
        target.routes = [
            RouteSpec(method: "GET", path: "/hello", status: 200,
                      headers: [HeaderSpec(name: "Content-Length", value: "2")], body: "ok"),
        ]
        let proxy = try await InProcessHTTPProxy.start(expectedUser: "proxyuser", expectedPass: "proxypass123")
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(pool: pool)

        do {
            let req = ResolvedRequest(method: "GET", url: "http://127.0.0.1:\(target.port)/hello", headers: [], body: .none)
            let opts = TransportOptions(
                proxy: .http(host: "127.0.0.1", port: proxy.port, username: "proxyuser", password: "proxypass123")
            )
            let res = try await transport.send(req, options: opts)

            #expect(res.status == 200)
            #expect(String(decoding: res.body, as: UTF8.self) == "ok")
            #expect(proxy.forwardCount == 1)

            // Wire log / SentRequest must redact Proxy-Authorization credentials.
            let authHeader = res.sent.headers.first(named: "Proxy-Authorization")
            #expect(authHeader == "Basic <redacted>")
            #expect(res.sent.head?.contains("proxypass123") != true)
            #expect(res.sent.head?.contains("Basic <redacted>") == true)
        } catch {
            pool.closeAll()
            await proxy.stop()
            await target.stop()
            throw error
        }
        pool.closeAll()
        await proxy.stop()
        await target.stop()
    }

    // MARK: - HTTP CONNECT Proxy Tunnel (HTTPS)

    @Test func httpConnectProxyTunnelForHTTPS() async throws {
        let target = try await TestServer.start(ServerSpec(tls: true))
        target.routes = [
            RouteSpec(method: "GET", path: "/secure", status: 200,
                      headers: [HeaderSpec(name: "Content-Length", value: "6")], body: "tunnel"),
        ]
        let proxy = try await InProcessHTTPProxy.start(expectedUser: "user1", expectedPass: "secretPass99")
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(pool: pool)

        do {
            let req = ResolvedRequest(method: "GET", url: "https://127.0.0.1:\(target.port)/secure", headers: [], body: .none)
            let opts = TransportOptions(
                allowInsecureTLS: true,
                proxy: .http(host: "127.0.0.1", port: proxy.port, username: "user1", password: "secretPass99")
            )
            let res = try await transport.send(req, options: opts)
            #expect(res.status == 200)
            #expect(String(decoding: res.body, as: UTF8.self) == "tunnel")
            #expect(proxy.connectCount == 1)

            // Wrong credentials fail cleanly without leaking the password.
            let badOpts = TransportOptions(
                allowInsecureTLS: true,
                reuseConnections: false,
                proxy: .http(host: "127.0.0.1", port: proxy.port, username: "user1", password: "wrongSecretPassword")
            )
            do {
                _ = try await transport.send(req, options: badOpts)
                Issue.record("Expected HTTP 407 proxy auth failure")
            } catch let err as TransportError {
                #expect(err.code == .connect)
                #expect(err.message.contains("407"))
                #expect(!err.message.contains("wrongSecretPassword"))
            }
        } catch {
            pool.closeAll()
            await proxy.stop()
            await target.stop()
            throw error
        }
        pool.closeAll()
        await proxy.stop()
        await target.stop()
    }

    // MARK: - Proxy Bypass End-to-End

    @Test func proxyBypassSkipsProxyAndIsolatesPool() async throws {
        let target = try await TestServer.start(ServerSpec())
        target.routes = [
            RouteSpec(method: "GET", path: "/direct", status: 200,
                      headers: [HeaderSpec(name: "Content-Length", value: "3")], body: "yep"),
        ]
        let proxy = try await InProcessHTTPProxy.start(expectedUser: nil, expectedPass: nil)
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(pool: pool)

        do {
            let req = ResolvedRequest(method: "GET", url: "http://127.0.0.1:\(target.port)/direct", headers: [], body: .none)

            // 1. Send via proxy first (warms pooled proxied connection).
            let proxied = try await transport.send(req, options: TransportOptions(
                proxy: .http(host: "127.0.0.1", port: proxy.port)
            ))
            #expect(proxied.status == 200)
            #expect(proxy.forwardCount == 1)

            // 2. Send with bypass rule matching 127.0.0.1: must NOT reuse the proxied connection or hit the proxy.
            let bypassed = try await transport.send(req, options: TransportOptions(
                proxy: .http(host: "127.0.0.1", port: proxy.port, bypassHosts: ["127.0.0.1"])
            ))
            #expect(bypassed.status == 200)
            #expect(bypassed.reused == false)
            #expect(proxy.forwardCount == 1)
        } catch {
            pool.closeAll()
            await proxy.stop()
            await target.stop()
            throw error
        }
        pool.closeAll()
        await proxy.stop()
        await target.stop()
    }

    // MARK: - SOCKS5 Proxy Tunnel (RFC 1928 + RFC 1929)

    @Test func socks5ProxyTunnelWithAuth() async throws {
        let target = try await TestServer.start(ServerSpec(tls: true))
        target.routes = [
            RouteSpec(method: "GET", path: "/socks", status: 200,
                      headers: [HeaderSpec(name: "Content-Length", value: "6")], body: "socks5"),
        ]
        let socks = try await InProcessSOCKS5Proxy.start(expectedUser: "socksuser", expectedPass: "sockspass42")
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(pool: pool)

        do {
            let req = ResolvedRequest(method: "GET", url: "https://127.0.0.1:\(target.port)/socks", headers: [], body: .none)
            let opts = TransportOptions(
                allowInsecureTLS: true,
                proxy: .socks5(host: "127.0.0.1", port: socks.port, username: "socksuser", password: "sockspass42")
            )
            let res = try await transport.send(req, options: opts)
            #expect(res.status == 200)
            #expect(String(decoding: res.body, as: UTF8.self) == "socks5")
            #expect(socks.tunnelCount == 1)

            // Wrong SOCKS5 credentials must fail without leaking password.
            let badOpts = TransportOptions(
                allowInsecureTLS: true,
                reuseConnections: false,
                proxy: .socks5(host: "127.0.0.1", port: socks.port, username: "socksuser", password: "badPassword77")
            )
            do {
                _ = try await transport.send(req, options: badOpts)
                Issue.record("Expected SOCKS5 auth failure")
            } catch let err as TransportError {
                #expect(err.code == .connect)
                #expect(err.message.lowercased().contains("authentication"))
                #expect(!err.message.contains("badPassword77"))
            }
        } catch {
            pool.closeAll()
            await socks.stop()
            await target.stop()
            throw error
        }
        pool.closeAll()
        await socks.stop()
        await target.stop()
    }

    // MARK: - Self-Signed TLS Verification & mTLS Client Certificates

    @Test func allowInsecureTLSToggleWithSelfSignedCert() async throws {
        let server = try await TestServer.start(ServerSpec(tls: true))
        server.routes = [
            RouteSpec(method: "GET", path: "/tls", status: 200,
                      headers: [HeaderSpec(name: "Content-Length", value: "2")], body: "ok"),
        ]
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(pool: pool)

        do {
            let req = ResolvedRequest(method: "GET", url: "https://127.0.0.1:\(server.port)/tls", headers: [], body: .none)

            // Strict verification (default) rejects self-signed cert.
            do {
                _ = try await transport.send(req, options: TransportOptions(allowInsecureTLS: false))
                Issue.record("Expected TLS certificate verification failure")
            } catch let err as TransportError {
                #expect(err.code == .tlsCertificate || err.code == .tls)
            }

            // Enabling allowInsecureTLS succeeds.
            let ok = try await transport.send(req, options: TransportOptions(allowInsecureTLS: true))
            #expect(ok.status == 200)
            #expect(String(decoding: ok.body, as: UTF8.self) == "ok")
        } catch {
            pool.closeAll()
            await server.stop()
            throw error
        }
        pool.closeAll()
        await server.stop()
    }

    @Test func mutualTLSClientCertificateAndCustomCA() async throws {
        let pki = try EphemeralMTLSBundle.create()
        defer { pki.cleanup() }

        let server = try await InProcessMTLSServer.start(pki: pki)
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(pool: pool)

        do {
            let req = ResolvedRequest(method: "GET", url: "https://localhost:\(server.port)/mtls", headers: [], body: .none)

            // 1. Without a client certificate, mTLS server rejects handshake.
            do {
                _ = try await transport.send(req, options: TransportOptions(allowInsecureTLS: true))
                Issue.record("Expected mTLS handshake failure when client presents no certificate")
            } catch let err as TransportError {
                #expect(err.code == .tls || err.code == .tlsCertificate || err.code == .connectionClosed)
            }

            // 2. With matching PEM client cert + custom CA bundle (and strict verification ON!), mTLS succeeds.
            let certConfig = ClientCertificateConfig(
                host: "localhost",
                port: server.port,
                certificatePath: pki.clientCertURL.path,
                keyPath: pki.clientKeyURL.path,
                caBundlePath: pki.caCertURL.path
            )
            let ok = try await transport.send(req, options: TransportOptions(
                allowInsecureTLS: false,
                clientCertificates: [certConfig]
            ))
            #expect(ok.status == 200)
            #expect(String(decoding: ok.body, as: UTF8.self) == "mtls-ok")

            // 3. Second request with the same client cert config reuses the connection; a different config does not.
            let reused = try await transport.send(req, options: TransportOptions(
                allowInsecureTLS: false,
                clientCertificates: [certConfig]
            ))
            #expect(reused.reused == true)

            let secondCertConfig = ClientCertificateConfig(
                host: "localhost",
                port: server.port,
                certificatePath: pki.clientCertURL.path,
                keyPath: pki.clientKeyURL.path,
                caBundlePath: pki.caCertURL.path
            )
            // Distinct ClientCertificateConfig (different id) isolates pool key.
            let isolated = try await transport.send(req, options: TransportOptions(
                allowInsecureTLS: false,
                clientCertificates: [secondCertConfig]
            ))
            #expect(isolated.reused == false)
        } catch {
            pool.closeAll()
            await server.stop()
            throw error
        }
        pool.closeAll()
        await server.stop()
    }

    // MARK: - CookieJar CRUD Management Helpers

    @Test func cookieJarCRUDHelpers() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let jar = CookieJar(now: { now })

        let c1 = Cookie(name: "sid", value: "abc", domain: ".Example.COM", hostOnly: false, path: "/",
                        expires: now.addingTimeInterval(3600), secure: true, httpOnly: true, sameSite: "Lax", created: now)
        let c2 = Cookie(name: "theme", value: "dark", domain: "example.com", hostOnly: true, path: "/app",
                        expires: nil, secure: false, httpOnly: false, sameSite: nil, created: now)
        let c3 = Cookie(name: "other", value: "1", domain: "api.other.test", hostOnly: true, path: "/",
                        expires: nil, secure: false, httpOnly: false, sameSite: nil, created: now)

        jar.upsert(c1)
        jar.upsert(c2)
        jar.upsert(c3)

        #expect(jar.allCookies().count == 3)
        #expect(jar.cookies(forDomain: "example.com").count == 2)
        #expect(jar.cookies(forDomain: ".EXAMPLE.COM").count == 2)
        #expect(jar.cookies(forDomain: "api.other.test").count == 1)

        // Upsert replaces existing (name, domain, path) while preserving created timestamp.
        var updated = c1
        updated.value = "xyz"
        updated.created = now.addingTimeInterval(50)
        jar.upsert(updated)
        let fetched = jar.cookies(forDomain: "example.com").first { $0.name == "sid" }
        #expect(fetched?.value == "xyz")
        #expect(fetched?.created == now)

        // Delete one cookie by (name, domain, path).
        jar.delete(name: "theme", domain: "example.com", path: "/app")
        #expect(jar.cookies(forDomain: "example.com").count == 1)
        #expect(jar.allCookies().count == 2)

        // Clear one domain leaves other domains untouched.
        jar.clearDomain("example.com")
        #expect(jar.cookies(forDomain: "example.com").isEmpty)
        #expect(jar.cookies(forDomain: "api.other.test").count == 1)

        // Clear all empties the jar.
        jar.clearAll()
        #expect(jar.allCookies().isEmpty)
    }
}

// MARK: - In-Process Async HTTP Forward & CONNECT Proxy (NIO singleton loop, zero .wait())

private final class InProcessHTTPProxy: @unchecked Sendable {
    private let lock = NSLock()
    private var _connectCount = 0
    private var _forwardCount = 0
    private var channel: Channel?
    let port: Int
    let expectedAuthHeader: String?

    var connectCount: Int { lock.withLock { _connectCount } }
    var forwardCount: Int { lock.withLock { _forwardCount } }
    func noteConnect() { lock.withLock { _connectCount += 1 } }
    func noteForward() { lock.withLock { _forwardCount += 1 } }

    private init(channel: Channel, expectedAuthHeader: String?) {
        self.channel = channel
        self.port = channel.localAddress?.port ?? 0
        self.expectedAuthHeader = expectedAuthHeader
    }

    static func start(expectedUser: String?, expectedPass: String?) async throws -> InProcessHTTPProxy {
        let authHeader: String? = (expectedUser != nil || expectedPass != nil)
            ? "Basic " + Data("\(expectedUser ?? ""):\(expectedPass ?? "")".utf8).base64EncodedString()
            : nil
        let box = ProxyBox()
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
            .childChannelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    try ch.pipeline.syncOperations.addHandler(HTTPProxyServerHandler(box: box, expectedAuth: authHeader))
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        let proxy = InProcessHTTPProxy(channel: channel, expectedAuthHeader: authHeader)
        box.set(proxy)
        return proxy
    }

    func stop() async {
        try? await channel?.close().get()
    }
}

private final class ProxyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var proxy: InProcessHTTPProxy?
    func set(_ p: InProcessHTTPProxy) { lock.withLock { proxy = p } }
    func get() -> InProcessHTTPProxy? { lock.withLock { proxy } }
}

private final class HTTPProxyServerHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    private let box: ProxyBox
    private let expectedAuth: String?
    private var buffer = ByteBuffer()
    private var handled = false

    init(box: ProxyBox, expectedAuth: String?) {
        self.box = box
        self.expectedAuth = expectedAuth
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard !handled else { return }
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)
        let bytes = Array(buffer.readableBytesView)
        guard bytes.count >= 4 else { return }
        var headEnd: Int?
        for i in 0...(bytes.count - 4) where bytes[i] == 13 && bytes[i + 1] == 10 && bytes[i + 2] == 13 && bytes[i + 3] == 10 {
            headEnd = i + 4
            break
        }
        guard let headLen = headEnd, let headStr = buffer.readString(length: headLen) else { return }
        handled = true
        let lines = headStr.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        guard let requestLine = lines.first else { context.close(promise: nil); return }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { context.close(promise: nil); return }
        let method = String(parts[0])
        let uri = String(parts[1])

        if let expectedAuth {
            let provided = lines.dropFirst().first { $0.lowercased().hasPrefix("proxy-authorization:") }
                .map { String($0.dropFirst("proxy-authorization:".count)).trimmingCharacters(in: .whitespaces) }
            if provided != expectedAuth {
                let resp = "HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                let ctx = NIOLoopBound(context, eventLoop: context.eventLoop)
                context.writeAndFlush(NIOAny(context.channel.allocator.buffer(string: resp))).whenComplete { _ in
                    ctx.value.close(promise: nil)
                }
                return
            }
        }

        let clientChannel = context.channel
        let loop = context.eventLoop
        if method == "CONNECT" {
            box.get()?.noteConnect()
            let hostPort = uri.split(separator: ":")
            guard hostPort.count == 2, let port = Int(hostPort[1]) else { context.close(promise: nil); return }
            let targetHost = String(hostPort[0])
            let leftover = buffer.readableBytes > 0 ? buffer : nil
            ClientBootstrap(group: loop)
                .connect(host: targetHost, port: port)
                .whenComplete { result in
                    switch result {
                    case .failure:
                        clientChannel.close(promise: nil)
                    case .success(let upstream):
                        let resp = clientChannel.allocator.buffer(string: "HTTP/1.1 200 Connection Established\r\n\r\n")
                        clientChannel.writeAndFlush(resp).whenComplete { _ in
                            clientChannel.pipeline.removeHandler(self).whenComplete { _ in
                                _ = clientChannel.pipeline.addHandler(RelayHandler(peer: upstream))
                                _ = upstream.pipeline.addHandler(RelayHandler(peer: clientChannel))
                                if let leftover { upstream.writeAndFlush(leftover, promise: nil) }
                            }
                        }
                    }
                }
        } else {
            box.get()?.noteForward()
            guard let url = URL(string: uri), let targetHost = url.host else { context.close(promise: nil); return }
            let targetPort = url.port ?? 80
            let path = url.path.isEmpty ? "/" : url.path
            let query = url.query.map { "?\($0)" } ?? ""
            var forwarded = "\(method) \(path)\(query) HTTP/1.1\r\n"
            for line in lines.dropFirst() where !line.lowercased().hasPrefix("proxy-authorization:") {
                forwarded += "\(line)\r\n"
            }
            forwarded += "\r\n"
            var initialBytes = clientChannel.allocator.buffer(string: forwarded)
            if buffer.readableBytes > 0 { initialBytes.writeBuffer(&buffer) }
            let payload = initialBytes
            ClientBootstrap(group: loop)
                .connect(host: targetHost, port: targetPort)
                .whenComplete { result in
                    switch result {
                    case .failure:
                        clientChannel.close(promise: nil)
                    case .success(let upstream):
                        clientChannel.pipeline.removeHandler(self).whenComplete { _ in
                            _ = clientChannel.pipeline.addHandler(RelayHandler(peer: upstream))
                            _ = upstream.pipeline.addHandler(RelayHandler(peer: clientChannel))
                            upstream.writeAndFlush(payload, promise: nil)
                        }
                    }
                }
        }
    }
}

// MARK: - In-Process Async SOCKS5 Proxy (RFC 1928 + RFC 1929)

private final class InProcessSOCKS5Proxy: @unchecked Sendable {
    private let lock = NSLock()
    private var _tunnelCount = 0
    private var channel: Channel?
    let port: Int

    var tunnelCount: Int { lock.withLock { _tunnelCount } }
    func noteTunnel() { lock.withLock { _tunnelCount += 1 } }

    private init(channel: Channel) {
        self.channel = channel
        self.port = channel.localAddress?.port ?? 0
    }

    static func start(expectedUser: String?, expectedPass: String?) async throws -> InProcessSOCKS5Proxy {
        let box = SocksBox()
        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
            .childChannelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    try ch.pipeline.syncOperations.addHandler(
                        SOCKS5ServerHandler(box: box, expectedUser: expectedUser, expectedPass: expectedPass)
                    )
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        let server = InProcessSOCKS5Proxy(channel: channel)
        box.set(server)
        return server
    }

    func stop() async {
        try? await channel?.close().get()
    }
}

private final class SocksBox: @unchecked Sendable {
    private let lock = NSLock()
    private var proxy: InProcessSOCKS5Proxy?
    func set(_ p: InProcessSOCKS5Proxy) { lock.withLock { proxy = p } }
    func get() -> InProcessSOCKS5Proxy? { lock.withLock { proxy } }
}

private final class SOCKS5ServerHandler: ChannelInboundHandler, RemovableChannelHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    private enum State { case greeting, auth, request, done }
    private let box: SocksBox
    private let expectedUser: String?
    private let expectedPass: String?
    private var state: State = .greeting
    private var buffer = ByteBuffer()

    init(box: SocksBox, expectedUser: String?, expectedPass: String?) {
        self.box = box
        self.expectedUser = expectedUser
        self.expectedPass = expectedPass
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard state != .done else { return }
        var chunk = unwrapInboundIn(data)
        buffer.writeBuffer(&chunk)
        process(context: context)
    }

    private func process(context: ChannelHandlerContext) {
        while state != .done {
            switch state {
            case .greeting:
                guard buffer.readableBytes >= 2 else { return }
                let saved = buffer.readerIndex
                guard let ver = buffer.readInteger(as: UInt8.self),
                      let nmethods = buffer.readInteger(as: UInt8.self),
                      buffer.readableBytes >= Int(nmethods),
                      let methods = buffer.readBytes(length: Int(nmethods)) else {
                    buffer.moveReaderIndex(to: saved)
                    return
                }
                guard ver == 0x05 else { context.close(promise: nil); return }
                let needsAuth = expectedUser != nil || expectedPass != nil
                var reply = context.channel.allocator.buffer(capacity: 2)
                reply.writeInteger(UInt8(0x05))
                if needsAuth {
                    if methods.contains(0x02) {
                        reply.writeInteger(UInt8(0x02))
                        state = .auth
                    } else {
                        reply.writeInteger(UInt8(0xFF))
                        state = .done
                    }
                } else {
                    reply.writeInteger(UInt8(0x00))
                    state = .request
                }
                context.writeAndFlush(NIOAny(reply), promise: nil)

            case .auth:
                guard buffer.readableBytes >= 2 else { return }
                let saved = buffer.readerIndex
                guard let _ = buffer.readInteger(as: UInt8.self),
                      let ulen = buffer.readInteger(as: UInt8.self),
                      buffer.readableBytes >= Int(ulen) + 1,
                      let uStr = buffer.readString(length: Int(ulen)),
                      let plen = buffer.readInteger(as: UInt8.self),
                      buffer.readableBytes >= Int(plen),
                      let pStr = buffer.readString(length: Int(plen)) else {
                    buffer.moveReaderIndex(to: saved)
                    return
                }
                var reply = context.channel.allocator.buffer(capacity: 2)
                reply.writeInteger(UInt8(0x01))
                if uStr == (expectedUser ?? "") && pStr == (expectedPass ?? "") {
                    reply.writeInteger(UInt8(0x00))
                    state = .request
                    context.writeAndFlush(NIOAny(reply), promise: nil)
                } else {
                    reply.writeInteger(UInt8(0x01))
                    state = .done
                    let ctx = NIOLoopBound(context, eventLoop: context.eventLoop)
                    context.writeAndFlush(NIOAny(reply)).whenComplete { _ in ctx.value.close(promise: nil) }
                }

            case .request:
                guard buffer.readableBytes >= 4 else { return }
                let saved = buffer.readerIndex
                guard let _ = buffer.readInteger(as: UInt8.self),
                      let cmd = buffer.readInteger(as: UInt8.self),
                      let _ = buffer.readInteger(as: UInt8.self),
                      let atyp = buffer.readInteger(as: UInt8.self) else { return }
                let targetHost: String
                switch atyp {
                case 0x01:
                    guard buffer.readableBytes >= 6, let bytes = buffer.readBytes(length: 4) else {
                        buffer.moveReaderIndex(to: saved); return
                    }
                    targetHost = bytes.map(String.init).joined(separator: ".")
                case 0x03:
                    guard buffer.readableBytes >= 1,
                          let len = buffer.readInteger(as: UInt8.self),
                          buffer.readableBytes >= Int(len) + 2,
                          let host = buffer.readString(length: Int(len)) else {
                        buffer.moveReaderIndex(to: saved); return
                    }
                    targetHost = host
                default:
                    context.close(promise: nil)
                    return
                }
                guard let port = buffer.readInteger(endianness: .big, as: UInt16.self), cmd == 0x01 else {
                    context.close(promise: nil)
                    return
                }
                state = .done
                box.get()?.noteTunnel()
                let clientChannel = context.channel
                let loop = context.eventLoop
                let leftover = buffer.readableBytes > 0 ? buffer : nil
                ClientBootstrap(group: loop)
                    .connect(host: targetHost, port: Int(port))
                    .whenComplete { result in
                        switch result {
                        case .failure:
                            var failReply = clientChannel.allocator.buffer(capacity: 10)
                            failReply.writeBytes([0x05, 0x05, 0x00, 0x01, 0, 0, 0, 0, 0, 0])
                            clientChannel.writeAndFlush(failReply).whenComplete { _ in clientChannel.close(promise: nil) }
                        case .success(let upstream):
                            var okReply = clientChannel.allocator.buffer(capacity: 10)
                            okReply.writeBytes([0x05, 0x00, 0x00, 0x01, 127, 0, 0, 1, 0, 0])
                            clientChannel.writeAndFlush(okReply).whenComplete { _ in
                                clientChannel.pipeline.removeHandler(self).whenComplete { _ in
                                    _ = clientChannel.pipeline.addHandler(RelayHandler(peer: upstream))
                                    _ = upstream.pipeline.addHandler(RelayHandler(peer: clientChannel))
                                    if let leftover { upstream.writeAndFlush(leftover, promise: nil) }
                                }
                            }
                        }
                    }
                return

            case .done:
                return
            }
        }
    }
}

/// Relays raw TCP bytes bidirectionally between proxy client and upstream server.
private final class RelayHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    private let peer: Channel

    init(peer: Channel) { self.peer = peer }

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

// MARK: - Ephemeral mTLS PKI & In-Process mTLS Server

private struct EphemeralMTLSBundle: @unchecked Sendable {
    let dir: URL
    let caCert: NIOSSLCertificate
    let serverCert: NIOSSLCertificate
    let serverKey: NIOSSLPrivateKey
    let caCertURL: URL
    let clientCertURL: URL
    let clientKeyURL: URL

    static func create() throws -> EphemeralMTLSBundle {
        let now = Date()
        let notBefore = now.addingTimeInterval(-3600)
        let notAfter = now.addingTimeInterval(86400)

        // 1. CA certificate
        let caPriv = P256.Signing.PrivateKey()
        let caName = try DistinguishedName { CommonName("Specly Test Root CA") }
        let caX509 = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(caPriv.publicKey),
            notValidBefore: notBefore,
            notValidAfter: notAfter,
            issuer: caName,
            subject: caName,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.isCertificateAuthority(maxPathLength: nil))
                KeyUsage(keyCertSign: true, cRLSign: true)
            },
            issuerPrivateKey: .init(caPriv)
        )
        let caPEM = try caX509.serializeAsPEM().pemString

        // 2. Server certificate signed by CA (for localhost)
        let srvPriv = P256.Signing.PrivateKey()
        let srvName = try DistinguishedName { CommonName("localhost") }
        let srvX509 = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(srvPriv.publicKey),
            notValidBefore: notBefore,
            notValidAfter: notAfter,
            issuer: caName,
            subject: srvName,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                SubjectAlternativeNames([.dnsName("localhost")])
                try ExtendedKeyUsage([.serverAuth])
            },
            issuerPrivateKey: .init(caPriv)
        )
        let srvPEM = try srvX509.serializeAsPEM().pemString

        // 3. Client certificate signed by CA
        let cliPriv = P256.Signing.PrivateKey()
        let cliName = try DistinguishedName { CommonName("specly-mtls-client") }
        let cliX509 = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(cliPriv.publicKey),
            notValidBefore: notBefore,
            notValidAfter: notAfter,
            issuer: caName,
            subject: cliName,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                try ExtendedKeyUsage([.clientAuth])
            },
            issuerPrivateKey: .init(caPriv)
        )
        let cliPEM = try cliX509.serializeAsPEM().pemString

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("specly-mtls-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let caCertURL = dir.appendingPathComponent("ca.pem")
        let clientCertURL = dir.appendingPathComponent("client.pem")
        let clientKeyURL = dir.appendingPathComponent("client-key.pem")
        try Data(caPEM.utf8).write(to: caCertURL)
        try Data(cliPEM.utf8).write(to: clientCertURL)
        try Data(cliPriv.pemRepresentation.utf8).write(to: clientKeyURL)

        return EphemeralMTLSBundle(
            dir: dir,
            caCert: try NIOSSLCertificate(bytes: Array(caPEM.utf8), format: .pem),
            serverCert: try NIOSSLCertificate(bytes: Array(srvPEM.utf8), format: .pem),
            serverKey: try NIOSSLPrivateKey(bytes: Array(srvPriv.pemRepresentation.utf8), format: .pem),
            caCertURL: caCertURL,
            clientCertURL: clientCertURL,
            clientKeyURL: clientKeyURL
        )
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: dir)
    }
}

private final class InProcessMTLSServer: @unchecked Sendable {
    private var channel: Channel?
    let port: Int

    private init(channel: Channel) {
        self.channel = channel
        self.port = channel.localAddress?.port ?? 0
    }

    static func start(pki: EphemeralMTLSBundle) async throws -> InProcessMTLSServer {
        var cfg = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(pki.serverCert)],
            privateKey: .privateKey(pki.serverKey)
        )
        cfg.trustRoots = .certificates([pki.caCert])
        cfg.certificateVerification = .noHostnameVerification
        cfg.applicationProtocols = ["http/1.1"]
        let sslContext = try NIOSSLContext(configuration: cfg)

        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
            .childChannelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    try ch.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: sslContext))
                    try ch.pipeline.syncOperations.addHandler(ByteToMessageHandler(HTTPRequestDecoder()))
                    try ch.pipeline.syncOperations.addHandler(SimpleMTLSResponder())
                }
            }
            .bind(host: "127.0.0.1", port: 0).get()
        return InProcessMTLSServer(channel: channel)
    }

    func stop() async {
        try? await channel?.close().get()
    }
}

private final class SimpleMTLSResponder: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .end = unwrapInboundIn(data) {
            let response = "HTTP/1.1 200 OK\r\nContent-Length: 7\r\n\r\nmtls-ok"
            context.writeAndFlush(NIOAny(context.channel.allocator.buffer(string: response)), promise: nil)
        }
    }
}
