import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import SpeclyCore
import SpeclyHTTP
import SpeclyMCP
import Testing

@Suite("SpeclyMCP")
struct SpeclyMCPTests {

    // MARK: - Helper: In-process SwiftNIO HTTP test server

    final class TestHTTPServer: @unchecked Sendable {
        struct CapturedRequest: Sendable {
            let method: String
            let uri: String
            let headers: [(String, String)]
            let body: String
        }

        struct Reply: Sendable {
            let status: HTTPResponseStatus
            let headers: [(String, String)]
            let body: String

            init(status: HTTPResponseStatus = .ok, headers: [(String, String)] = [("Content-Type", "application/json")], body: String) {
                self.status = status
                self.headers = headers
                self.body = body
            }
        }

        private let channel: Channel
        private let store: CapturedStore
        let port: Int

        final class CapturedStore: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [CapturedRequest] = []
            func append(_ req: CapturedRequest) { lock.withLock { items.append(req) } }
            var all: [CapturedRequest] { lock.withLock { items } }
        }

        var captured: [CapturedRequest] { store.all }

        private init(channel: Channel, store: CapturedStore, port: Int) {
            self.channel = channel
            self.store = store
            self.port = port
        }

        /// Starts an in-process HTTP server asynchronously on `MultiThreadedEventLoopGroup.singleton`
        /// (never blocks Swift Concurrency cooperative threads with `.wait()` or `syncShutdownGracefully()`).
        static func start(handler: @escaping @Sendable (CapturedRequest) -> Reply) async throws -> TestHTTPServer {
            let store = CapturedStore()
            let serverHandler: @Sendable (CapturedRequest) -> Reply = { req in
                store.append(req)
                return handler(req)
            }

            let bootstrap = ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                .serverChannelOption(ChannelOptions.backlog, value: 16)
                .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                .childChannelInitializer { channel in
                    channel.pipeline.configureHTTPServerPipeline().flatMap {
                        channel.pipeline.addHandler(SimpleHTTPHandler(handler: serverHandler))
                    }
                }
            let ch = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
            let port = ch.localAddress?.port ?? 0
            return TestHTTPServer(channel: ch, store: store, port: port)
        }

        func stop() async {
            try? await channel.close().get()
        }

        private final class SimpleHTTPHandler: ChannelInboundHandler, @unchecked Sendable {
            typealias InboundIn = HTTPServerRequestPart
            typealias OutboundOut = HTTPServerResponsePart

            let handler: @Sendable (CapturedRequest) -> Reply
            private var head: HTTPRequestHead?
            private var body = Data()

            init(handler: @escaping @Sendable (CapturedRequest) -> Reply) {
                self.handler = handler
            }

            func channelRead(context: ChannelHandlerContext, data: NIOAny) {
                switch unwrapInboundIn(data) {
                case .head(let h):
                    head = h
                    body = Data()
                case .body(var buf):
                    if let bytes = buf.readBytes(length: buf.readableBytes) {
                        body.append(contentsOf: bytes)
                    }
                case .end:
                    guard let h = head else { return }
                    let req = CapturedRequest(
                        method: h.method.rawValue,
                        uri: h.uri,
                        headers: h.headers.map { ($0.name, $0.value) },
                        body: String(data: body, encoding: .utf8) ?? ""
                    )
                    let reply = handler(req)
                    var headers = HTTPHeaders()
                    for (k, v) in reply.headers { headers.add(name: k, value: v) }
                    let payload = Data(reply.body.utf8)
                    headers.replaceOrAdd(name: "Content-Length", value: "\(payload.count)")
                    headers.replaceOrAdd(name: "Connection", value: "close")
                    let resHead = HTTPResponseHead(version: h.version, status: reply.status, headers: headers)
                    context.write(wrapOutboundOut(.head(resHead)), promise: nil)
                    var outBuf = context.channel.allocator.buffer(capacity: payload.count)
                    outBuf.writeBytes(payload)
                    let ch = context.channel
                    context.write(wrapOutboundOut(.body(.byteBuffer(outBuf))), promise: nil)
                    context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in
                        ch.close(promise: nil)
                    }
                }
            }
        }
    }

    // MARK: - Helper: Temp collection builder

    private func makeTempCollection(port: Int, collectionID: String = "test-col-01") throws -> (root: URL, openAPIFile: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("specly-mcp-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let openAPI = """
        openapi: "3.1.0"
        info:
          title: Test Store API
          version: "1.0.0"
        servers:
          - url: "http://127.0.0.1:\(port)"
        paths:
          /items/featured:
            get:
              operationId: getFeaturedItem
              tags: [Catalog]
              responses:
                "200":
                  description: OK
                  content:
                    application/json:
                      schema:
                        type: object
                        required: [id, name, price, inStock]
                        properties:
                          id: { type: string }
                          name: { type: string }
                          price: { type: number }
                          inStock: { type: boolean }
          /items:
            post:
              operationId: createItem
              tags: [Catalog]
              responses:
                "201":
                  description: Created
                  content:
                    application/json:
                      schema:
                        type: object
                        required: [id]
                        properties:
                          id: { type: string }
          /auth/login:
            post:
              operationId: login
              tags: [Auth]
              responses:
                "200":
                  description: OK
                  content:
                    application/json:
                      schema:
                        type: object
                        required: [sessionToken]
                        properties:
                          sessionToken: { type: string }
          /me:
            get:
              operationId: getMe
              tags: [Auth]
              responses:
                "200":
                  description: OK
                  content:
                    application/json:
                      schema:
                        type: object
                        required: [user]
                        properties:
                          user: { type: string }
        """
        let localEnv = Environment(
            name: "local",
            variables: [
                EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(port)"),
                EnvironmentVariable(name: "apiToken", value: nil, secret: true),
            ],
            identities: [
                Identity(name: "admin", variables: [
                    EnvironmentVariable(name: "roleHeader", value: "admin"),
                    EnvironmentVariable(name: "adminSecret", value: nil, secret: true),
                ]),
            ],
            defaultIdentity: "admin"
        )
        let prodEnv = Environment(
            name: "production",
            variables: [
                EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(port)"),
                EnvironmentVariable(name: "apiToken", value: nil, secret: true),
            ]
        )

        let getFeatured = Request(
            name: "get-featured",
            method: "GET",
            url: "{{baseUrl}}/items/featured",
            headers: [
                Parameter(name: "X-Role", value: "{{roleHeader}}"),
                Parameter(name: "X-Admin-Key", value: "{{adminSecret}}"),
            ],
            auth: .bearer(token: "{{apiToken}}")
        )
        let createItem = Request(
            name: "create-item",
            method: "POST",
            url: "{{baseUrl}}/items",
            body: .json(#"{"name":"Kettle"}"#)
        )
        let loginReq = Request(
            name: "login",
            method: "POST",
            url: "{{baseUrl}}/auth/login",
            captures: [
                CaptureRule(name: "sessionToken", source: .body("$.sessionToken"), scope: .run, secret: true)
            ],
            scripts: [
                Script(listen: .test, enabled: true, exec: [
                    "pm.test('login returns 200', function () { pm.response.to.have.status(200); });"
                ])
            ]
        )
        let meReq = Request(
            name: "me",
            method: "GET",
            url: "{{baseUrl}}/me",
            headers: [Parameter(name: "X-Session", value: "{{sessionToken}}")],
            scripts: [
                Script(listen: .test, enabled: true, exec: [
                    "pm.test('me has user', function () { pm.expect(pm.response.json().user).to.eql('ada'); });"
                ])
            ]
        )

        let collection = SpeclyCollection(
            id: collectionID,
            name: "Test Store",
            openAPI: OpenAPISource(source: "files/openapi.yaml"),
            items: [
                .folder(Folder(name: "catalog", items: [.request(getFeatured), .request(createItem)])),
                .folder(Folder(name: "auth", order: ["login.yaml", "me.yaml"], items: [.request(loginReq), .request(meReq)])),
            ],
            environments: [localEnv, prodEnv]
        )
        try CollectionWriter().write(collection, to: root)
        let filesDir = root.appendingPathComponent("files", isDirectory: true)
        try FileManager.default.createDirectory(at: filesDir, withIntermediateDirectories: true)
        let openAPIFile = filesDir.appendingPathComponent("openapi.yaml")
        try Data(openAPI.utf8).write(to: openAPIFile)
        return (root, openAPIFile)
    }

    // MARK: - Tests

    @Test("Initialize and tools/list expose all 6 Specly MCP tools")
    func testHandshakeAndToolsList() async throws {
        let engine = WorkspaceEngine(config: MCPServerConfig())
        let server = SpeclyMCPServer(engine: engine)
        let transport = MCPStdioTransport(server: server)

        let initReq = Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05"}}"#.utf8)
        let initRespData = try #require(await transport.handleMessage(initReq))
        let initResp = try JSONDecoder().decode(MCPResponse.self, from: initRespData)
        #expect(initResp.error == nil)
        #expect(initResp.result?["serverInfo"]?["name"]?.stringValue == "specly")

        // Notification produces nil response
        let notifReq = Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
        let notifResp = await transport.handleMessage(notifReq)
        #expect(notifResp == nil)

        let listReq = Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)
        let listRespData = try #require(await transport.handleMessage(listReq))
        let listResp = try JSONDecoder().decode(MCPResponse.self, from: listRespData)
        let toolNames = listResp.result?["tools"]?.arrayValue?.compactMap { $0["name"]?.stringValue } ?? []
        #expect(toolNames == [
            "inspect_workspace",
            "list_endpoints",
            "get_endpoint",
            "send_request",
            "check_spec_drift",
            "run_collection",
        ])
    }

    @Test("send_request authenticates with secret store, validates OpenAPI mismatches, and never leaks secrets")
    func testSendRequestValidationAndSecretRedaction() async throws {
        let superSecretBearer = "sk_live_SUPER_SECRET_BEARER_999"
        let superSecretAdmin = "adm_secret_XYZ_777"

        let server = try await TestHTTPServer.start { req in
            // Echo back headers into body on purpose to verify scrubbing catches even reflected secrets!
            let echoedAuth = req.headers.first { $0.0.lowercased() == "authorization" }?.1 ?? ""
            let echoedAdmin = req.headers.first { $0.0.lowercased() == "x-admin-key" }?.1 ?? ""
            return TestHTTPServer.Reply(
                status: .ok,
                headers: [
                    ("Content-Type", "application/json"),
                    ("Set-Cookie", "sid=cookie_secret_42; HttpOnly; Path=/"),
                    ("X-Echo", "\(echoedAuth) \(echoedAdmin)"),
                ],
                body: """
                {"id":"sku_09","name":"Teapot","price":"29.00","debugEcho":"\(echoedAdmin)"}
                """
            )
        }

        let (root, _) = try makeTempCollection(port: server.port)
        defer { try? FileManager.default.removeItem(at: root) }

        let secrets = InMemorySecretStore([
            SecretKey(collection: "test-col-01", environment: "local", name: "apiToken"): superSecretBearer,
            SecretKey.identity(collection: "test-col-01", environment: "local", identity: "admin", name: "adminSecret"): superSecretAdmin,
        ])

        let engine = WorkspaceEngine(
            config: MCPServerConfig(defaultWorkspace: root.path),
            transport: NIOHTTPTransport(),
            secrets: secrets
        )
        let mcp = SpeclyMCPServer(engine: engine)
        let stdio = MCPStdioTransport(server: mcp)

        let callJSON = """
        {"jsonrpc":"2.0","id":10,"method":"tools/call","params":{"name":"send_request","arguments":{"endpoint":"catalog/get-featured","environment":"local","identity":"admin"}}}
        """
        let respBytes = try #require(await stdio.handleMessage(Data(callJSON.utf8)))
        await server.stop()
        let respString = String(decoding: respBytes, as: UTF8.self)

        // 1. Verify the wire request actually sent the real secrets to the backend
        #expect(server.captured.count == 1)
        let sentHeaders = server.captured[0].headers
        #expect(sentHeaders.contains { $0.0.lowercased() == "authorization" && $0.1 == "Bearer \(superSecretBearer)" })
        #expect(sentHeaders.contains { $0.0.lowercased() == "x-admin-key" && $0.1 == superSecretAdmin })

        // 2. Verify NO secret ever appears anywhere in the MCP JSON output
        #expect(!respString.contains(superSecretBearer))
        #expect(!respString.contains(superSecretAdmin))
        #expect(!respString.contains("cookie_secret_42"))

        // 3. Verify OpenAPI validation caught both mismatches (price type + missing inStock)
        let decoded = try JSONDecoder().decode(MCPResponse.self, from: respBytes)
        #expect(decoded.result?["isError"]?.boolValue == false)
        let structured = try #require(decoded.result?["structuredContent"])
        #expect(structured["status"]?.intValue == 200)
        #expect(structured["spec_validation"]?["matches_spec"]?.boolValue == false)
        #expect(structured["spec_validation"]?["finding_count"]?.intValue == 2)
        #expect(structured["bug_report_markdown"]?.stringValue?.contains("Spec Drift / Findings") == true)
    }

    @Test("ProductionWriteGuard blocks POST to production by default and allows GET")
    func testProductionWriteGuard() async throws {
        let server = try await TestHTTPServer.start { _ in
            TestHTTPServer.Reply(status: .created, body: #"{"id":"new_1"}"#)
        }
        let (root, _) = try makeTempCollection(port: server.port)
        defer { try? FileManager.default.removeItem(at: root) }

        let secrets = InMemorySecretStore([
            SecretKey(collection: "test-col-01", environment: "production", name: "apiToken"): "prod_tok_123",
        ])

        // Guard ON (default)
        let guardedEngine = WorkspaceEngine(
            config: MCPServerConfig(defaultWorkspace: root.path, allowProductionWrites: false),
            transport: NIOHTTPTransport(),
            secrets: secrets
        )
        let mcp = SpeclyMCPServer(engine: guardedEngine)
        let req = MCPRequest(
            id: .int(1),
            method: "tools/call",
            params: [
                "name": "send_request",
                "arguments": [
                    "endpoint": "catalog/create-item",
                    "environment": "production",
                ],
            ]
        )
        let resp = try #require(await mcp.handle(req))
        #expect(resp.result?["isError"]?.boolValue == true)
        let errText = resp.result?["content"]?.arrayValue?.first?["text"]?.stringValue ?? ""
        #expect(errText.contains("--allow-prod-writes"))
        #expect(server.captured.isEmpty)

        // Guard OFF (--allow-prod-writes)
        let allowedEngine = WorkspaceEngine(
            config: MCPServerConfig(defaultWorkspace: root.path, allowProductionWrites: true),
            transport: NIOHTTPTransport(),
            secrets: secrets
        )
        let allowedResult = try await allowedEngine.sendRequest(
            .init(endpoint: "catalog/create-item", environment: "production")
        )
        await server.stop()
        #expect(allowedResult["status"]?.intValue == 201)
        #expect(server.captured.count == 1)
    }

    @Test("check_spec_drift detects OpenAPI changes on disk and reports collection coverage")
    func testCheckSpecDrift() async throws {
        let (root, openAPIFile) = try makeTempCollection(port: 19999)
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = WorkspaceEngine(config: MCPServerConfig(defaultWorkspace: root.path))

        // First call loads spec (in_sync)
        let first = try await engine.checkSpecDrift(workspacePath: nil)
        #expect(first["status"]?.stringValue == "in_sync")
        #expect(first["collection_coverage"]?["matched_operations"]?.intValue == 4)

        // Mutate OpenAPI spec on disk: add /health endpoint
        var specText = try String(contentsOf: openAPIFile, encoding: .utf8)
        specText += """

          /health:
            get:
              operationId: healthCheck
              responses:
                "200":
                  description: OK
        """
        try Data(specText.utf8).write(to: openAPIFile)

        let second = try await engine.checkSpecDrift(workspacePath: nil)
        #expect(second["status"]?.stringValue == "changed")
        #expect(second["diff"]?["is_empty"]?.boolValue == false)
        let addedPaths = second["diff"]?["added"]?.arrayValue?.compactMap { $0["path"]?.stringValue } ?? []
        #expect(addedPaths.contains("/health"))
        let missingCount = second["collection_coverage"]?["spec_operations_missing_from_collection"]?.arrayValue?.count ?? 0
        #expect(missingCount == 1)
    }

    @Test("run_collection chains captures and QuickJS post-response scripts across requests")
    func testRunCollectionWithCapturesAndScripts() async throws {
        let server = try await TestHTTPServer.start { req in
            if req.uri == "/auth/login" {
                return TestHTTPServer.Reply(status: .ok, body: #"{"sessionToken":"sess_abc_123"}"#)
            }
            if req.uri == "/me" {
                let gotSession = req.headers.first { $0.0.lowercased() == "x-session" }?.1
                if gotSession == "sess_abc_123" {
                    return TestHTTPServer.Reply(status: .ok, body: #"{"user":"ada"}"#)
                }
                return TestHTTPServer.Reply(status: .unauthorized, body: #"{"error":"missing session"}"#)
            }
            return TestHTTPServer.Reply(status: .notFound, body: "{}")
        }

        let (root, _) = try makeTempCollection(port: server.port)
        defer { try? FileManager.default.removeItem(at: root) }

        let engine = WorkspaceEngine(
            config: MCPServerConfig(defaultWorkspace: root.path),
            transport: NIOHTTPTransport(),
            secrets: InMemorySecretStore()
        )
        let report = try await engine.runCollection(workspacePath: nil, folder: "auth", environment: "local")
        await server.stop()
        #expect(report["total"]?.intValue == 2)
        #expect(report["passed"]?.intValue == 2)
        #expect(report["failed"]?.intValue == 0)
        #expect(report["total_spec_findings"]?.intValue == 0)
    }

    @Test("CompositeSecretStore checks primary first then falls back to environment")
    func testCompositeSecretStore() throws {
        let keyA = SecretKey(collection: "col", environment: "local", name: "tokenA")
        let keyB = SecretKey(collection: "col", environment: "local", name: "tokenB")
        let primary = InMemorySecretStore([keyA: "from-keychain"])
        let fallback = EnvironmentSecretStore(environment: ["tokenA": "from-env", "tokenB": "only-in-env"])
        let store = CompositeSecretStore(primary: primary, fallback: fallback)

        #expect(try store.secret(for: keyA) == "from-keychain")
        #expect(try store.secret(for: keyB) == "only-in-env")
    }
}
