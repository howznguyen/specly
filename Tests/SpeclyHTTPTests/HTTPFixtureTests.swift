import Testing
import Foundation
import Yams
import SpeclyTestSupport
import SpeclyCore
@testable import SpeclyHTTP

// Runs fixtures/http/*.yaml against an in-process server, and fixtures/http/cookies/*.yaml against the jar.
// Expected values live in the fixtures; see fixtures/http/README.md for the schema.

struct OptionsSpec: Decodable {
    var timeoutMs: Int?
    var connectTimeoutMs: Int?
    var followRedirects: Bool?
    var maxRedirects: Int?
    var allowInsecureTLS: Bool?
    var http: String?
    var decompress: Bool?
    var addDefaultHeaders: Bool?
    var userAgent: String?
    var multipartBoundary: String?
    var reuseConnections: Bool?
    /// Runs as this identity: its own cookie jar and its own connections.
    var identity: String?
    /// Pool settings (case-level `options` only).
    var idleTimeoutMs: Int?
    var maxIdlePerKey: Int?
    var maxConnectionsPerKey: Int?
    var sentBodyCaptureLimit: Int?

    func apply(to o: inout TransportOptions) {
        if let v = sentBodyCaptureLimit { o.sentBodyCaptureLimit = v }
        if let v = reuseConnections { o.reuseConnections = v }
        if let v = identity { o.identity = v }
        if let v = timeoutMs { o.timeout = .milliseconds(v) }
        if let v = connectTimeoutMs { o.connectTimeout = .milliseconds(v) }
        if let v = followRedirects { o.followRedirects = v }
        if let v = maxRedirects { o.maxRedirects = v }
        if let v = allowInsecureTLS { o.allowInsecureTLS = v }
        if let v = http, let p = HTTPVersionPreference(rawValue: v) { o.httpVersion = p }
        if let v = decompress { o.decompress = v }
        if let v = addDefaultHeaders { o.addDefaultHeaders = v }
        if let v = userAgent { o.userAgent = v }
        if let v = multipartBoundary { o.multipartBoundary = v }
    }
}

struct RedirectSpec: Decodable, Equatable {
    var status: Int
    var url: String
}

struct HeaderIssueSpec: Decodable, Equatable {
    var row: Int?
    var kind: String
    var character: String?
}

/// The upload progress events of one send.
struct ProgressSpec: Decodable {
    /// Every event's total.
    var total: Int64?
    /// The first and last `sent`.
    var first: Int64?
    var last: Int64?
    /// Bounds on how many events there were.
    var minEvents: Int?
    var maxEvents: Int?
    /// No progress events at all.
    var none: Bool?
    /// How many times progress started at 0 (once per hop or attempt).
    var restarts: Int?
}

struct ExpectSpec: Decodable {
    var error: String?
    /// With `error`: the error's `path`.
    var errorPath: String?
    /// With `error: invalidHeader`: the header issue (row is the header's index in the request).
    var headerIssue: HeaderIssueSpec?
    /// Body bytes the client sent (``SentRequest/bodySize``) and how many it recorded (``SentRequest/body``).
    var sentBodySize: Int64?
    var sentBodyRecorded: Int?
    /// What the server received: body length and lower-case hex SHA-256.
    var serverBodySize: Int?
    var serverBodySha256: String?
    var uploadProgress: ProgressSpec?
    /// With a cancelled send: the last progress event's `sent` is below this.
    var progressStoppedBelow: Int64?
    /// The client stopped sending the body (the server answered early): the server never saw the request end, so
    /// the server-side head and body checks are skipped.
    var bodyCutShort: Bool?
    var maxElapsedMs: Int?
    var sentHead: [String]?
    var sentHeaders: [HeaderSpec]?
    var sentBody: String?
    var sentBodyBase64: String?
    var url: String?
    var status: Int?
    var reason: String?
    var httpVersion: String?
    /// `none` means no ALPN (plain HTTP).
    var alpn: String?
    /// The IP the response came from (`remoteAddress` without the port), e.g. `127.0.0.1` or `::1`.
    var remoteIP: String?
    var headers: [HeaderSpec]?
    var body: String?
    var bodyBase64: String?
    /// `none` means the body was not decoded.
    var decodedContentEncoding: String?
    var wireBodySize: Int?
    var redirects: [RedirectSpec]?
    /// Phase marks that must be present: dnsResolved, connected, tlsHandshakeDone, requestSent, firstByte, completed.
    var timings: [String]?
    /// The server's think time: `firstByte - requestSent` must be at least this.
    var minWaitMs: Double?
    /// The (final hop of the) exchange ran on a pooled connection.
    var reused: Bool?
    /// Connections the server has accepted so far, after this step.
    var serverConnections: Int?
    /// Idle HTTP/1.1 connections in the pool after this step.
    var poolIdle: Int?
    /// Shared HTTP/2 connections in the pool after this step.
    var poolHTTP2: Int?
    /// With `concurrent`: how many of the sends ran on a pooled connection.
    var reusedCount: Int?
    /// With `concurrent`: how many of the successful sends had to wait for a connection (have a `dequeued` mark).
    var dequeuedCount: Int?
    /// The longest queue wait among the successful sends is at least this.
    var minQueueMs: Double?
    /// Sends still waiting in the pool after this step.
    var poolWaiting: Int?
    /// Request targets in the order the server received them during this step.
    var serverOrder: [String]?
}

struct StepSpec: Decodable {
    var request: ResolvedRequest
    var options: OptionsSpec?
    var cancelAfterMs: Int?
    /// Wait this long before sending (for idle timeouts and server-side closes).
    var sleepBeforeMs: Int?
    /// Close every pooled connection before sending.
    var closeAllBefore: Bool?
    /// Send this many copies at once; each result is checked against `expect`. `{{index}}` in the URL is
    /// replaced by the copy's number (0, 1, ...).
    var concurrent: Int?
    /// Start copy i after i * staggerMs, so they reach the pool in order.
    var staggerMs: Int?
    /// With `cancelAfterMs`: cancel only these copies; they must fail with `cancelled`, the others follow `expect`.
    var cancelIndices: [Int]?
    /// Per-copy request timeout in ms (overrides `options.timeoutMs` for that copy).
    var copyTimeoutsMs: [Int]?
    /// Per-copy expectations ("0", "1", ...) replacing `expect` for those copies.
    var expectByIndex: [String: ExpectSpec]?
    var expect: ExpectSpec
}

struct HTTPCaseSpec: Decodable {
    var description: String?
    /// Environment the case needs; `dualStackLocalhost`: `localhost` resolves to both 127.0.0.1 and ::1 here.
    /// A case whose need is not met is skipped (and says so), not failed.
    var requires: [String]?
    var server: ServerSpec
    var options: OptionsSpec?
    /// Files made in a temp dir before the case and deleted after it: `{{generated}}/<name>`. Byte i is `i % 251`.
    var generateFiles: [GeneratedFile]?
    var steps: [StepSpec]
}

struct GeneratedFile: Decodable {
    var name: String
    var size: Int

    /// Writes the file in 1 MiB chunks (never the whole file in memory).
    func write(in dir: URL) throws {
        let url = dir.appendingPathComponent(name)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        let block = 1 << 20
        // The pattern repeats every 251 bytes: one long run, sliced at the right phase for each block.
        let run = Data((0..<(block + 251)).map { UInt8($0 % 251) })
        var offset = 0
        while offset < size {
            let n = min(block, size - offset)
            let phase = offset % 251
            handle.write(run.subdata(in: phase..<(phase + n)))
            offset += n
        }
    }
}

/// Collects one send's upload progress events.
final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [UploadProgress] = []
    func add(_ p: UploadProgress) { lock.withLock { items.append(p) } }
    var events: [UploadProgress] { lock.withLock { items } }
}

@Suite("http: wire cases", .serialized)
struct HTTPWireCases {
    static var files: [String] {
        ((try? Fixtures.files(in: "http", ext: "yaml")) ?? []).map(\.lastPathComponent)
    }

    @Test(arguments: files)
    func runCase(_ file: String) async throws {
        let text = String(decoding: try Fixtures.data("http/\(file)"), as: UTF8.self)
        // Start the server first (it needs only tls/http2), then substitute its address into the case.
        let bootstrap = try YAMLDecoder().decode(HTTPCaseSpec.self, from: text)
        if bootstrap.requires?.contains("dualStackLocalhost") == true {
            let ips = Set(((try? AddressResolution.resolveAll(host: "localhost", port: 80)) ?? []).compactMap(\.ipAddress))
            guard ips.contains("127.0.0.1"), ips.contains("::1") else {
                print("\(file): skipped, localhost resolves to \(ips.sorted()) here (needs 127.0.0.1 and ::1)")
                return
            }
        }
        let server: TestServer
        do {
            server = try await TestServer.start(bootstrap.server)
        } catch where bootstrap.requires?.contains("dualStackLocalhost") == true {
            print("\(file): skipped, cannot listen on \(bootstrap.server.bind ?? "127.0.0.1") here: \(error)")
            return
        }
        defer { Task { await server.stop() } }
        let scheme = server.useTLS ? "https" : "http"
        let authority = "127.0.0.1:\(server.port)"
        let generatedDir = FileManager.default.temporaryDirectory.appendingPathComponent("specly-http-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: generatedDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: generatedDir) }
        for f in bootstrap.generateFiles ?? [] { try f.write(in: generatedDir) }
        let substituted = text
            .replacingOccurrences(of: "{{generated}}", with: generatedDir.path)
            .replacingOccurrences(of: "{{server}}", with: "\(scheme)://\(authority)")
            .replacingOccurrences(of: "{{authority}}", with: authority)
            .replacingOccurrences(of: "{{port}}", with: String(server.port))
        let spec = try YAMLDecoder().decode(HTTPCaseSpec.self, from: substituted)
        server.routes = spec.server.routes ?? []

        // A pool per case, so cases never share connections.
        var poolConfig = ConnectionPool.Configuration()
        if let v = spec.options?.idleTimeoutMs { poolConfig.idleTimeout = .milliseconds(v) }
        if let v = spec.options?.maxIdlePerKey { poolConfig.maxIdlePerKey = v }
        if let v = spec.options?.maxConnectionsPerKey { poolConfig.maxConnectionsPerKey = v }
        let pool = ConnectionPool(configuration: poolConfig)
        defer { pool.closeAll() }
        let jars = CookieJars()
        let transport = NIOHTTPTransport(pool: pool)
        for (index, step) in spec.steps.enumerated() {
            let label = "\(file) step \(index + 1)"
            var options = TransportOptions(timeout: .seconds(5), userAgent: "specly-fixtures", fileRoot: Fixtures.url("http/files"))
            spec.options?.apply(to: &options)
            step.options?.apply(to: &options)
            options.cookieJar = jars.jar(for: options.identity ?? "default")
            if step.closeAllBefore == true { transport.closeAllConnections() }
            if let ms = step.sleepBeforeMs { try await Task.sleep(for: .milliseconds(ms)) }
            let receivedBefore = server.received.count
            let started = Date()
            let stagger = step.staggerMs ?? 0
            let logs = (0..<(step.concurrent ?? 1)).map { _ in ProgressLog() }
            var tasks: [Task<ResponseRecord, Error>] = []
            for i in 0..<(step.concurrent ?? 1) {
                if i > 0, stagger > 0 {
                    try await Task.sleep(for: .milliseconds(stagger), tolerance: .zero)
                }
                var request = step.request
                request.url = request.url.replacingOccurrences(of: "{{index}}", with: String(i))
                let copy = request
                var sendOptions = options
                if let t = step.copyTimeoutsMs, i < t.count { sendOptions.timeout = .milliseconds(t[i]) }
                let log = logs[i]
                tasks.append(Task { [sendOptions] in
                    return try await transport.send(copy, options: sendOptions) { event in
                        if case .uploadProgress(let p) = event { log.add(p) }
                    }
                })
            }
            let cancelSet = Set(step.cancelIndices ?? Array(tasks.indices))
            if let cancelAfter = step.cancelAfterMs {
                let elapsedSoFar = Int(Date().timeIntervalSince(started) * 1000)
                let remaining = max(0, cancelAfter - elapsedSoFar)
                if remaining > 0 {
                    try await Task.sleep(for: .milliseconds(remaining), tolerance: .zero)
                }
                for (i, t) in tasks.enumerated() where cancelSet.contains(i) { t.cancel() }
            }
            var results: [(Int, Result<ResponseRecord, Error>)] = []
            for (i, t) in tasks.enumerated() {
                let result = await t.result
                if let below = step.expect.progressStoppedBelow {
                    let last = logs[i].events.last?.sent ?? 0
                    #expect(last < below, "\(label): copy \(i) progress went on to \(last)")
                }
                if step.cancelIndices != nil && cancelSet.contains(i) {
                    if case .failure(let e) = result {
                        #expect((e as? TransportError)?.code == .cancelled, "\(label): copy \(i) got \(e)")
                    } else {
                        Issue.record("\(label): copy \(i) should have been cancelled")
                    }
                    continue
                }
                results.append((i, result))
            }
            let elapsedMs = Date().timeIntervalSince(started) * 1000
            if let max = step.expect.maxElapsedMs { #expect(elapsedMs < Double(max), "\(label): took \(Int(elapsedMs)) ms") }

            var records: [ResponseRecord] = []
            for (i, result) in results {
                let expect = step.expectByIndex?[String(i)] ?? step.expect
                switch result {
                case .failure(let error):
                    guard let code = expect.error else {
                        Issue.record("\(label): unexpected error \(error)")
                        continue
                    }
                    #expect((error as? TransportError)?.code.rawValue == code, "\(label): copy \(i) got \(error)")
                    if let path = expect.errorPath { #expect((error as? TransportError)?.path == path, "\(label): error path") }
                    if let h = expect.headerIssue {
                        let got = (error as? TransportError)?.headerIssue
                        #expect(got.map { HeaderIssueSpec(row: $0.row, kind: $0.kind.rawValue, character: $0.character) } == h,
                                "\(label): header issue \(String(describing: got))")
                    }
                    if let p = expect.uploadProgress { checkProgress(logs[i].events, p, label: label) }
                case .success(let record):
                    if let code = expect.error {
                        Issue.record("\(label): copy \(i) expected error \(code), got status \(record.status)")
                        continue
                    }
                    check(record, expect, label: label, single: tasks.count == 1 || step.expectByIndex?[String(i)] != nil)
                    if let p = expect.uploadProgress { checkProgress(logs[i].events, p, label: label) }
                    records.append(record)
                }
            }
            if let n = step.expect.reusedCount { #expect(records.filter(\.reused).count == n, "\(label): reused count") }
            if let n = step.expect.dequeuedCount {
                #expect(records.filter { $0.timings.dequeued != nil }.count == n, "\(label): sends that waited for a connection")
            }
            if let min = step.expect.minQueueMs {
                let longest = records.compactMap(\.timings.queue).max() ?? -1
                #expect(longest >= min, "\(label): longest queue wait \(longest) ms, expected at least \(min) ms")
            }
            if let order = step.expect.serverOrder {
                #expect(server.received.dropFirst(receivedBefore).map(\.uri) == order, "\(label): server order")
            }
            // What the server read must be exactly what the client says it wrote, hop by hop (any order when concurrent).
            let hops = records.flatMap { $0.redirects.map(\.sent) + [$0.sent] }
            if step.expect.bodyCutShort == true {
                #expect(records.allSatisfy { $0.sent.bodySize < ($0.sent.headers.first { $0.name == "Content-Length" }
                    .flatMap { Int64($0.value) } ?? 0) }, "\(label): the body should have been cut short")
            } else if !hops.isEmpty, hops.allSatisfy({ $0.head != nil }) {
                let serverHeads = server.received.dropFirst(receivedBefore).compactMap(\.rawHead)
                #expect(serverHeads.sorted() == hops.compactMap(\.head).sorted(), "\(label): server-side head differs from the recorded one")
            }
            if step.expect.bodyCutShort != true, tasks.count == 1, records.count == 1, server.received.count > receivedBefore,
               let got = server.received.last {
                let sent = records[0].sent
                #expect(Int64(got.bodySize) == sent.bodySize, "\(label): server got \(got.bodySize) body bytes, client sent \(sent.bodySize)")
                if !sent.bodyTruncated && got.bodySize <= BodyDigest.keepLimit {
                    #expect(got.body == sent.body, "\(label): server-side body differs")
                }
            }
            if let n = step.expect.serverBodySize { #expect(server.received.last?.bodySize == n, "\(label): server body size") }
            if let h = step.expect.serverBodySha256 { #expect(server.received.last?.bodySHA256 == h, "\(label): server body sha256") }
            // Let the pool see closes and check-ins that happen right after the response.
            if step.expect.serverConnections != nil || step.expect.poolIdle != nil || step.expect.poolHTTP2 != nil
                || step.expect.poolWaiting != nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            if let n = step.expect.serverConnections { #expect(server.connectionCount == n, "\(label): server connections") }
            if let n = step.expect.poolIdle { #expect(pool.idleHTTP1Count == n, "\(label): idle pooled connections") }
            if let n = step.expect.poolHTTP2 { #expect(pool.http2Count == n, "\(label): pooled HTTP/2 connections") }
            if let n = step.expect.poolWaiting { #expect(pool.waitingCount == n, "\(label): sends still waiting") }
        }
    }

    func checkProgress(_ events: [UploadProgress], _ p: ProgressSpec, label: String) {
        if p.none == true {
            #expect(events.isEmpty, "\(label): expected no upload progress, got \(events.count) events")
            return
        }
        if let t = p.total { #expect(events.allSatisfy { $0.total == t }, "\(label): progress totals") }
        if let f = p.first { #expect(events.first?.sent == f, "\(label): first progress \(String(describing: events.first))") }
        if let l = p.last { #expect(events.last?.sent == l, "\(label): last progress \(String(describing: events.last))") }
        if let n = p.minEvents { #expect(events.count >= n, "\(label): \(events.count) progress events, expected at least \(n)") }
        if let n = p.maxEvents { #expect(events.count <= n, "\(label): \(events.count) progress events, expected at most \(n)") }
        // Increasing within a hop; a new hop starts again at 0.
        for (a, b) in zip(events, events.dropFirst()) where b.sent != 0 {
            #expect(a.sent < b.sent, "\(label): progress went from \(a.sent) to \(b.sent)")
        }
        if let n = p.restarts { #expect(events.filter { $0.sent == 0 }.count == n, "\(label): progress restarts") }
        else { #expect(events.filter { $0.sent == 0 }.count <= 1, "\(label): progress restarted") }
    }

    func check(_ r: ResponseRecord, _ e: ExpectSpec, label: String, single: Bool = true) {
        if let n = e.sentBodySize { #expect(r.sent.bodySize == n, "\(label): sent body size \(r.sent.bodySize)") }
        if let n = e.sentBodyRecorded { #expect(r.sent.body.count == n, "\(label): recorded body bytes \(r.sent.body.count)") }
        if let v = e.reused, single { #expect(r.reused == v, "\(label): reused") }
        if r.reused {
            #expect(r.timings.dnsResolved == nil && r.timings.connected == nil && r.timings.tlsHandshakeDone == nil,
                    "\(label): a reused hop has no connect marks")
        }
        if let lines = e.sentHead {
            #expect(r.sent.head == lines.joined(separator: "\r\n") + "\r\n\r\n", "\(label): sent head")
        }
        if let h = e.sentHeaders { #expect(r.sent.headers.map { HeaderSpec(name: $0.name, value: $0.value) } == h, "\(label): sent headers") }
        if let b = e.sentBody { #expect(String(decoding: r.sent.body, as: UTF8.self) == b, "\(label): sent body") }
        if let b = e.sentBodyBase64 { #expect(r.sent.body == Data(base64Encoded: b), "\(label): sent body") }
        if let u = e.url { #expect(r.sent.url == u, "\(label): final url") }
        if let s = e.status { #expect(r.status == s, "\(label): status") }
        if let s = e.reason { #expect(r.reason == s, "\(label): reason") }
        if let v = e.httpVersion { #expect(r.httpVersion == v, "\(label): version") }
        if let a = e.alpn { #expect((r.alpn ?? "none") == a, "\(label): alpn") }
        if let ip = e.remoteIP {
            let host = r.remoteAddress.map { $0.hasPrefix("[") ? String($0.dropFirst().prefix { $0 != "]" }) : String($0.prefix { $0 != ":" }) }
            #expect(host == ip, "\(label): remote \(r.remoteAddress ?? "nil")")
        }
        if let h = e.headers { #expect(r.headers.map { HeaderSpec(name: $0.name, value: $0.value) } == h, "\(label): response headers") }
        if let b = e.body { #expect(String(decoding: r.body, as: UTF8.self) == b, "\(label): body") }
        if let b = e.bodyBase64 { #expect(r.body == Data(base64Encoded: b), "\(label): body") }
        if let c = e.decodedContentEncoding { #expect((r.decodedContentEncoding ?? "none") == c, "\(label): decoded encoding") }
        if let w = e.wireBodySize { #expect(r.wireBodySize == w, "\(label): wire body size") }
        if let rs = e.redirects {
            #expect(r.redirects.map { RedirectSpec(status: $0.status, url: $0.sent.url) } == rs, "\(label): redirects")
        }
        let t = r.timings
        let marks: [(String, Double?)] = [("dequeued", t.dequeued), ("dnsResolved", t.dnsResolved), ("connected", t.connected),
                                          ("tlsHandshakeDone", t.tlsHandshakeDone), ("requestSent", t.requestSent),
                                          ("firstByte", t.firstByte), ("completed", t.completed)]
        for phase in e.timings ?? [] {
            let value = marks.first { $0.0 == phase }?.1 ?? nil
            #expect(value.map { $0 >= 0 } == true, "\(label): timing mark \(phase) missing or negative")
        }
        // Marks are offsets from the same start and never decrease in phase order.
        let present = marks.compactMap { m in m.1.map { (m.0, $0) } }
        for (a, b) in zip(present, present.dropFirst()) {
            #expect(a.1 <= b.1, "\(label): \(b.0) (\(b.1) ms) is before \(a.0) (\(a.1) ms)")
        }
        if let min = e.minWaitMs {
            #expect((t.wait ?? -1) >= min, "\(label): wait \(t.wait ?? -1) ms, expected at least \(min) ms")
        }
    }
}

struct CookieStepSpec: Decodable {
    /// Unix seconds.
    var at: Double
    var url: String
    /// Which identity's jar to use (default `default`).
    var identity: String?
    var setCookie: [String]?
    var expectCookie: String?
    var expectNoCookie: Bool?
    var expectJar: [CookieSpec]?
}

struct CookieSpec: Decodable, Equatable {
    var name: String
    var value: String
    var domain: String
    var hostOnly: Bool
    var path: String
    var secure: Bool
    var httpOnly: Bool
    /// Unix seconds; absent for session cookies.
    var expires: Double?
}

struct CookieCaseSpec: Decodable {
    var description: String?
    var steps: [CookieStepSpec]
}

final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 0)
    func set(_ d: Date) { lock.withLock { value = d } }
    func now() -> Date { lock.withLock { value } }
}

@Suite("http: cookie jar")
struct CookieCases {
    static var files: [String] {
        ((try? Fixtures.files(in: "http/cookies", ext: "yaml")) ?? []).map(\.lastPathComponent)
    }

    @Test(arguments: files)
    func runCase(_ file: String) throws {
        let spec = try YAMLDecoder().decode(CookieCaseSpec.self, from: Fixtures.data("http/cookies/\(file)"))
        let clock = TestClock()
        let jars = CookieJars(now: { clock.now() })
        for (i, step) in spec.steps.enumerated() {
            let jar = jars.jar(for: step.identity ?? "default")
            let label = "\(file) step \(i + 1)"
            clock.set(Date(timeIntervalSince1970: step.at))
            let url = try #require(URL(string: step.url))
            jar.store(setCookieHeaders: step.setCookie ?? [], from: url)
            if let c = step.expectCookie { #expect(jar.cookieHeader(for: url) == c, "\(label)") }
            if step.expectNoCookie == true { #expect(jar.cookieHeader(for: url) == nil, "\(label)") }
            if let expected = step.expectJar {
                let actual = jar.cookies.map {
                    CookieSpec(name: $0.name, value: $0.value, domain: $0.domain, hostOnly: $0.hostOnly, path: $0.path,
                               secure: $0.secure, httpOnly: $0.httpOnly, expires: $0.expires?.timeIntervalSince1970)
                }
                #expect(actual == expected, "\(label)")
            }
        }
    }
}

@Suite("http: body encoding")
struct BodyCases {
    struct Case: Decodable {
        var description: String?
        var body: Body
        var boundary: String?
        var contentType: String?
        var bytes: String?
        var bytesBase64: String?
        var error: String?
        var errorPath: String?
        /// The runner makes an unreadable copy of `note.txt` at `{{unreadable}}` (skipped when running as root).
        var unreadable: Bool?
        /// Encode with no file root.
        var noFileRoot: Bool?
        /// The runner copies `users.csv` to `{{shrinking}}`, plans the body, cuts the copy to this many bytes, then reads.
        var shrinkAfterPlan: Int?
    }

    static var files: [String] {
        ((try? Fixtures.files(in: "http/bodies", ext: "yaml")) ?? []).map(\.lastPathComponent)
    }

    @Test(arguments: files)
    func encodes(_ file: String) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("specly-bodies-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let unreadable = dir.appendingPathComponent("unreadable.txt")
        try Data("secret\n".utf8).write(to: unreadable)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: unreadable.path) }
        let shrinking = dir.appendingPathComponent("shrinking.csv")
        let text = String(decoding: try Fixtures.data("http/bodies/\(file)"), as: UTF8.self)
            .replacingOccurrences(of: "{{unreadable}}", with: unreadable.path)
            .replacingOccurrences(of: "{{shrinking}}", with: shrinking.path)
            .replacingOccurrences(of: "{{files}}", with: Fixtures.url("http/files").path)
        let cases = try YAMLDecoder().decode([Case].self, from: text)
        for c in cases {
            let label = c.description ?? ""
            if c.unreadable == true && geteuid() == 0 {
                print("\(file): '\(label)' skipped, running as root (permissions are not enforced)")
                continue
            }
            do {
                let root = c.noFileRoot == true ? nil : Fixtures.url("http/files")
                if let size = c.shrinkAfterPlan {
                    try Fixtures.data("http/files/users.csv").write(to: shrinking)
                    let plan = try RequestBodyEncoder.plan(c.body, fileRoot: root, boundary: c.boundary)
                    let handle = try FileHandle(forWritingTo: shrinking)
                    try handle.truncate(atOffset: UInt64(size))
                    try handle.close()
                    _ = try plan.readAll()
                    Issue.record("\(label): expected \(c.error ?? "an error")")
                    continue
                }
                let encoded = try RequestBodyEncoder.encode(c.body, fileRoot: root, boundary: c.boundary)
                #expect(c.error == nil, "\(label)")
                #expect(encoded.contentType == c.contentType, "\(label)")
                if let b = c.bytes { #expect(String(decoding: encoded.data, as: UTF8.self) == b, "\(label)") }
                if let b = c.bytesBase64 { #expect(encoded.data == Data(base64Encoded: b), "\(label)") }
                // The plan's length is the Content-Length: it must match the bytes.
                let plan = try RequestBodyEncoder.plan(c.body, fileRoot: root, boundary: c.boundary)
                #expect(plan.length == Int64(encoded.data.count), "\(label): planned length")
            } catch let e as TransportError {
                #expect(e.code.rawValue == c.error, "\(label): \(e)")
                if let p = c.errorPath { #expect(e.path == p, "\(label): error path \(e.path ?? "nil")") }
            }
        }
    }
}

@Suite("http: content type guessing")
struct ContentTypeCases {
    struct Table: Decodable {
        struct Case: Decodable { var path: String; var contentType: String }
        var cases: [Case]
    }

    @Test func table() throws {
        let table = try YAMLDecoder().decode(Table.self, from: Fixtures.data("http/content-types/table.yaml"))
        for c in table.cases { #expect(ContentTypes.guess(path: c.path) == c.contentType, "\(c.path)") }
        // Every entry of the table is pinned.
        let pinned = Set(table.cases.map(\.path))
        for ext in ContentTypes.table.keys { #expect(pinned.contains("file.\(ext)"), "file.\(ext) is not in the fixture") }
    }
}
