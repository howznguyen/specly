import Crypto
import Foundation
import NIOCore
import NIOHTTP1
import NIOPosix
import SpeclyCore
import SpeclyHTTP
import Testing

/// Automated end-to-end verification of S3 / R2 / GCS Presigned URL uploads over Specly's real
/// SwiftNIO transport (`NIOHTTPTransport`) and `URLQuery` raw query preservation:
/// 1. Presigned PUT raw binary file streaming (`Body.file`) — verifies exact raw percent-encoded
///    SigV4 query string (`%2F`, `%3B`, `X-Amz-Signature`), exact `Content-Type`, exact
///    `Content-Length`, zero `Authorization` header, upload progress events, and exact SHA-256.
/// 2. Presigned POST multipart policy upload (`Body.multipart`) — verifies field ordering (`key`,
///    `policy`, `X-Amz-Signature`, then `file` last) and exact uploaded file bytes.
/// 3. 2-step Presigned workflow (`POST /uploads/presign` -> extract signed URL -> `PUT` file).
@Suite("Presigned URL Uploads (S3 / R2 / GCS)")
struct PresignedUploadTests {

    private struct CapturedUpload: Sendable {
        let method: String
        let rawURI: String
        let headers: [(String, String)]
        let body: Data
    }

    private final class MockPresignedStorageServer: @unchecked Sendable {
        let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
        var channel: Channel?
        let lock = NSLock()
        var captured: [CapturedUpload] = []
        var expectedSignature: String = ""
        var expectedContentType: String? = nil

        func start() async throws -> Int {
            let server = self
            let bootstrap = ServerBootstrap(group: group)
                .serverChannelOption(.socketOption(.so_reuseaddr), value: 1)
                .childChannelInitializer { ch in
                    ch.pipeline.configureHTTPServerPipeline().flatMap {
                        ch.pipeline.addHandler(Handler(server: server))
                    }
                }
            let ch = try await bootstrap.bind(host: "127.0.0.1", port: 0).get()
            self.channel = ch
            return ch.localAddress!.port!
        }

        func stop() async {
            try? await channel?.close().get()
            try? await group.shutdownGracefully()
        }

        func record(_ upload: CapturedUpload) {
            lock.withLock { captured.append(upload) }
        }

        var lastCaptured: CapturedUpload? {
            lock.withLock { captured.last }
        }

        private final class Handler: ChannelInboundHandler, @unchecked Sendable {
            typealias InboundIn = HTTPServerRequestPart
            typealias OutboundOut = HTTPServerResponsePart

            let server: MockPresignedStorageServer
            var head: HTTPRequestHead?
            var body = Data()

            init(server: MockPresignedStorageServer) { self.server = server }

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
                    guard let h = head else { return }
                    let hdrList = h.headers.map { ($0.name, $0.value) }
                    server.record(CapturedUpload(method: h.method.rawValue, rawURI: h.uri, headers: hdrList, body: body))

                    // Route 1: POST /uploads/presign issues a real SigV4-shaped presigned PUT URL
                    if h.method == .POST && h.uri == "/uploads/presign" {
                        let port = context.channel.localAddress?.port ?? 0
                        let signedURL = "http://127.0.0.1:\(port)/bucket/uploads/photo.png?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAEXAMPLE%2F20261213%2Fauto%2Fs3%2Faws4_request&X-Amz-Date=20261213T140000Z&X-Amz-Expires=3600&X-Amz-SignedHeaders=content-type%3Bhost&X-Amz-Signature=sig_2step_ok"
                        let json = Data("{\"uploadUrl\":\"\(signedURL)\",\"method\":\"PUT\",\"contentType\":\"image/png\"}".utf8)
                        respond(context: context, status: .ok, contentType: "application/json", body: json)
                        return
                    }

                    // Route 2: Presigned PUT validation (simulates strict S3/R2 SigV4 checks)
                    if h.method == .PUT {
                        // Reject if Authorization header is sent alongside presigned query auth (just like S3/R2!)
                        if h.headers.contains(name: "Authorization") {
                            respond(context: context, status: .badRequest, contentType: "application/xml",
                                    body: Data("<Error><Code>InvalidArgument</Code><Message>Only one auth mechanism allowed</Message></Error>".utf8))
                            return
                        }
                        // Verify exact raw percent-encoded SigV4 tokens were NOT altered
                        let expectedSig = server.lock.withLock { server.expectedSignature }
                        guard h.uri.contains("X-Amz-Credential=AKIAEXAMPLE%2F20261213%2Fauto%2Fs3%2Faws4_request"),
                              h.uri.contains("X-Amz-SignedHeaders=content-type%3Bhost"),
                              expectedSig.isEmpty || h.uri.contains("X-Amz-Signature=\(expectedSig)") else {
                            respond(context: context, status: .forbidden, contentType: "application/xml",
                                    body: Data("<Error><Code>SignatureDoesNotMatch</Code></Error>".utf8))
                            return
                        }
                        if let reqCT = server.lock.withLock({ server.expectedContentType }) {
                            let actualCT = h.headers.first(name: "Content-Type") ?? ""
                            guard actualCT == reqCT else {
                                respond(context: context, status: .forbidden, contentType: "application/xml",
                                        body: Data("<Error><Code>SignatureDoesNotMatch</Code><Message>Content-Type mismatch: \(actualCT)</Message></Error>".utf8))
                                return
                            }
                        }
                        let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
                        respond(context: context, status: .ok, contentType: "application/json",
                                body: Data("{\"etag\":\"\(digest)\",\"bytes\":\(body.count)}".utf8),
                                extraHeaders: [("ETag", "\"\(digest)\"")])
                        return
                    }

                    // Route 3: Presigned POST multipart policy upload
                    if h.method == .POST && h.uri == "/bucket" {
                        respond(context: context, status: .noContent, contentType: nil, body: Data(),
                                extraHeaders: [("ETag", "\"post-ok\"")])
                        return
                    }

                    respond(context: context, status: .notFound, contentType: "text/plain", body: Data("not found".utf8))
                }
            }

            private func respond(
                context: ChannelHandlerContext,
                status: HTTPResponseStatus,
                contentType: String?,
                body: Data,
                extraHeaders: [(String, String)] = []
            ) {
                var headers = HTTPHeaders()
                if let contentType { headers.add(name: "Content-Type", value: contentType) }
                headers.add(name: "Content-Length", value: "\(body.count)")
                headers.add(name: "Connection", value: "close")
                for (k, v) in extraHeaders { headers.add(name: k, value: v) }
                context.write(wrapOutboundOut(.head(HTTPResponseHead(version: .http1_1, status: status, headers: headers))), promise: nil)
                if !body.isEmpty {
                    var buf = context.channel.allocator.buffer(capacity: body.count)
                    buf.writeBytes(body)
                    context.write(wrapOutboundOut(.body(.byteBuffer(buf))), promise: nil)
                }
                let ch = context.channel
                context.writeAndFlush(wrapOutboundOut(.end(nil))).whenComplete { _ in
                    ch.close(promise: nil)
                }
            }
        }
    }

    @Test("Presigned PUT streams binary file with exact raw SigV4 query, Content-Type, Content-Length, and SHA-256")
    func presignedPutStreamsFileVerbatim() async throws {
        let server = MockPresignedStorageServer()
        server.expectedSignature = "9f8e7d6c5b4a"
        server.expectedContentType = "image/png"
        let port = try await server.start()
        defer { Task { await server.stop() } }

        // Create a 256 KB deterministic binary payload on disk
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("specly-presigned-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("avatar.png")
        var payload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) // PNG magic header
        payload.append(Data((0..<(256 * 1024)).map { UInt8($0 & 0xFF) }))
        try payload.write(to: fileURL)
        let expectedSHA = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()

        // Round-trip through URLQuery.split -> URLQuery.join (same path as the macOS URL bar!)
        let rawPresignedURL = "http://127.0.0.1:\(port)/bucket/uploads/avatar.png?X-Amz-Algorithm=AWS4-HMAC-SHA256&X-Amz-Credential=AKIAEXAMPLE%2F20261213%2Fauto%2Fs3%2Faws4_request&X-Amz-Date=20261213T140000Z&X-Amz-Expires=3600&X-Amz-SignedHeaders=content-type%3Bhost&X-Amz-Signature=9f8e7d6c5b4a"
        let roundTrippedURL = URLQuery.join(URLQuery.split(rawPresignedURL))
        #expect(roundTrippedURL == rawPresignedURL)

        let transport = NIOHTTPTransport()
        let request = ResolvedRequest(
            method: "PUT",
            url: roundTrippedURL,
            headers: [],
            body: .file(path: "avatar.png", contentType: "image/png")
        )
        var options = TransportOptions()
        options.fileRoot = tempDir

        final class ProgressBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: Int64 = 0
            func record(_ sent: Int64) { lock.withLock { value = max(value, sent) } }
            var maxSent: Int64 { lock.withLock { value } }
        }
        let progressBox = ProgressBox()
        let record = try await transport.send(request, options: options) { event in
            if case let .uploadProgress(progress) = event {
                progressBox.record(progress.sent)
            }
        }

        #expect(record.status == 200)
        let responseObj = try #require(JSONSerialization.jsonObject(with: record.body) as? [String: Any])
        let actualEtag = responseObj["etag"] as? String
        let actualBytes = responseObj["bytes"] as? Int
        #expect(actualEtag == expectedSHA)
        #expect(actualBytes == payload.count)
        #expect(progressBox.maxSent == Int64(payload.count))

        let cap = try #require(server.lastCaptured)
        #expect(cap.method == "PUT")
        #expect(cap.rawURI.contains("X-Amz-Credential=AKIAEXAMPLE%2F20261213%2Fauto%2Fs3%2Faws4_request"))
        #expect(cap.rawURI.contains("X-Amz-SignedHeaders=content-type%3Bhost"))
        #expect(!cap.headers.contains { $0.0.lowercased() == "authorization" })
        #expect(cap.headers.first { $0.0.lowercased() == "content-length" }?.1 == "\(payload.count)")
    }

    @Test("Presigned POST multipart preserves policy field order with file part last")
    func presignedPostMultipartOrderAndBytes() async throws {
        let server = MockPresignedStorageServer()
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("specly-presigned-post-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileContent = Data("hello-presigned-s3-post-payload".utf8)
        try fileContent.write(to: tempDir.appendingPathComponent("doc.txt"))

        let transport = NIOHTTPTransport()
        let request = ResolvedRequest(
            method: "POST",
            url: "http://127.0.0.1:\(port)/bucket",
            headers: [],
            body: .multipart([
                MultipartPart(name: "key", content: .text("uploads/doc.txt")),
                MultipartPart(name: "policy", content: .text("eyJleHBpcmF0aW9uIjoiMjAyNi0xMi0zMVQyMzo1OTo1OVoifQ==")),
                MultipartPart(name: "X-Amz-Signature", content: .text("abc123def456")),
                MultipartPart(name: "file", content: .file(path: "doc.txt", filename: "doc.txt"), contentType: "text/plain"),
            ])
        )
        var options = TransportOptions()
        options.fileRoot = tempDir

        let record = try await transport.send(request, options: options)
        #expect(record.status == 204)

        let cap = try #require(server.lastCaptured)
        let bodyText = String(decoding: cap.body, as: UTF8.self)
        let keyIdx = try #require(bodyText.range(of: "name=\"key\"")?.lowerBound)
        let policyIdx = try #require(bodyText.range(of: "name=\"policy\"")?.lowerBound)
        let sigIdx = try #require(bodyText.range(of: "name=\"X-Amz-Signature\"")?.lowerBound)
        let fileIdx = try #require(bodyText.range(of: "name=\"file\"")?.lowerBound)
        #expect(keyIdx < policyIdx)
        #expect(policyIdx < sigIdx)
        #expect(sigIdx < fileIdx)
        #expect(bodyText.contains("hello-presigned-s3-post-payload"))
    }

    @Test("2-step presigned workflow: request signed URL, resolve {{presignedUrl}}, and PUT file")
    func twoStepPresignedFlow() async throws {
        let server = MockPresignedStorageServer()
        server.expectedSignature = "sig_2step_ok"
        server.expectedContentType = "image/png"
        let port = try await server.start()
        defer { Task { await server.stop() } }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("specly-2step-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4, 5, 6, 7, 8])
        try bytes.write(to: tempDir.appendingPathComponent("photo.png"))

        let transport = NIOHTTPTransport()

        // Step 1: Call backend to mint a presigned URL
        let presignReq = ResolvedRequest(
            method: "POST",
            url: "http://127.0.0.1:\(port)/uploads/presign",
            headers: [HTTPHeader("Authorization", "Bearer api-user-token")],
            body: .json("{\"filename\":\"photo.png\",\"contentType\":\"image/png\"}")
        )
        let presignRes = try await transport.send(presignReq)
        #expect(presignRes.status == 200)
        let json = try #require(JSONSerialization.jsonObject(with: presignRes.body) as? [String: Any])
        let uploadUrl = try #require(json["uploadUrl"] as? String)

        // Step 2: Resolve {{presignedUrl}} via VariableResolver and PUT raw file with no Auth header
        let resolver = VariableResolver(
            scopes: [VariableResolver.Scope(label: "env", values: ["presignedUrl": .literal(uploadUrl)])],
            secrets: InMemorySecretStore()
        )
        let resolvedURL = try resolver.resolve("{{presignedUrl}}", location: "url")
        #expect(resolvedURL == uploadUrl)

        let uploadReq = ResolvedRequest(
            method: "PUT",
            url: resolvedURL,
            headers: [],
            body: .file(path: "photo.png", contentType: "image/png")
        )
        var options = TransportOptions()
        options.fileRoot = tempDir

        let uploadRes = try await transport.send(uploadReq, options: options)
        #expect(uploadRes.status == 200)
        let uploadJSON = try #require(JSONSerialization.jsonObject(with: uploadRes.body) as? [String: Any])
        let uploadedBytes = uploadJSON["bytes"] as? Int
        #expect(uploadedBytes == bytes.count)
    }
}
