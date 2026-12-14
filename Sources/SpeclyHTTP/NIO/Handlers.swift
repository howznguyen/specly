import Foundation
import NIOCore
import NIOHTTP1
import NIOHTTP2
import NIOHPACK
import NIOSSL
import NIOTLS
import NIOHTTPCompression
import SpeclyCore

/// The exchange a connection's handlers currently work for. A pooled HTTP/1.1 connection serves one exchange
/// at a time, so its handlers outlive any single exchange and look the current one up here.
/// Event-loop confined.
final class StateSlot: @unchecked Sendable {
    var state: ExchangeState?
    init(_ state: ExchangeState?) { self.state = state }
}

/// Per-connection data the handlers share. Event-loop confined.
final class ConnectionCore: @unchecked Sendable {
    /// The HTTP/1.1 exchange in flight (or the exchange that is opening the connection).
    let slot: StateSlot
    var isHTTP2 = false
    var multiplexer: NIOHTTP2Handler.StreamMultiplexer?
    /// Called once when the server sends GOAWAY (no new streams may start).
    var onGoAway: (() -> Void)?

    init(opening state: ExchangeState) {
        self.slot = StateSlot(state)
    }
}

/// Sits right above TLS (or the socket): times connect, the TLS handshake and the first response byte,
/// and turns connection-level errors into a failed exchange.
///
/// With TLS, the protocol handlers are installed synchronously inside the handshake event, before any
/// application byte is read: an HTTP/2 server sends its SETTINGS right after the handshake, and bytes
/// that arrived before the HTTP/2 handler existed would be lost.
final class ConnectionObserver: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    let core: ConnectionCore
    /// Installs the protocol handlers for the negotiated ALPN value.
    let configure: @Sendable (ChannelPipeline.SynchronousOperations, String?) throws -> Void

    init(core: ConnectionCore, configure: @escaping @Sendable (ChannelPipeline.SynchronousOperations, String?) throws -> Void) {
        self.core = core
        self.configure = configure
    }

    func channelActive(context: ChannelHandlerContext) {
        if let s = core.slot.state, s.connected == nil { s.connected = s.clock.ms() }
        context.fireChannelActive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let e = event as? TLSUserEvent, case .handshakeCompleted(let proto) = e {
            let opening = core.slot.state
            do {
                try configure(context.pipeline.syncOperations, proto)
                core.isHTTP2 = proto == "h2"
                // HTTP/2 exchanges live on their own streams; the connection no longer belongs to one.
                if core.isHTTP2 { core.slot.state = nil }
                opening?.handshakeSucceeded(alpn: proto)
            } catch {
                opening?.fail(Self.map(error))
                context.close(promise: nil)
                return
            }
        }
        context.fireUserInboundEventTriggered(event)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        // HTTP/1.1: the first raw byte after the request is the first response byte. HTTP/2 connection
        // frames (SETTINGS, WINDOW_UPDATE, PING) arrive here too, so with h2 the stream codec marks it instead.
        if !core.isHTTP2, let s = core.slot.state, s.requestSent != nil { s.markFirstByte() }
        context.fireChannelRead(data)
    }

    func channelInactive(context: ChannelHandlerContext) {
        context.fireChannelInactive()
        // Handlers after this one have seen the close (EOF-delimited bodies end there) by now.
        core.slot.state?.fail(TransportError(.connectionClosed, "the server closed the connection before the response was complete"))
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        // Many servers close TLS without close_notify after a complete response.
        if let e = error as? NIOSSLError, case .uncleanShutdown = e, core.slot.state?.isComplete ?? true { return }
        core.slot.state?.fail(Self.map(error))
        context.close(promise: nil)
    }

    static func map(_ error: Error) -> TransportError {
        if let t = error as? TransportError { return t }
        if let e = error as? NIOSSLError {
            switch e {
            case .handshakeFailed(let inner):
                let text = "\(inner)"
                if text.contains("CERTIFICATE_VERIFY_FAILED") || text.lowercased().contains("certificate") {
                    return TransportError(.tlsCertificate, "the server certificate is not trusted (\(text)). Turn on 'allow insecure TLS' for self-signed certificates")
                }
                return TransportError(.tls, "TLS handshake failed: \(text)")
            case .uncleanShutdown:
                return TransportError(.connectionClosed, "the server closed TLS before the response was complete")
            default:
                return TransportError(.tls, "TLS error: \(e)")
            }
        }
        if let e = error as? BoringSSLError {
            let text = "\(e)"
            if text.contains("CERTIFICATE_VERIFY_FAILED") { return TransportError(.tlsCertificate, "the server certificate is not trusted (\(text))") }
            return TransportError(.tls, "TLS error: \(text)")
        }
        if error is HTTPParserError { return TransportError(.protocolError, "invalid HTTP response: \(error)") }
        if let e = error as? ChannelError, e == .ioOnClosedChannel || e == .alreadyClosed || e == .eof {
            return TransportError(.connectionClosed, "the connection closed: \(e)")
        }
        return TransportError(.protocolError, "\(error)")
    }
}

/// Writes HTTP/1.1 requests as bytes we build ourselves, so the recorded head is exactly what went out.
final class HTTP1RequestWriter: ChannelOutboundHandler, RemovableChannelHandler {
    typealias OutboundIn = HTTPClientRequestPart
    typealias OutboundOut = ByteBuffer
    let slot: StateSlot

    init(slot: StateSlot) { self.slot = slot }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        guard let state = slot.state else {
            promise?.fail(TransportError(.protocolError, "no exchange on this connection"))
            return
        }
        switch unwrapOutboundIn(data) {
        case .head(let head):
            var wireText = "\(head.method.rawValue) \(head.uri) HTTP/\(head.version.major).\(head.version.minor)\r\n"
            var loggedText = wireText
            var loggedHeaders: [HTTPHeader] = []
            loggedHeaders.reserveCapacity(head.headers.count)
            for h in head.headers {
                wireText += "\(h.name): \(h.value)\r\n"
                if h.name.caseInsensitiveCompare("Proxy-Authorization") == .orderedSame {
                    let scheme = h.value.split(separator: " ", maxSplits: 1).first.map(String.init) ?? ""
                    let redacted = scheme.isEmpty ? "<redacted>" : "\(scheme) <redacted>"
                    loggedText += "\(h.name): \(redacted)\r\n"
                    loggedHeaders.append(HTTPHeader(h.name, redacted))
                } else {
                    loggedText += "\(h.name): \(h.value)\r\n"
                    loggedHeaders.append(HTTPHeader(h.name, h.value))
                }
            }
            wireText += "\r\n"
            loggedText += "\r\n"
            state.sent = SentRequest(method: head.method.rawValue, url: state.url, httpVersion: "HTTP/1.1",
                                     headers: loggedHeaders, head: loggedText, body: Data())
            context.write(wrapOutboundOut(context.channel.allocator.buffer(string: wireText)), promise: promise)
        case .body(.byteBuffer(let b)):
            state.recordSentBody(b.readableBytesView)
            context.write(wrapOutboundOut(b), promise: promise)
        case .body(.fileRegion):
            promise?.fail(TransportError(.protocolError, "file regions are not used"))
        case .end:
            state.markRequestSent()
            if let s = state.sent { state.onEvent(.requestSent(s)) }
            promise?.succeed(())
        }
    }
}

/// Counts response body bytes before decompression.
final class WireBodyCounter: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart
    typealias InboundOut = HTTPClientResponsePart
    let slot: StateSlot

    init(slot: StateSlot) { self.slot = slot }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .body(let b) = unwrapInboundIn(data) { slot.state?.wireBodySize += b.readableBytes }
        context.fireChannelRead(data)
    }
}

/// Decodes gzip/deflate bodies for exchanges that asked for it (``ExchangeState/decode``), decided per response.
///
/// It delegates to NIOHTTPResponseDecompressor's inbound side only, so on a pooled connection no request
/// gets an `Accept-Encoding` header it did not ask for (that handler adds one to outbound requests).
final class SwitchableDecompressor: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart
    typealias InboundOut = HTTPClientResponsePart
    let slot: StateSlot
    private let inner = NIOHTTPResponseDecompressor(limit: .none)
    private var active = false

    init(slot: StateSlot) { self.slot = slot }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .head = unwrapInboundIn(data) { active = slot.state?.decode ?? false }
        if active {
            inner.channelRead(context: context, data: data)
        } else {
            context.fireChannelRead(data)
        }
    }
}

/// Collects the (decoded) response into the current exchange.
final class ResponseCollector: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTPClientResponsePart
    let slot: StateSlot

    init(slot: StateSlot) { self.slot = slot }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard let state = slot.state else {
            // Bytes nobody asked for (on an idle pooled connection): the connection cannot be trusted.
            context.close(promise: nil)
            return
        }
        switch unwrapInboundIn(data) {
        case .head(let head):
            // 1xx interim responses (100 Continue, 103 Early Hints) are skipped.
            if head.status.code >= 100 && head.status.code < 200 && head.status.code != 101 { return }
            state.receivedHead(head)
        case .body(let b):
            state.receivedBody(b)
        case .end:
            if state.responseHead != nil { state.succeed() }
        }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        slot.state?.fail(ConnectionObserver.map(error))
        context.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        slot.state?.fail(TransportError(.connectionClosed, "the connection closed before the response was complete"))
        context.fireChannelInactive()
    }
}

/// Watches connection-level HTTP/2 frames for GOAWAY.
final class HTTP2ConnectionWatcher: ChannelInboundHandler, RemovableChannelHandler {
    typealias InboundIn = HTTP2Frame
    let core: ConnectionCore

    init(core: ConnectionCore) { self.core = core }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if case .goAway = unwrapInboundIn(data).payload, let notify = core.onGoAway {
            core.onGoAway = nil
            notify()
        }
    }
}

/// HTTP/2 stream codec: HTTP/1-style request parts out as HEADERS/DATA frames with the exact header list
/// recorded, and frames in as HTTP/1-style response parts (so decompression and collection are shared).
final class HTTP2StreamCodec: ChannelDuplexHandler, RemovableChannelHandler {
    typealias InboundIn = HTTP2Frame.FramePayload
    typealias InboundOut = HTTPClientResponsePart
    typealias OutboundIn = HTTPClientRequestPart
    typealias OutboundOut = HTTP2Frame.FramePayload

    let state: ExchangeState
    let scheme: String
    let authority: String
    /// The request has a body: HEADERS leave the stream open and the body follows as DATA frames.
    let hasBody: Bool
    private var headSeen = false

    init(state: ExchangeState, scheme: String, authority: String, hasBody: Bool) {
        self.state = state
        self.scheme = scheme
        self.authority = authority
        self.hasBody = hasBody
    }

    /// Hop-by-hop headers that HTTP/2 forbids (RFC 9113 section 8.2.2).
    static let connectionHeaders: Set<String> = ["connection", "keep-alive", "proxy-connection", "transfer-encoding", "upgrade", "host"]

    /// The HTTP/2 header list for an HTTP/1-style head: pseudo-headers first, names lower-cased.
    static func headerList(for head: HTTPRequestHead, scheme: String, authority: String) -> [HTTPHeader] {
        let host = head.headers.first(name: "Host") ?? authority
        var out = [HTTPHeader(":method", head.method.rawValue), HTTPHeader(":scheme", scheme),
                   HTTPHeader(":authority", host), HTTPHeader(":path", head.uri)]
        for h in head.headers {
            let name = h.name.lowercased()
            if connectionHeaders.contains(name) { continue }
            if name == "te" && h.value.lowercased() != "trailers" { continue }
            out.append(HTTPHeader(name, h.value))
        }
        return out
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        switch unwrapOutboundIn(data) {
        case .head(let head):
            let list = Self.headerList(for: head, scheme: scheme, authority: authority)
            let hpack = HPACKHeaders(list.map { ($0.name, $0.value) })
            state.sent = SentRequest(method: head.method.rawValue, url: state.url, httpVersion: "HTTP/2", headers: list, head: nil,
                                     body: Data())
            context.write(wrapOutboundOut(.headers(.init(headers: hpack, endStream: !hasBody))), promise: promise)
        case .body(.byteBuffer(let b)):
            // Flow control and frame size limits are applied by the HTTP/2 handler; the promise completes when the
            // frame went out, which paces a streamed body.
            state.recordSentBody(b.readableBytesView)
            context.write(wrapOutboundOut(.data(.init(data: .byteBuffer(b), endStream: false))), promise: promise)
        case .body(.fileRegion):
            promise?.fail(TransportError(.protocolError, "file regions are not used"))
        case .end:
            if hasBody {
                context.write(wrapOutboundOut(.data(.init(data: .byteBuffer(ByteBuffer()), endStream: true))), promise: promise)
            } else {
                promise?.succeed(())
            }
            state.markRequestSent()
            if let s = state.sent { state.onEvent(.requestSent(s)) }
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        // The response's HEADERS (or an interim response) is the first response byte. Stream WINDOW_UPDATE frames,
        // which arrive while a body is being sent, are not response bytes.
        switch unwrapInboundIn(data) {
        case .headers(let h):
            state.markFirstByte()
            if !headSeen {
                guard let statusText = h.headers.first(name: ":status"), let code = Int(statusText) else {
                    context.fireErrorCaught(TransportError(.protocolError, "HTTP/2 response without :status"))
                    return
                }
                if code >= 100 && code < 200 { return }  // interim response
                headSeen = true
                var headers = HTTPHeaders()
                for (name, value, _) in h.headers where !name.hasPrefix(":") { headers.add(name: name, value: value) }
                context.fireChannelRead(wrapInboundOut(.head(HTTPResponseHead(version: .http2, status: .init(statusCode: code), headers: headers))))
            }
            if h.endStream { context.fireChannelRead(wrapInboundOut(.end(nil))) }
        case .data(let d):
            state.markFirstByte()
            if case .byteBuffer(let b) = d.data, b.readableBytes > 0 { context.fireChannelRead(wrapInboundOut(.body(b))) }
            if d.endStream { context.fireChannelRead(wrapInboundOut(.end(nil))) }
        case .rstStream(let code):
            state.markFirstByte()
            context.fireErrorCaught(TransportError(.protocolError, "the server reset the HTTP/2 stream (\(code))"))
        default:
            break
        }
    }
}
