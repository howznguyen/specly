import Testing
import Foundation
import NIOCore
import NIOPosix
import NIOHTTP1
import NIOSSL
import SpeclyCore
@testable import SpeclyHTTP

@Suite("SSE Parser & Streaming Client")
struct SSEStreamingTests {

    // MARK: - SSEParser unit tests

    @Test("Parses multi-line data, event type, id persistence, retry, and ignores comments")
    func parserFieldsAndComments() {
        var parser = SSEParser()
        let raw = """
        : heartbeat comment
        event: token
        id: evt-1
        retry: 2500
        data: line one
        data:  two leading spaces
        data:

        data: second event inherits id

        : another comment only

        event: custom
        id: evt\0bad
        retry: not-a-number
        data: third

        """ + "\n"

        let events = parser.feed(raw)
        #expect(events.count == 3)

        #expect(events[0].event == "token")
        #expect(events[0].id == "evt-1")
        #expect(events[0].retry == 2500)
        #expect(events[0].data == "line one\n two leading spaces\n")

        // Event type resets to default "message"; id persists per WHATWG EventSource spec.
        #expect(events[1].event == "message")
        #expect(events[1].id == "evt-1")
        #expect(events[1].retry == nil)
        #expect(events[1].data == "second event inherits id")

        // NUL in id is ignored (keeps previous evt-1); invalid retry is ignored.
        #expect(events[2].event == "custom")
        #expect(events[2].id == "evt-1")
        #expect(events[2].retry == nil)
        #expect(events[2].data == "third")
        #expect(parser.retryMs == 2500)
    }

    @Test("Handles arbitrary 1-byte chunk splits across UTF-8 codepoints, CRLF, CR, and BOM")
    func parserArbitraryByteSplitsAndUTF8AndBOM() {
        var parser = SSEParser()
        let payload = "data: Xin chào 🚀 Tiếng Việt\r\ndata: line 2\r\rdata: after CR\n\n"
        var bytes: [UInt8] = [0xEF, 0xBB, 0xBF] // UTF-8 BOM
        bytes.append(contentsOf: payload.utf8)

        var collected: [SSEEvent] = []
        for byte in bytes {
            collected.append(contentsOf: parser.feed(Data([byte])))
        }
        collected.append(contentsOf: parser.finish())

        #expect(collected.count == 2)
        #expect(collected[0].event == "message")
        #expect(collected[0].data == "Xin chào 🚀 Tiếng Việt\nline 2")
        #expect(collected[1].data == "after CR")
    }

    @Test("Discards incomplete trailing event without terminating blank line at EOF")
    func parserDiscardsIncompleteTrailingEvent() {
        var parser = SSEParser()
        let first = parser.feed("data: complete\n\ndata: incomplete")
        let trailing = parser.finish()
        #expect(first.count == 1)
        #expect(first[0].data == "complete")
        #expect(trailing.isEmpty)
    }

    @Test("Extracts AI/LLM text deltas for OpenAI, Anthropic, Responses API, Gemini, and [DONE]")
    func aiDeltaExtraction() {
        let openAIChunk = #"{"id":"chatcmpl-1","choices":[{"index":0,"delta":{"content":"Hello"},"finish_reason":null}]}"#
        let openAIRoleInit = #"{"id":"chatcmpl-1","choices":[{"index":0,"delta":{"role":"assistant","content":""},"finish_reason":null}]}"#
        let anthropicChunk = #"{"type":"content_block_delta","index":0,"delta":{"type":"text_delta","text":" world"}}"#
        let anthropicStop = #"{"type":"message_stop"}"#
        let responsesChunk = #"{"type":"response.output_text.delta","delta":"!"}"#
        let geminiChunk = #"{"candidates":[{"content":{"parts":[{"text":" ✨"}]}}]}"#

        #expect(extractStreamingTextDelta(from: openAIChunk) == "Hello")
        #expect(extractStreamingTextDelta(from: openAIRoleInit) == nil)
        #expect(extractStreamingTextDelta(from: "[DONE]") == nil)
        #expect(SSEParser.extractAIStreamEvent(from: "[DONE]") == .done)
        #expect(extractStreamingTextDelta(from: anthropicChunk) == " world")
        #expect(extractStreamingTextDelta(from: anthropicStop) == nil)
        #expect(SSEParser.extractAIStreamEvent(from: anthropicStop) == .done)
        #expect(extractStreamingTextDelta(from: responsesChunk) == "!")
        #expect(extractStreamingTextDelta(from: geminiChunk) == " ✨")
        #expect(extractStreamingTextDelta(from: "plain text not json") == nil)
    }

    // MARK: - Live in-process NIO SSE server tests

    @Test("Streams SSE events incrementally as they arrive (event #1 delivered before event #3 is sent)")
    func streamsIncrementallyWithoutBuffering() async throws {
        let server = try await GatedSSEServer.start(useTLS: false)
        defer { Task { await server.stop() } }

        let client = SSEClient()
        let req = ResolvedRequest(
            method: "POST",
            url: "http://127.0.0.1:\(server.port)/v1/chat/completions",
            headers: [
                HTTPHeader("Authorization", "Bearer sk-test-123"),
                HTTPHeader("X-Trace", "trace-42"),
            ],
            body: .json(#"{"model":"gpt-4o","stream":true}"#)
        )
        let stream = client.stream(req, options: SSEOptions(lastEventID: "prev-99"))

        var openedResponse: SSEStreamResponse?
        var events: [SSEEvent] = []
        var completedSummary: (Int, Int)?
        var assembledText = ""

        for try await item in stream {
            switch item {
            case .opened(let response):
                openedResponse = response
                #expect(response.status == 200)
                #expect(response.isEventStream)
                #expect(response.ttfbMs >= 0)

            case .event(let event, _, let elapsedMs):
                #expect(elapsedMs >= 0)
                events.append(event)
                if let delta = extractStreamingTextDelta(from: event.data) {
                    assembledText += delta
                }
                if events.count == 1 {
                    // Prove zero buffering: event #3 has NOT even been sent by the server yet!
                    #expect(!server.sentThirdChunk)
                    // Now release the server gate so event #2 and event #3 are transmitted.
                    server.releaseRemainingChunks()
                }

            case .completed(let totalEvents, let totalBytes, _):
                completedSummary = (totalEvents, totalBytes)
            }
        }

        #expect(openedResponse != nil)
        #expect(server.sentThirdChunk)
        #expect(events.count == 4) // 3 content deltas + [DONE]
        #expect(assembledText == "Hello, streaming world!")
        #expect(events[0].id == "1")
        #expect(events[3].data == "[DONE]")
        #expect(completedSummary?.0 == 4)
        #expect((completedSummary?.1 ?? 0) > 0)

        // Verify POST method, custom headers, Last-Event-ID, Accept, and JSON body reached the server.
        let recorded = try #require(server.recordedRequest)
        #expect(recorded.method == "POST")
        #expect(recorded.headers.first(named: "Authorization") == "Bearer sk-test-123")
        #expect(recorded.headers.first(named: "X-Trace") == "trace-42")
        #expect(recorded.headers.first(named: "Last-Event-ID") == "prev-99")
        #expect(recorded.headers.first(named: "Accept") == "text/event-stream")
        #expect(String(decoding: recorded.body, as: UTF8.self) == #"{"model":"gpt-4o","stream":true}"#)
    }

    @Test("Cancelling the consuming Task closes the underlying NIO channel cleanly")
    func cancellationClosesChannelCleanly() async throws {
        let server = try await GatedSSEServer.start(useTLS: false)
        defer { Task { await server.stop() } }

        let client = SSEClient()
        let stream = client.stream(url: "http://127.0.0.1:\(server.port)/events")

        let gotFirst = AsyncGate()
        let consumerTask = Task {
            for try await item in stream {
                if case .event = item {
                    gotFirst.open()
                }
            }
        }

        await gotFirst.wait()
        // Cancel while the server is still holding the stream open waiting on its gate.
        consumerTask.cancel()
        _ = await consumerTask.result

        // Server must observe channelInactive quickly after cancellation.
        let disconnected = await server.waitForClientDisconnect(timeoutMs: 2000)
        #expect(disconnected)
    }

    @Test("Streams SSE over HTTPS (TLS)")
    func streamsOverHTTPS() async throws {
        let server = try await GatedSSEServer.start(useTLS: true)
        defer { Task { await server.stop() } }

        let client = SSEClient()
        let stream = client.stream(
            url: "https://127.0.0.1:\(server.port)/tls-stream",
            options: SSEOptions(allowInsecureTLS: true)
        )

        var assembled = ""
        for try await item in stream {
            if case .event(let event, _, _) = item {
                if let delta = extractStreamingTextDelta(from: event.data) {
                    assembled += delta
                }
                if !server.sentThirdChunk {
                    server.releaseRemainingChunks()
                }
            }
        }
        #expect(assembled == "Hello, streaming world!")
    }
}

// MARK: - In-process gated SSE test server

private final class AsyncGate: @unchecked Sendable {
    private let lock = NSLock()
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func open() {
        let toResume: [CheckedContinuation<Void, Never>] = lock.withLock {
            if isOpen { return [] }
            isOpen = true
            let list = waiters
            waiters.removeAll()
            return list
        }
        for c in toResume { c.resume() }
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let immediate: Bool = lock.withLock {
                if isOpen { return true }
                waiters.append(continuation)
                return false
            }
            if immediate { continuation.resume() }
        }
    }
}

private struct RecordedSSERequest: Sendable {
    var method: String
    var uri: String
    var headers: [HTTPHeader]
    var body: Data
}

private final class GatedSSEServer: @unchecked Sendable {
    private let lock = NSLock()
    private var channel: Channel?
    private var _recorded: RecordedSSERequest?
    private var _sentThird = false
    private var _disconnected = false
    private var _releaseHandler: (@Sendable () -> Void)?
    private var _disconnectWaiters: [CheckedContinuation<Bool, Never>] = []

    var port: Int = 0

    var recordedRequest: RecordedSSERequest? { lock.withLock { _recorded } }
    var sentThirdChunk: Bool { lock.withLock { _sentThird } }

    func record(_ req: RecordedSSERequest) {
        lock.withLock { _recorded = req }
    }

    func setReleaseHandler(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { _releaseHandler = handler }
    }

    func markThirdSent() {
        lock.withLock { _sentThird = true }
    }

    func releaseRemainingChunks() {
        let handler: (@Sendable () -> Void)? = lock.withLock {
            let h = _releaseHandler
            _releaseHandler = nil
            return h
        }
        handler?()
    }

    func markClientDisconnected() {
        let waiters: [CheckedContinuation<Bool, Never>] = lock.withLock {
            _disconnected = true
            let list = _disconnectWaiters
            _disconnectWaiters.removeAll()
            return list
        }
        for w in waiters { w.resume(returning: true) }
    }

    func waitForClientDisconnect(timeoutMs: Int) async -> Bool {
        if lock.withLock({ _disconnected }) { return true }
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await withCheckedContinuation { continuation in
                    let already: Bool = self.lock.withLock {
                        if self._disconnected { return true }
                        self._disconnectWaiters.append(continuation)
                        return false
                    }
                    if already { continuation.resume(returning: true) }
                }
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(timeoutMs))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
    }

    static func start(useTLS: Bool) async throws -> GatedSSEServer {
        let server = GatedSSEServer()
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
                child.eventLoop.makeCompletedFuture {
                    if let ctx {
                        try child.pipeline.syncOperations.addHandler(NIOSSLServerHandler(context: ctx))
                    }
                    try child.pipeline.syncOperations.addHandler(ByteToMessageHandler(HTTPRequestDecoder()))
                    try child.pipeline.syncOperations.addHandler(GatedSSEHandler(server: server))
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

private final class GatedSSEHandler: ChannelInboundHandler {
    typealias InboundIn = HTTPServerRequestPart

    private let server: GatedSSEServer
    private var head: HTTPRequestHead?
    private var body = Data()

    init(server: GatedSSEServer) {
        self.server = server
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        switch unwrapInboundIn(data) {
        case .head(let h):
            head = h
            body = Data()
        case .body(let b):
            body.append(contentsOf: b.readableBytesView)
        case .end:
            guard let h = head else { return }
            server.record(RecordedSSERequest(
                method: h.method.rawValue,
                uri: h.uri,
                headers: h.headers.map { HTTPHeader($0.name, $0.value) },
                body: body
            ))

            let responseHead = """
            HTTP/1.1 200 OK\r
            Content-Type: text/event-stream; charset=utf-8\r
            Cache-Control: no-cache\r
            Transfer-Encoding: chunked\r
            \r\n
            """
            Self.writeRaw(responseHead, on: context)

            // Chunk 1 sent immediately.
            let chunk1 = "id: 1\ndata: {\"choices\":[{\"delta\":{\"content\":\"Hello, \"}}]}\n\n"
            Self.writeChunk(chunk1, on: context)

            let bound = NIOLoopBound(context, eventLoop: context.eventLoop)
            let server = self.server
            server.setReleaseHandler {
                bound.eventLoop.execute {
                    let ctx = bound.value
                    guard ctx.channel.isActive else { return }
                    let chunk2 = "id: 2\ndata: {\"choices\":[{\"delta\":{\"content\":\"streaming \"}}]}\n\n"
                    Self.writeChunk(chunk2, on: ctx)
                    ctx.eventLoop.scheduleTask(in: .milliseconds(25)) {
                        let ctx = bound.value
                        guard ctx.channel.isActive else { return }
                        let chunk3 = "id: 3\ndata: {\"choices\":[{\"delta\":{\"content\":\"world!\"}}]}\n\n"
                        Self.writeChunk(chunk3, on: ctx)
                        server.markThirdSent()
                        let chunk4 = "data: [DONE]\n\n"
                        Self.writeChunk(chunk4, on: ctx)
                        Self.writeRaw("0\r\n\r\n", on: ctx)
                        ctx.close(promise: nil)
                    }
                }
            }
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        server.markClientDisconnected()
        context.fireChannelInactive()
    }

    private static func writeChunk(_ string: String, on context: ChannelHandlerContext) {
        let len = String(string.utf8.count, radix: 16)
        writeRaw("\(len)\r\n\(string)\r\n", on: context)
    }

    private static func writeRaw(_ string: String, on context: ChannelHandlerContext) {
        var buf = context.channel.allocator.buffer(capacity: string.utf8.count)
        buf.writeString(string)
        context.writeAndFlush(NIOAny(buf), promise: nil)
    }
}
