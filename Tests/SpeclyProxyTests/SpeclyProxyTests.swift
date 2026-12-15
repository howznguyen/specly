import Crypto
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL
import SpeclyCore
import SpeclyHTTP
import SpeclyOpenAPI
import SpeclyProxy
import Testing
import X509

@Suite("SpeclyProxy Capture Proxy")
struct SpeclyProxyTests {

    // MARK: - 1. Root CA Persistence & Dynamic Leaf Certificate Minting

    @Test func rootCAPersistenceReloadAndDynamicLeafSigning() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("specly-proxy-ca-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // First launch generates and persists CA cert + 0600 private key.
        let ca1 = try ProxyCertificateAuthority(directory: tempDir)
        #expect(FileManager.default.fileExists(atPath: ca1.caCertificatePath.path))
        #expect(FileManager.default.fileExists(atPath: ca1.caKeyPath.path))
        #expect(ca1.caCertificatePEM.contains("BEGIN CERTIFICATE"))
        #expect(ca1.caCertificate.subject.description.contains("Specly Local Proxy CA"))

        let keyAttrs = try FileManager.default.attributesOfItem(atPath: ca1.caKeyPath.path)
        let perms = (keyAttrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Second launch reloads exact same persisted CA without regenerating.
        let ca2 = try ProxyCertificateAuthority(directory: tempDir)
        #expect(ca2.caCertificatePEM == ca1.caCertificatePEM)
        #expect(ca2.caCertificate.serialNumber == ca1.caCertificate.serialNumber)

        // Dynamically mint a per-host leaf certificate with DNS SAN.
        let leaf = try ca2.leafCertificate(forHost: "api.example.com")
        let parsedLeaf = try Certificate(pemEncoded: leaf.certificatePEM)
        #expect(parsedLeaf.issuer == ca2.caCertificate.subject)
        #expect(parsedLeaf.subject.description.contains("api.example.com"))

        let sanExt = try parsedLeaf.extensions.subjectAlternativeNames
        let names = sanExt.map { Array($0) } ?? []
        #expect(names.contains(.dnsName("api.example.com")))

        // Validity should be roughly 30 days.
        let validityDays = parsedLeaf.notValidAfter.timeIntervalSince(parsedLeaf.notValidBefore) / 86_400
        #expect(validityDays >= 29.0 && validityDays <= 31.5)

        // Cached leaf returns identical material for the same host.
        let cachedLeaf = try ca2.leafCertificate(forHost: "API.EXAMPLE.COM")
        #expect(cachedLeaf.certificatePEM == leaf.certificatePEM)

        // Ready-to-use NIOSSL TLSConfiguration builds cleanly.
        let tlsConfig = try ca2.tlsConfiguration(forHost: "api.example.com")
        #expect(!tlsConfig.certificateChain.isEmpty)

        // IP address hosts receive an IP SAN entry.
        let ipLeaf = try ca2.leafCertificate(forHost: "127.0.0.1")
        let parsedIP = try Certificate(pemEncoded: ipLeaf.certificatePEM)
        let ipSANs = try parsedIP.extensions.subjectAlternativeNames.map { Array($0) } ?? []
        let hasIPv4SAN = ipSANs.contains { name in
            if case .ipAddress(let octets) = name {
                return Array(octets.bytes) == [127, 0, 0, 1]
            }
            return false
        }
        #expect(hasIPv4SAN)
    }

    // MARK: - 2. Plain HTTP Proxy Forwarding & Exchange Capture

    @Test func plainHTTPForwardingCapturesRequestAndResponse() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("specly-proxy-http-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let upstream = try await InProcessTestHTTPServer.start(tls: false) { req in
            #expect(req.method == "POST")
            #expect(req.uri == "/api/v1/orders?env=dev")
            #expect(req.headers.first(named: "X-Client-Trace") == "trace-123")
            return TestHTTPResponse(
                status: .created,
                headers: [
                    HTTPHeader("Content-Type", "application/json"),
                    HTTPHeader("X-Upstream-Server", "specly-test"),
                ],
                body: Data(#"{"id":99,"status":"created"}"#.utf8)
            )
        }

        let ca = try ProxyCertificateAuthority(directory: tempDir)
        let proxy = try CaptureProxyServer(
            configuration: CaptureProxyConfiguration(port: 0, sslDecryptionEnabled: true),
            certificateAuthority: ca
        )
        let stream = await proxy.exchanges()
        let proxyPort = try await proxy.start()
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(pool: pool)

        do {
            let capturedTask = Task { () -> CapturedExchange? in
                for await item in stream {
                    return item
                }
                return nil
            }

            let req = ResolvedRequest(
                method: "POST",
                url: "http://127.0.0.1:\(upstream.port)/api/v1/orders?env=dev",
                headers: [
                    HTTPHeader("X-Client-Trace", "trace-123"),
                    HTTPHeader("Authorization", "Bearer top-secret-token"),
                ],
                body: .json(#"{"item":"coffee"}"#)
            )
            let res = try await transport.send(
                req,
                options: TransportOptions(
                    reuseConnections: false,
                    proxy: .http(host: "127.0.0.1", port: proxyPort)
                )
            )

            #expect(res.status == 201)
            #expect(res.headers.first(named: "X-Upstream-Server") == "specly-test")
            #expect(String(decoding: res.body, as: UTF8.self) == #"{"id":99,"status":"created"}"#)

            let captured = try await awaitWithTimeout(seconds: 5) { await capturedTask.value }
            #expect(captured != nil)
            #expect(captured?.method == "POST")
            #expect(captured?.scheme == "http")
            #expect(captured?.isHTTPS == false)
            #expect(captured?.isTunnelOnly == false)
            #expect(captured?.mappedLocally == false)
            #expect(captured?.path == "/api/v1/orders?env=dev")
            #expect(captured?.statusCode == 201)
            #expect(captured?.requestBodyPreview == #"{"item":"coffee"}"#)
            #expect(captured?.responseBodyPreview == #"{"id":99,"status":"created"}"#)
            #expect(captured?.responseHeaders.first(named: "X-Upstream-Server") == "specly-test")
            #expect(upstream.hitCount == 1)
        } catch {
            pool.closeAll()
            await proxy.stop()
            await upstream.stop()
            throw error
        }

        pool.closeAll()
        await proxy.stop()
        await upstream.stop()
    }

    // MARK: - 3. HTTPS CONNECT MITM Decryption (Client Trusts ONLY Generated Root CA)

    @Test func httpsConnectMITMDecryptionEndToEndWithStrictRootCATrust() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("specly-proxy-mitm-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let upstream = try await InProcessTestHTTPServer.start(tls: true) { req in
            TestHTTPResponse(
                status: .ok,
                headers: [
                    HTTPHeader("Content-Type", "application/json"),
                    HTTPHeader("X-Decrypted-Test", "yes"),
                ],
                body: Data(#"{"user":"ada","path":"\#(req.uri)"}"#.utf8)
            )
        }

        let ca = try ProxyCertificateAuthority(directory: tempDir)
        let proxy = try CaptureProxyServer(
            configuration: CaptureProxyConfiguration(
                port: 0,
                sslDecryptionEnabled: true,
                allowInsecureUpstreamTLS: true
            ),
            certificateAuthority: ca
        )
        let stream = await proxy.exchanges()
        let proxyPort = try await proxy.start()
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(pool: pool)

        do {
            let capturedTask = Task { () -> CapturedExchange? in
                for await item in stream {
                    return item
                }
                return nil
            }

            // Client has strict TLS verification enabled (allowInsecureTLS: false) and trusts ONLY our Root CA!
            let caTrustOnly = ClientCertificateConfig(
                host: "localhost",
                port: upstream.port,
                caBundlePath: ca.caCertificatePath.path
            )
            let req = ResolvedRequest(
                method: "GET",
                url: "https://localhost:\(upstream.port)/v1/profile",
                headers: [HTTPHeader("X-Requested-With", "SpeclyProxyTest")],
                body: .none
            )
            let res = try await transport.send(
                req,
                options: TransportOptions(
                    allowInsecureTLS: false,
                    reuseConnections: false,
                    proxy: .http(host: "127.0.0.1", port: proxyPort),
                    clientCertificates: [caTrustOnly]
                )
            )

            #expect(res.status == 200)
            #expect(res.headers.first(named: "X-Decrypted-Test") == "yes")
            #expect(String(decoding: res.body, as: UTF8.self) == #"{"user":"ada","path":"/v1/profile"}"#)

            let captured = try await awaitWithTimeout(seconds: 5) { await capturedTask.value }
            #expect(captured != nil)
            #expect(captured?.isHTTPS == true)
            #expect(captured?.isTunnelOnly == false)
            #expect(captured?.scheme == "https")
            #expect(captured?.host == "localhost")
            #expect(captured?.port == upstream.port)
            #expect(captured?.method == "GET")
            #expect(captured?.path == "/v1/profile")
            #expect(captured?.statusCode == 200)
            #expect(captured?.responseBodyPreview == #"{"user":"ada","path":"/v1/profile"}"#)
        } catch {
            pool.closeAll()
            await proxy.stop()
            await upstream.stop()
            throw error
        }

        pool.closeAll()
        await proxy.stop()
        await upstream.stop()
    }

    // MARK: - 4. HTTPS CONNECT Passthrough Tunnel (SSL Decryption Disabled)

    @Test func httpsConnectPassthroughWhenDecryptionDisabled() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("specly-proxy-tunnel-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let upstream = try await InProcessTestHTTPServer.start(tls: true) { _ in
            TestHTTPResponse(
                status: .ok,
                headers: [HTTPHeader("Content-Type", "text/plain")],
                body: Data("opaque-tunnel-ok".utf8)
            )
        }

        let ca = try ProxyCertificateAuthority(directory: tempDir)
        let proxy = try CaptureProxyServer(
            configuration: CaptureProxyConfiguration(port: 0, sslDecryptionEnabled: false),
            certificateAuthority: ca
        )
        let stream = await proxy.exchanges()
        let proxyPort = try await proxy.start()
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(pool: pool)

        do {
            let capturedTask = Task { () -> CapturedExchange? in
                for await item in stream {
                    return item
                }
                return nil
            }

            let req = ResolvedRequest(method: "GET", url: "https://127.0.0.1:\(upstream.port)/opaque")
            let res = try await transport.send(
                req,
                options: TransportOptions(
                    allowInsecureTLS: true,
                    reuseConnections: false,
                    proxy: .http(host: "127.0.0.1", port: proxyPort)
                )
            )

            #expect(res.status == 200)
            #expect(String(decoding: res.body, as: UTF8.self) == "opaque-tunnel-ok")

            let captured = try await awaitWithTimeout(seconds: 5) { await capturedTask.value }
            #expect(captured?.isTunnelOnly == true)
            #expect(captured?.isHTTPS == true)
            #expect(captured?.method == "CONNECT")
            #expect(captured?.statusCode == 200)
        } catch {
            pool.closeAll()
            await proxy.stop()
            await upstream.stop()
            throw error
        }

        pool.closeAll()
        await proxy.stop()
        await upstream.stop()
    }

    // MARK: - 5. Live OpenAPI Response Validation on Proxied Traffic

    @Test func liveOpenAPIValidationCatchesSchemaDriftAutomatically() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("specly-proxy-openapi-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let specYAML = """
        openapi: 3.1.0
        info:
          title: Users API
          version: 1.0.0
        paths:
          /users/{id}:
            get:
              operationId: getUser
              summary: Fetch user by ID
              parameters:
                - name: id
                  in: path
                  required: true
                  schema:
                    type: integer
              responses:
                '200':
                  description: User object
                  content:
                    application/json:
                      schema:
                        type: object
                        required: [id, email]
                        properties:
                          id:
                            type: integer
                          email:
                            type: string
                            format: email
        """
        let parsedSpec = try SpecParser.parse(Data(specYAML.utf8))

        let upstream = try await InProcessTestHTTPServer.start(tls: false) { req in
            if req.uri == "/users/42" {
                // Deliberate schema drift: `id` is a string instead of integer, `email` is missing.
                return TestHTTPResponse(
                    status: .ok,
                    headers: [HTTPHeader("Content-Type", "application/json")],
                    body: Data(#"{"id":"forty-two"}"#.utf8)
                )
            }
            return TestHTTPResponse(
                status: .ok,
                headers: [HTTPHeader("Content-Type", "application/json")],
                body: Data(#"{"id":7,"email":"ada@example.com"}"#.utf8)
            )
        }

        let ca = try ProxyCertificateAuthority(directory: tempDir)
        let proxy = try CaptureProxyServer(
            configuration: CaptureProxyConfiguration(port: 0, sslDecryptionEnabled: true),
            certificateAuthority: ca,
            openAPISpec: parsedSpec
        )
        let stream = await proxy.exchanges()
        let proxyPort = try await proxy.start()
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(pool: pool)

        do {
            let capturedTask = Task { () -> [CapturedExchange] in
                var items: [CapturedExchange] = []
                for await item in stream {
                    items.append(item)
                    if items.count == 2 { break }
                }
                return items
            }

            // 1. Drifting response
            let driftReq = ResolvedRequest(method: "GET", url: "http://127.0.0.1:\(upstream.port)/users/42")
            _ = try await transport.send(
                driftReq,
                options: TransportOptions(reuseConnections: false, proxy: .http(host: "127.0.0.1", port: proxyPort))
            )

            // 2. Spec-compliant response
            let okReq = ResolvedRequest(method: "GET", url: "http://127.0.0.1:\(upstream.port)/users/7")
            _ = try await transport.send(
                okReq,
                options: TransportOptions(reuseConnections: false, proxy: .http(host: "127.0.0.1", port: proxyPort))
            )

            let captured = try await awaitWithTimeout(seconds: 5) { await capturedTask.value }
            #expect(captured.count == 2)

            let driftExchange = captured.first { $0.path == "/users/42" }
            #expect(driftExchange?.specValidation != nil)
            #expect(driftExchange?.specValidation?.operationPath == "/users/{id}")
            #expect(driftExchange?.specValidation?.matchesSpec == false)
            let rules = Set(driftExchange?.specValidation?.findings.map(\.rule) ?? [])
            #expect(rules.contains("type"))
            #expect(rules.contains("required"))

            let okExchange = captured.first { $0.path == "/users/7" }
            #expect(okExchange?.specValidation != nil)
            #expect(okExchange?.specValidation?.operationPath == "/users/{id}")
            #expect(okExchange?.specValidation?.matchesSpec == true)
        } catch {
            pool.closeAll()
            await proxy.stop()
            await upstream.stop()
            throw error
        }

        pool.closeAll()
        await proxy.stop()
        await upstream.stop()
    }

    // MARK: - 6. Map Local Rule Interception (Zero Upstream Hits)

    @Test func mapLocalRuleInterceptsWithoutContactingUpstream() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("specly-proxy-maplocal-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let upstream = try await InProcessTestHTTPServer.start(tls: false) { _ in
            TestHTTPResponse(
                status: .internalServerError,
                headers: [HTTPHeader("Content-Type", "text/plain")],
                body: Data("upstream-should-not-be-called".utf8)
            )
        }

        let rule = ProxyMapLocalRule(
            name: "Feature Flags Mock",
            enabled: true,
            hostPattern: "127.0.0.1",
            pathPrefix: "/api/v1/flags",
            method: "GET",
            statusCode: 200,
            contentType: "application/json",
            bodySource: .inline(#"{"betaCheckout":true}"#)
        )

        // Verify wildcard matching rules as well.
        #expect(ProxyHostPattern.matches("*.api.example.com", host: "v2.api.example.com"))
        #expect(!ProxyHostPattern.matches("*.api.example.com", host: "api.example.com"))
        #expect(ProxyHostPattern.matches("", host: "anything.local"))

        let ca = try ProxyCertificateAuthority(directory: tempDir)
        let proxy = try CaptureProxyServer(
            configuration: CaptureProxyConfiguration(port: 0, sslDecryptionEnabled: true),
            certificateAuthority: ca,
            mapLocalRules: [rule]
        )
        let stream = await proxy.exchanges()
        let proxyPort = try await proxy.start()
        let pool = ConnectionPool()
        let transport = NIOHTTPTransport(pool: pool)

        do {
            let capturedTask = Task { () -> CapturedExchange? in
                for await item in stream {
                    return item
                }
                return nil
            }

            let req = ResolvedRequest(method: "GET", url: "http://127.0.0.1:\(upstream.port)/api/v1/flags?user=1")
            let res = try await transport.send(
                req,
                options: TransportOptions(reuseConnections: false, proxy: .http(host: "127.0.0.1", port: proxyPort))
            )

            #expect(res.status == 200)
            #expect(String(decoding: res.body, as: UTF8.self) == #"{"betaCheckout":true}"#)
            #expect(res.headers.first(named: "X-Specly-Map-Local") == "Feature Flags Mock")
            #expect(upstream.hitCount == 0)

            let captured = try await awaitWithTimeout(seconds: 5) { await capturedTask.value }
            #expect(captured?.mappedLocally == true)
            #expect(captured?.matchedRuleName == "Feature Flags Mock")
            #expect(captured?.statusCode == 200)
            #expect(captured?.responseBodyPreview == #"{"betaCheckout":true}"#)
        } catch {
            pool.closeAll()
            await proxy.stop()
            await upstream.stop()
            throw error
        }

        pool.closeAll()
        await proxy.stop()
        await upstream.stop()
    }

    // MARK: - 7. toSpeclyRequest & redactedMarkdownForAI Secret Safety

    @Test func toSpeclyRequestAndRedactedMarkdownProtectSecretsAndAvoidEmDashes() {
        let exchange = CapturedExchange(
            scheme: "https",
            host: "api.example.com",
            port: 443,
            method: "POST",
            path: "/v1/orders?page=2&api_key=query-secret-555",
            fullURL: "https://api.example.com/v1/orders?page=2&api_key=query-secret-555",
            isHTTPS: true,
            requestHeaders: [
                HTTPHeader("Host", "api.example.com"),
                HTTPHeader("Content-Type", "application/json"),
                HTTPHeader("Authorization", "Bearer sk-live-secret-999"),
                HTTPHeader("X-API-Key", "key-super-secret-123"),
                HTTPHeader("Cookie", "session_id=raw-cookie-777"),
                HTTPHeader("X-Request-ID", "req-safe-42"),
            ],
            requestBodyPreview: #"{"item":"book","password":"body-password-888"}"#,
            requestBodyBytes: 45,
            statusCode: 200,
            statusReason: "OK",
            responseHeaders: [
                HTTPHeader("Content-Type", "application/json"),
                HTTPHeader("Set-Cookie", "sid=resp-cookie-111; Path=/; HttpOnly"),
            ],
            responseBodyPreview: #"{"id":"wrong-type"}"#,
            responseBodyBytes: 19,
            durationMs: 84,
            specValidation: CapturedSpecValidation(
                operationMethod: "POST",
                operationPath: "/v1/orders",
                matchedStatus: "200",
                matchedMediaType: "application/json",
                findings: [
                    ValidationFinding(
                        pointer: "/id",
                        rule: "type",
                        message: "expected integer, got string \"wrong-type\""
                    ),
                ]
            )
        )

        // 1. Save to Collection conversion: baseURL substitution + secret placeholders
        let saved = exchange.toSpeclyRequest(baseURL: "https://api.example.com")
        #expect(saved.method == "POST")
        #expect(saved.url == "{{baseUrl}}/v1/orders")
        #expect(saved.query.first(where: { $0.name == "page" })?.value == "2")
        #expect(saved.query.first(where: { $0.name == "api_key" })?.value == "{{apiKey}}")
        #expect(saved.headers.first(where: { $0.name == "Authorization" })?.value == "Bearer {{accessToken}}")
        #expect(saved.headers.first(where: { $0.name == "X-API-Key" })?.value == "{{xApiKey}}")
        #expect(saved.headers.first(where: { $0.name == "Cookie" })?.value == "session_id={{session_id}}")
        #expect(saved.headers.first(where: { $0.name == "X-Request-ID" })?.value == "req-safe-42")
        #expect(!saved.headers.contains(where: { $0.name.lowercased() == "host" }))
        if case .json(let bodyText) = saved.body {
            #expect(bodyText.contains("book"))
        } else {
            Issue.record("Expected JSON body on converted Specly request")
        }

        // Verify zero raw header/query secrets leaked into SpeclyCore.Request
        let serializedHeaders = saved.headers.map(\.value).joined(separator: " ")
        let serializedQuery = saved.query.map(\.value).joined(separator: " ")
        #expect(!serializedHeaders.contains("sk-live-secret-999"))
        #expect(!serializedHeaders.contains("key-super-secret-123"))
        #expect(!serializedHeaders.contains("raw-cookie-777"))
        #expect(!serializedQuery.contains("query-secret-555"))

        // 2. Redacted Markdown for AI: includes OpenAPI drift, zero secrets, zero em-dashes
        let markdown = exchange.redactedMarkdownForAI()
        #expect(markdown.contains("Spec Drift / Findings (1)"))
        #expect(markdown.contains("/id"))
        #expect(markdown.contains("expected integer"))
        #expect(!markdown.contains("sk-live-secret-999"))
        #expect(!markdown.contains("key-super-secret-123"))
        #expect(!markdown.contains("raw-cookie-777"))
        #expect(!markdown.contains("query-secret-555"))
        #expect(!markdown.contains("body-password-888"))
        #expect(!markdown.contains("resp-cookie-111"))
        #expect(!markdown.contains("\u{2014}"))

        // 3. Redacted cURL command: zero raw secrets
        let curl = exchange.redactedCurlCommand()
        #expect(!curl.contains("sk-live-secret-999"))
        #expect(!curl.contains("key-super-secret-123"))
        #expect(!curl.contains("raw-cookie-777"))
        #expect(!curl.contains("query-secret-555"))
    }
}

// MARK: - In-Process Async Test HTTP / HTTPS Server (MultiThreadedEventLoopGroup.singleton, zero .wait())

private struct TestHTTPRequest: Sendable {
    let method: String
    let uri: String
    let headers: [HTTPHeader]
    let body: Data
}

private struct TestHTTPResponse: Sendable {
    let status: HTTPResponseStatus
    let headers: [HTTPHeader]
    let body: Data
}

private final class InProcessTestHTTPServer: @unchecked Sendable {
    private let lock = NSLock()
    private var _hitCount = 0
    private var channel: Channel?
    let port: Int

    var hitCount: Int { lock.withLock { _hitCount } }

    func recordHit() {
        lock.withLock { _hitCount += 1 }
    }

    private init(channel: Channel) {
        self.channel = channel
        self.port = channel.localAddress?.port ?? 0
    }

    static func start(
        tls: Bool,
        handler: @escaping @Sendable (TestHTTPRequest) -> TestHTTPResponse
    ) async throws -> InProcessTestHTTPServer {
        let sslContext: NIOSSLContext? = tls ? try makeSelfSignedServerContext() : nil
        let counterBox = ServerCounterBox()

        let channel = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
            .childChannelOption(.tcpOption(.tcp_nodelay), value: 1)
            .childChannelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    let sync = ch.pipeline.syncOperations
                    if let sslContext {
                        try sync.addHandler(NIOSSLServerHandler(context: sslContext))
                    }
                    try sync.addHandler(ByteToMessageHandler(HTTPRequestDecoder()))
                    try sync.addHandler(HTTPResponseEncoder())
                    try sync.addHandler(TestHTTPServerHandler(counter: counterBox, responder: handler))
                }
            }
            .bind(host: "127.0.0.1", port: 0)
            .get()

        let server = InProcessTestHTTPServer(channel: channel)
        counterBox.set(server)
        return server
    }

    func stop() async {
        try? await channel?.close().get()
    }

    private static func makeSelfSignedServerContext() throws -> NIOSSLContext {
        let now = Date()
        let key = P256.Signing.PrivateKey()
        let name = try DistinguishedName { CommonName("localhost") }
        let cert = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: .init(key.publicKey),
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(86_400),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                SubjectAlternativeNames([.dnsName("localhost")])
                try ExtendedKeyUsage([.serverAuth])
            },
            issuerPrivateKey: .init(key)
        )
        let certPEM = try cert.serializeAsPEM().pemString
        let nioCert = try NIOSSLCertificate(bytes: Array(certPEM.utf8), format: .pem)
        let nioKey = try NIOSSLPrivateKey(bytes: Array(key.pemRepresentation.utf8), format: .pem)
        var config = TLSConfiguration.makeServerConfiguration(
            certificateChain: [.certificate(nioCert)],
            privateKey: .privateKey(nioKey)
        )
        config.applicationProtocols = ["http/1.1"]
        return try NIOSSLContext(configuration: config)
    }
}

private final class ServerCounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var server: InProcessTestHTTPServer?
    func set(_ server: InProcessTestHTTPServer) { lock.withLock { self.server = server } }
    func recordHit() { lock.withLock { server }?.recordHit() }
}

private final class TestHTTPServerHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = HTTPServerRequestPart
    typealias OutboundOut = HTTPServerResponsePart

    private let counter: ServerCounterBox
    private let responder: @Sendable (TestHTTPRequest) -> TestHTTPResponse
    private var head: HTTPRequestHead?
    private var body = Data()

    init(counter: ServerCounterBox, responder: @escaping @Sendable (TestHTTPRequest) -> TestHTTPResponse) {
        self.counter = counter
        self.responder = responder
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let h):
            head = h
            body.removeAll(keepingCapacity: true)
        case .body(var buf):
            if let bytes = buf.readBytes(length: buf.readableBytes) {
                body.append(contentsOf: bytes)
            }
        case .end:
            guard let reqHead = head else { return }
            let reqBody = body
            head = nil
            body.removeAll(keepingCapacity: false)
            counter.recordHit()

            let request = TestHTTPRequest(
                method: reqHead.method.rawValue,
                uri: reqHead.uri,
                headers: reqHead.headers.map { HTTPHeader($0.name, $0.value) },
                body: reqBody
            )
            let response = responder(request)
            var outHeaders = HTTPHeaders()
            for header in response.headers {
                outHeaders.add(name: header.name, value: header.value)
            }
            outHeaders.replaceOrAdd(name: "Content-Length", value: String(response.body.count))
            outHeaders.replaceOrAdd(name: "Connection", value: "close")

            let responseHead = HTTPResponseHead(version: .http1_1, status: response.status, headers: outHeaders)
            context.write(wrapOutboundOut(.head(responseHead)), promise: nil)
            if !response.body.isEmpty {
                var buf = context.channel.allocator.buffer(capacity: response.body.count)
                buf.writeBytes(response.body)
                context.write(wrapOutboundOut(.body(.byteBuffer(buf))), promise: nil)
            }
            let ctx = NIOLoopBound(context, eventLoop: context.eventLoop)
            context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in
                ctx.value.close(promise: nil)
            }
        }
    }
}

private struct AsyncTimeoutError: Error {}

private func awaitWithTimeout<T: Sendable>(
    seconds: UInt64,
    operation: @escaping @Sendable () async -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { await operation() }
        group.addTask {
            try await Task.sleep(for: .seconds(seconds))
            throw AsyncTimeoutError()
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else {
            throw AsyncTimeoutError()
        }
        return first
    }
}
