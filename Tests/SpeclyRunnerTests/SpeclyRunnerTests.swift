import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import NIOCore
import NIOHTTP1
import NIOPosix
import SpeclyCore
import SpeclyHTTP
import SpeclyOpenAPI
import SpeclyRunner
import Testing

@Suite("SpeclyRunner")
struct SpeclyRunnerTests {

    // MARK: - Helper: In-process SwiftNIO HTTP test server (fully async, CI-safe)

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

            init(
                status: HTTPResponseStatus = .ok,
                headers: [(String, String)] = [("Content-Type", "application/json")],
                body: String
            ) {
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

        /// Starts an in-process HTTP server asynchronously on `MultiThreadedEventLoopGroup.singleton`.
        /// Never calls `.wait()` or `syncShutdownGracefully()`.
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

    // MARK: - Helper: Sample OpenAPI spec

    private func makeOpenAPISpec(port: Int) throws -> ParsedSpec {
        let yaml = """
        openapi: "3.1.0"
        info:
          title: Runner Test API
          version: "1.0.0"
        servers:
          - url: "http://127.0.0.1:\(port)"
        paths:
          /items/{id}:
            get:
              operationId: getItem
              responses:
                "200":
                  description: OK
                  content:
                    application/json:
                      schema:
                        type: object
                        required: [id, price, inStock]
                        properties:
                          id: { type: string }
                          price: { type: number }
                          inStock: { type: boolean }
        """
        return try SpecParser.parse(Data(yaml.utf8))
    }

    // MARK: - 1. Sequential execution with captures chaining + cookie jar

    @Test("Sequential execution chains captures and cookies across requests")
    func testSequentialCapturesAndCookies() async throws {
        let server = try await TestHTTPServer.start { req in
            if req.uri == "/login" {
                return TestHTTPServer.Reply(
                    status: .ok,
                    headers: [
                        ("Content-Type", "application/json"),
                        ("Set-Cookie", "sid=cookie_val_99; Path=/; HttpOnly"),
                    ],
                    body: #"{"token":"tok_chained_42","userId":"u_7"}"#
                )
            }
            if req.uri == "/users/u_7" {
                let auth = req.headers.first { $0.0.lowercased() == "x-token" }?.1
                let cookie = req.headers.first { $0.0.lowercased() == "cookie" }?.1 ?? ""
                if auth == "tok_chained_42" && cookie.contains("sid=cookie_val_99") {
                    return TestHTTPServer.Reply(status: .ok, body: #"{"id":"u_7","name":"Ada"}"#)
                }
                return TestHTTPServer.Reply(status: .unauthorized, body: #"{"error":"unauthorized"}"#)
            }
            return TestHTTPServer.Reply(status: .notFound, body: "{}")
        }

        let env = Environment(
            name: "local",
            variables: [EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(server.port)")]
        )
        let login = Request(
            name: "login",
            method: "POST",
            url: "{{baseUrl}}/login",
            captures: [
                CaptureRule(name: "sessionToken", source: .body("$.token"), scope: .run, secret: true),
                CaptureRule(name: "userId", source: .body("$.userId"), scope: .run, secret: false),
            ]
        )
        let getUser = Request(
            name: "get-user",
            method: "GET",
            url: "{{baseUrl}}/users/{{userId}}",
            headers: [Parameter(name: "X-Token", value: "{{sessionToken}}")]
        )
        let collection = SpeclyCollection(
            id: "runner-seq-1",
            name: "Chain Suite",
            order: ["login.yaml", "get-user.yaml"],
            items: [.request(login), .request(getUser)],
            environments: [env]
        )

        let runner = CollectionRunner(transport: NIOHTTPTransport(), secrets: InMemorySecretStore())
        let handle = try await runner.startRun(
            collection: collection,
            options: CollectionRunOptions(target: .all, environment: "local")
        )

        var seenEvents: [CollectionRunEvent] = []
        for await event in handle.events {
            seenEvents.append(event)
        }
        let report = await handle.report()
        await server.stop()

        #expect(report.summary.totalRequests == 2)
        #expect(report.summary.passedRequests == 2)
        #expect(report.summary.failedRequests == 0)
        #expect(report.summary.allPassed == true)
        #expect(report.results.map(\.endpoint) == ["login", "get-user"])
        #expect(seenEvents.contains { if case .runStarted = $0 { return true }; return false })
        #expect(seenEvents.contains { if case .runFinished = $0 { return true }; return false })
    }

    // MARK: - 2. QuickJS pm.test pass/fail tracking

    @Test("QuickJS pm.test tracks passing and failing assertions")
    func testQuickJSScriptPassAndFail() async throws {
        let server = try await TestHTTPServer.start { req in
            if req.uri == "/ok" {
                return TestHTTPServer.Reply(status: .ok, body: #"{"ok":true,"count":3}"#)
            }
            return TestHTTPServer.Reply(status: .ok, body: #"{"ok":false,"count":0}"#)
        }

        let env = Environment(
            name: "local",
            variables: [EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(server.port)")]
        )
        let passReq = Request(
            name: "pass-req",
            method: "GET",
            url: "{{baseUrl}}/ok",
            scripts: [
                Script(listen: .test, enabled: true, exec: [
                    "pm.test('status is 200', function () { pm.response.to.have.status(200); });",
                    "pm.test('count is 3', function () { pm.expect(pm.response.json().count).to.eql(3); });",
                ])
            ]
        )
        let failReq = Request(
            name: "fail-req",
            method: "GET",
            url: "{{baseUrl}}/bad",
            scripts: [
                Script(listen: .test, enabled: true, exec: [
                    "pm.test('status is 200', function () { pm.response.to.have.status(200); });",
                    "pm.test('ok is true', function () { pm.expect(pm.response.json().ok).to.eql(true); });",
                ])
            ]
        )
        let collection = SpeclyCollection(
            id: "runner-js-1",
            name: "Script Suite",
            order: ["pass-req.yaml", "fail-req.yaml"],
            items: [.request(passReq), .request(failReq)],
            environments: [env]
        )

        let runner = CollectionRunner(transport: NIOHTTPTransport(), secrets: InMemorySecretStore())
        let report = try await runner.run(
            collection: collection,
            options: CollectionRunOptions(environment: "local", runScripts: true)
        )
        await server.stop()

        #expect(report.summary.passedRequests == 1)
        #expect(report.summary.failedRequests == 1)
        #expect(report.summary.scriptTestsTotal == 4)
        #expect(report.summary.scriptTestsPassed == 3)
        #expect(report.summary.scriptTestsFailed == 1)
        #expect(report.results[0].passed == true)
        #expect(report.results[1].passed == false)
        #expect(report.results[1].scripts?.tests.first(where: { $0.name == "ok is true" })?.passed == false)
    }

    // MARK: - 3. Automatic OpenAPI ResponseValidator mismatch detection

    @Test("OpenAPI ResponseValidator catches schema mismatches automatically")
    func testOpenAPIMismatchDetection() async throws {
        let server = try await TestHTTPServer.start { req in
            if req.uri == "/items/valid" {
                return TestHTTPServer.Reply(status: .ok, body: #"{"id":"valid","price":19.5,"inStock":true}"#)
            }
            // Drift: price is string instead of number, and inStock is missing
            return TestHTTPServer.Reply(status: .ok, body: #"{"id":"drifted","price":"19.50"}"#)
        }

        let spec = try makeOpenAPISpec(port: server.port)
        let env = Environment(
            name: "local",
            variables: [EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(server.port)")]
        )
        let validReq = Request(name: "valid-item", method: "GET", url: "{{baseUrl}}/items/valid")
        let driftReq = Request(name: "drift-item", method: "GET", url: "{{baseUrl}}/items/drifted")
        let collection = SpeclyCollection(
            id: "runner-oas-1",
            name: "Spec Suite",
            order: ["valid-item.yaml", "drift-item.yaml"],
            items: [.request(validReq), .request(driftReq)],
            environments: [env]
        )

        let runner = CollectionRunner(transport: NIOHTTPTransport(), secrets: InMemorySecretStore())
        let report = try await runner.run(
            collection: collection,
            parsedSpec: spec,
            baseURLs: ["http://127.0.0.1:\(server.port)"],
            options: CollectionRunOptions(environment: "local", validateSpec: true)
        )
        await server.stop()

        #expect(report.summary.passedRequests == 1)
        #expect(report.summary.failedRequests == 1)
        #expect(report.summary.specMismatchedRequests == 1)
        #expect(report.summary.totalSpecFindings == 2)
        #expect(report.results[0].specValidation?.matchesSpec == true)
        #expect(report.results[1].specValidation?.matchesSpec == false)
        #expect(report.results[1].specValidation?.findings.count == 2)
    }

    // MARK: - 4. Data-driven CSV and JSON multi-iteration runs

    @Test("Data-driven CSV and JSON files inject per-iteration variables")
    func testDataDrivenCSVAndJSON() async throws {
        let server = try await TestHTTPServer.start { req in
            let role = req.headers.first { $0.0.lowercased() == "x-role" }?.1 ?? ""
            return TestHTTPServer.Reply(status: .ok, body: #"{"uri":"\#(req.uri)","role":"\#(role)"}"#)
        }

        let env = Environment(
            name: "local",
            variables: [EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(server.port)")]
        )
        let req = Request(
            name: "fetch-user",
            method: "GET",
            url: "{{baseUrl}}/users/{{userId}}",
            headers: [Parameter(name: "X-Role", value: "{{role}}")],
            scripts: [
                Script(listen: .test, enabled: true, exec: [
                    "pm.test('echoed role matches', function () { pm.expect(pm.response.json().role).to.eql(pm.variables.get('role')); });"
                ])
            ]
        )
        let collection = SpeclyCollection(
            id: "runner-data-1",
            name: "Data Suite",
            items: [.request(req)],
            environments: [env]
        )

        // CSV with quoted comma field
        let csvText = """
        userId,role
        101,"admin,lead"
        102,viewer
        103,editor
        """
        let csvRows = try RunnerDataLoader.parseCSV(csvText)
        #expect(csvRows.count == 3)
        #expect(csvRows[0]["role"] == "admin,lead")

        let runner = CollectionRunner(transport: NIOHTTPTransport(), secrets: InMemorySecretStore())
        let csvReport = try await runner.run(
            collection: collection,
            options: CollectionRunOptions(environment: "local", dataRows: csvRows)
        )
        #expect(csvReport.summary.totalIterations == 3)
        #expect(csvReport.summary.completedIterations == 3)
        #expect(csvReport.summary.passedRequests == 3)
        #expect(csvReport.results.map(\.iteration) == [1, 2, 3])

        // JSON array with mixed types (int + string)
        let jsonText = #"[{"userId":201,"role":"ops"},{"userId":202,"role":"qa"}]"#
        let jsonRows = try RunnerDataLoader.parseJSON(Data(jsonText.utf8))
        #expect(jsonRows.count == 2)
        #expect(jsonRows[0]["userId"] == "201")

        let jsonReport = try await runner.run(
            collection: collection,
            options: CollectionRunOptions(environment: "local", dataRows: jsonRows)
        )
        await server.stop()

        #expect(jsonReport.summary.totalIterations == 2)
        #expect(jsonReport.summary.passedRequests == 2)
        let capturedURIs = server.captured.map(\.uri)
        #expect(capturedURIs == ["/users/101", "/users/102", "/users/103", "/users/201", "/users/202"])
    }

    // MARK: - 5. stopOnFailure and live cancellation

    @Test("stopOnFailure halts immediately after first failing request")
    func testStopOnFailure() async throws {
        let server = try await TestHTTPServer.start { req in
            if req.uri == "/step1" {
                return TestHTTPServer.Reply(status: .internalServerError, body: #"{"error":"boom"}"#)
            }
            return TestHTTPServer.Reply(status: .ok, body: #"{"ok":true}"#)
        }

        let env = Environment(
            name: "local",
            variables: [EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(server.port)")]
        )
        let collection = SpeclyCollection(
            id: "runner-stop-1",
            name: "Stop Suite",
            order: ["step1.yaml", "step2.yaml", "step3.yaml"],
            items: [
                .request(Request(name: "step1", method: "GET", url: "{{baseUrl}}/step1")),
                .request(Request(name: "step2", method: "GET", url: "{{baseUrl}}/step2")),
                .request(Request(name: "step3", method: "GET", url: "{{baseUrl}}/step3")),
            ],
            environments: [env]
        )

        let runner = CollectionRunner(transport: NIOHTTPTransport(), secrets: InMemorySecretStore())
        let report = try await runner.run(
            collection: collection,
            options: CollectionRunOptions(environment: "local", stopOnFailure: true)
        )
        await server.stop()

        #expect(report.summary.stoppedEarly == true)
        #expect(report.summary.totalRequests == 1)
        #expect(report.summary.failedRequests == 1)
        #expect(server.captured.count == 1)
    }

    @Test("Mid-run cancellation emits runCancelled and stops remaining requests")
    func testLiveCancellation() async throws {
        let server = try await TestHTTPServer.start { _ in
            TestHTTPServer.Reply(status: .ok, body: #"{"ok":true}"#)
        }

        let env = Environment(
            name: "local",
            variables: [EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(server.port)")]
        )
        let requests: [CollectionItem] = (1...10).map { i in
            .request(Request(name: "req-\(i)", method: "GET", url: "{{baseUrl}}/r/\(i)"))
        }
        let collection = SpeclyCollection(
            id: "runner-cancel-1",
            name: "Cancel Suite",
            order: (1...10).map { "req-\($0).yaml" },
            items: requests,
            environments: [env]
        )

        let runner = CollectionRunner(transport: NIOHTTPTransport(), secrets: InMemorySecretStore())
        let handle = try await runner.startRun(
            collection: collection,
            options: CollectionRunOptions(environment: "local", delayMs: 250)
        )

        var sawCancelled = false
        for await event in handle.events {
            if case .requestCompleted = event {
                handle.cancel()
            }
            if case .runCancelled = event {
                sawCancelled = true
            }
        }

        let report = await handle.report()
        await server.stop()

        #expect(sawCancelled == true)
        #expect(report.summary.cancelled == true)
        #expect(report.summary.allPassed == false)
        #expect(report.summary.totalRequests < 10)
    }

    // MARK: - 6. Secret redaction across report, JSON, Markdown, and JUnit XML

    @Test("Secrets are never leaked in report, JSON, Markdown, or JUnit XML")
    func testSecretRedactionEverywhere() async throws {
        let bearerSecret = "sk_live_RUNNER_BEARER_SECRET_999"
        let adminSecret = "adm_RUNNER_SECRET_777"
        let querySecret = "qsec_RUNNER_QUERY_555"

        let server = try await TestHTTPServer.start { req in
            let auth = req.headers.first { $0.0.lowercased() == "authorization" }?.1 ?? ""
            let adm = req.headers.first { $0.0.lowercased() == "x-admin-key" }?.1 ?? ""
            return TestHTTPServer.Reply(
                status: .badRequest,
                headers: [
                    ("Content-Type", "application/json"),
                    ("Set-Cookie", "sid=cookie_secret_runner_42; HttpOnly; Path=/"),
                    ("X-Debug-Echo", "\(auth) \(adm)"),
                ],
                body: #"{"error":"bad request","echoAuth":"\#(auth)","echoAdmin":"\#(adm)","echoQuery":"\#(querySecret)"}"#
            )
        }

        let env = Environment(
            name: "local",
            variables: [
                EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(server.port)"),
                EnvironmentVariable(name: "apiToken", value: nil, secret: true),
            ],
            identities: [
                Identity(name: "admin", variables: [
                    EnvironmentVariable(name: "adminKey", value: nil, secret: true),
                ])
            ],
            defaultIdentity: "admin"
        )
        let req = Request(
            name: "secret-echo",
            method: "GET",
            url: "{{baseUrl}}/echo?api_key=\(querySecret)",
            headers: [Parameter(name: "X-Admin-Key", value: "{{adminKey}}")],
            auth: .bearer(token: "{{apiToken}}"),
            scripts: [
                Script(listen: .test, enabled: true, exec: [
                    "console.log('body=' + pm.response.text());",
                    "pm.test('must fail with body', function () { pm.expect(pm.response.text()).to.eql('clean'); });",
                ])
            ]
        )
        let collection = SpeclyCollection(
            id: "runner-sec-1",
            name: "Redaction Suite",
            items: [.request(req)],
            environments: [env]
        )

        let secrets = InMemorySecretStore([
            SecretKey(collection: "runner-sec-1", environment: "local", name: "apiToken"): bearerSecret,
            SecretKey.identity(collection: "runner-sec-1", environment: "local", identity: "admin", name: "adminKey"): adminSecret,
        ])

        let runner = CollectionRunner(transport: NIOHTTPTransport(), secrets: secrets)
        let report = try await runner.run(
            collection: collection,
            options: CollectionRunOptions(environment: "local", identity: "admin")
        )
        await server.stop()

        let jsonOut = try report.jsonString(prettyPrinted: true)
        let mdOut = report.markdown()
        let xmlOut = report.junitXML()

        for output in [jsonOut, mdOut, xmlOut] {
            #expect(!output.contains(bearerSecret))
            #expect(!output.contains(adminSecret))
            #expect(!output.contains("cookie_secret_runner_42"))
        }
        // Query secret must be redacted from URL
        #expect(!report.results[0].url.contains(querySecret))
        #expect(report.results[0].url.contains("api_key=<redacted>"))
    }

    // MARK: - 7. ProductionWriteGuard blocks production writes by default

    @Test("ProductionWriteGuard blocks POST to production unless allowProductionWrites is true")
    func testProductionWriteGuardInRunner() async throws {
        let server = try await TestHTTPServer.start { _ in
            TestHTTPServer.Reply(status: .created, body: #"{"created":true}"#)
        }

        let prodEnv = Environment(
            name: "production",
            variables: [EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(server.port)")]
        )
        let postReq = Request(name: "create-order", method: "POST", url: "{{baseUrl}}/orders")
        let getReq = Request(name: "list-orders", method: "GET", url: "{{baseUrl}}/orders")
        let collection = SpeclyCollection(
            id: "runner-prod-1",
            name: "Prod Guard Suite",
            order: ["list-orders.yaml", "create-order.yaml"],
            items: [.request(getReq), .request(postReq)],
            environments: [prodEnv]
        )

        let runner = CollectionRunner(transport: NIOHTTPTransport(), secrets: InMemorySecretStore())

        // Guard ON (default): GET succeeds, POST is blocked before hitting the server
        let guardedReport = try await runner.run(
            collection: collection,
            options: CollectionRunOptions(environment: "production", allowProductionWrites: false)
        )
        #expect(guardedReport.summary.passedRequests == 1)
        #expect(guardedReport.summary.failedRequests == 1)
        #expect(guardedReport.results[1].error?.contains("--allow-prod-writes") == true)
        #expect(server.captured.count == 1)
        #expect(server.captured[0].method == "GET")

        // Guard OFF: both GET and POST succeed
        let allowedReport = try await runner.run(
            collection: collection,
            options: CollectionRunOptions(environment: "production", allowProductionWrites: true)
        )
        await server.stop()
        #expect(allowedReport.summary.passedRequests == 2)
        #expect(allowedReport.summary.failedRequests == 0)
        #expect(server.captured.count == 3)
    }

    // MARK: - 8. JUnit XML well-formed output + Markdown format check

    @Test("JUnit XML output is well-formed XML and encodes failures cleanly")
    func testJUnitXMLWellFormed() async throws {
        let server = try await TestHTTPServer.start { req in
            if req.uri == "/pass" {
                return TestHTTPServer.Reply(status: .ok, body: #"{"ok":true}"#)
            }
            return TestHTTPServer.Reply(status: .notFound, body: #"{"error":"not found <id & tag>"}"#)
        }

        let env = Environment(
            name: "local",
            variables: [EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(server.port)")]
        )
        let collection = SpeclyCollection(
            id: "runner-junit-1",
            name: "JUnit & CI <Suite>",
            order: ["pass.yaml", "fail.yaml"],
            items: [
                .request(Request(name: "pass", method: "GET", url: "{{baseUrl}}/pass")),
                .request(Request(name: "fail", method: "GET", url: "{{baseUrl}}/missing")),
            ],
            environments: [env]
        )

        let runner = CollectionRunner(transport: NIOHTTPTransport(), secrets: InMemorySecretStore())
        let report = try await runner.run(
            collection: collection,
            options: CollectionRunOptions(environment: "local")
        )
        await server.stop()

        let xml = report.junitXML()
        let parser = XMLParser(data: Data(xml.utf8))
        #expect(parser.parse() == true)
        #expect(parser.parserError == nil)
        #expect(xml.contains("<testsuites"))
        #expect(xml.contains("<testsuite"))
        #expect(xml.contains("<testcase"))
        #expect(xml.contains("<failure"))
        #expect(xml.contains("JUnit &amp; CI &lt;Suite&gt;"))
        #expect(!xml.contains("—"))

        let md = report.markdown()
        #expect(md.contains("## Specly Collection Run: JUnit & CI <Suite> (FAILED)"))
        #expect(md.contains("PASS"))
        #expect(md.contains("FAIL"))
        #expect(!md.contains("—"))
    }

    @Test("Folder and explicit ordered request targets execute only matching requests in exact order")
    func testFolderAndExplicitRequestTargets() async throws {
        let server = try await TestHTTPServer.start { req in
            TestHTTPServer.Reply(status: .ok, body: #"{"uri":"\#(req.uri)"}"#)
        }

        let env = Environment(
            name: "local",
            variables: [EnvironmentVariable(name: "baseUrl", value: "http://127.0.0.1:\(server.port)")]
        )
        let collection = SpeclyCollection(
            id: "runner-target-1",
            name: "Target Suite",
            items: [
                .folder(Folder(
                    name: "alpha",
                    order: ["a1.yaml", "a2.yaml"],
                    items: [
                        .request(Request(name: "a1", method: "GET", url: "{{baseUrl}}/a1")),
                        .request(Request(name: "a2", method: "GET", url: "{{baseUrl}}/a2")),
                    ]
                )),
                .folder(Folder(
                    name: "beta",
                    items: [
                        .request(Request(name: "b1", method: "GET", url: "{{baseUrl}}/b1")),
                    ]
                )),
            ],
            environments: [env]
        )

        let runner = CollectionRunner(transport: NIOHTTPTransport(), secrets: InMemorySecretStore())

        // Folder target
        let folderReport = try await runner.run(
            collection: collection,
            options: CollectionRunOptions(target: .folder("alpha"), environment: "local")
        )
        #expect(folderReport.results.map(\.endpoint) == ["alpha/a1", "alpha/a2"])

        // Explicit ordered list (reverse order!)
        let explicitReport = try await runner.run(
            collection: collection,
            options: CollectionRunOptions(target: .requests(["beta/b1", "alpha/a2"]), environment: "local")
        )
        await server.stop()
        #expect(explicitReport.results.map(\.endpoint) == ["beta/b1", "alpha/a2"])
    }
}
