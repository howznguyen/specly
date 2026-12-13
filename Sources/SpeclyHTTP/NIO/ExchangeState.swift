import Foundation
import NIOCore
import NIOHTTP1
import SpeclyCore

/// Monotonic milliseconds since an origin.
struct Clock: Sendable {
    let origin: UInt64
    init() { origin = DispatchTime.now().uptimeNanoseconds }
    func ms() -> Double { Double(DispatchTime.now().uptimeNanoseconds - origin) / 1_000_000 }
}

/// Everything observed during one hop of an exchange. Mutated only on the channel's event loop,
/// except where noted; handlers share it.
final class ExchangeState: @unchecked Sendable {
    let clock: Clock
    let eventLoop: EventLoop
    let onEvent: @Sendable (TransportEvent) -> Void
    let maxBodySize: Int
    /// How many request body bytes ``SentRequest/body`` keeps.
    let captureLimit: Int

    /// Completed by the TLS handshake (ALPN result) or failed by any error before it.
    let handshake: EventLoopPromise<String?>
    /// Completed when the response ends.
    let done: EventLoopPromise<Void>

    // Phase marks, in ms since the start of the hop (see `Timings`).
    var dequeued: Double?
    var dnsDone: Double?
    var connected: Double?
    var tlsDone: Double?
    var requestSent: Double?
    var firstByte: Double?
    var finished: Double?
    var alpn: String?

    var sent: SentRequest?
    var responseHead: HTTPResponseHead?
    var body = ByteBuffer()
    var wireBodySize = 0
    private(set) var isComplete = false
    private var handshakeComplete = false

    /// The request URL, recorded in ``SentRequest``.
    let url: String
    /// Decode gzip/deflate for this exchange (the request carried `Accept-Encoding` and decoding is on).
    let decode: Bool

    init(clock: Clock, eventLoop: EventLoop, url: String, decode: Bool, maxBodySize: Int, captureLimit: Int = 1 << 20,
         onEvent: @escaping @Sendable (TransportEvent) -> Void) {
        self.captureLimit = captureLimit
        self.url = url
        self.decode = decode
        self.clock = clock
        self.eventLoop = eventLoop
        self.maxBodySize = maxBodySize
        self.onEvent = onEvent
        self.handshake = eventLoop.makePromise(of: String?.self)
        self.done = eventLoop.makePromise(of: Void.self)
    }

    func handshakeSucceeded(alpn: String?) {
        guard !handshakeComplete else { return }
        handshakeComplete = true
        tlsDone = clock.ms()
        self.alpn = alpn
        onEvent(.tlsHandshakeDone(alpn: alpn))
        handshake.succeed(alpn)
    }

    /// The whole request (head and body) was handed to the connection. Not recorded when the response already began
    /// (the server answered before the whole request went out), so the marks never decrease.
    func markRequestSent() {
        if requestSent == nil && firstByte == nil { requestSent = clock.ms() }
    }

    /// The first byte of the response. Only response bytes count: never connection-level traffic such as
    /// the HTTP/2 SETTINGS frame a server sends right after the TLS handshake.
    func markFirstByte() {
        if firstByte == nil { firstByte = clock.ms() }
    }

    /// Records request body bytes as they are written: counted in full, kept up to ``captureLimit``.
    func recordSentBody(_ bytes: ByteBufferView) {
        guard var s = sent else { return }
        let room = captureLimit - s.body.count
        if room > 0 { s.body.append(contentsOf: bytes.prefix(room)) }
        s.bodySize += Int64(bytes.count)
        sent = s
    }

    func receivedHead(_ head: HTTPResponseHead) {
        markFirstByte()
        responseHead = head
        onEvent(.responseHead(status: Int(head.status.code), headers: head.headers.map { HTTPHeader($0.name, $0.value) }))
    }

    func receivedBody(_ chunk: ByteBuffer) {
        guard !isComplete else { return }
        if body.readableBytes + chunk.readableBytes > maxBodySize {
            fail(TransportError(.bodyTooLarge, "response body is larger than \(maxBodySize) bytes"))
            return
        }
        var c = chunk
        body.writeBuffer(&c)
        onEvent(.bodyChunk(Data(chunk.readableBytesView)))
    }

    func succeed() {
        guard !isComplete else { return }
        isComplete = true
        finished = clock.ms()
        if !handshakeComplete {
            handshakeComplete = true
            handshake.succeed(nil)
        }
        done.succeed(())
    }

    /// Fails the hop once; later calls are ignored.
    func fail(_ error: Error) {
        guard !isComplete else { return }
        isComplete = true
        if !handshakeComplete {
            handshakeComplete = true
            handshake.fail(error)
        }
        done.fail(error)
    }
}
