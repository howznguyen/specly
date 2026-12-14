// SpeclyHTTP: the HTTPTransport protocol and its SwiftNIO implementation.
import Foundation
import SpeclyCore

/// Sends a resolved request and reports everything about the exchange.
///
/// Implementations report the request exactly as written to the wire, the response as received,
/// and phase timings. Cancel by cancelling the calling task.
///
/// Streaming protocols fit the same shape later: SSE is a response whose ``TransportEvent/bodyChunk(_:)``
/// events are parsed as they arrive, and WebSocket becomes a sibling protocol that returns the handshake
/// ``ResponseRecord`` plus an `AsyncThrowingStream` of frames, reusing the same connection setup.
public protocol HTTPTransport: Sendable {
    /// Sends `request`, following redirects only when ``TransportOptions/followRedirects`` is set.
    /// - Parameter onEvent: Called for each progress event, on an arbitrary thread, in order.
    func send(_ request: ResolvedRequest, options: TransportOptions,
              onEvent: @escaping @Sendable (TransportEvent) -> Void) async throws -> ResponseRecord
}

extension HTTPTransport {
    /// Sends without observing progress.
    public func send(_ request: ResolvedRequest, options: TransportOptions = TransportOptions()) async throws -> ResponseRecord {
        try await send(request, options: options, onEvent: { _ in })
    }

    /// The exchange as a stream of events ending with ``TransportEvent/completed(_:)``.
    /// Cancelling the consuming task (or dropping the stream) cancels the request.
    public func events(for request: ResolvedRequest, options: TransportOptions = TransportOptions()) -> AsyncThrowingStream<TransportEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let record = try await self.send(request, options: options) { continuation.yield($0) }
                    continuation.yield(.completed(record))
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Which HTTP versions a transport may use.
public enum HTTPVersionPreference: String, Codable, Sendable {
    /// HTTP/2 when the server offers it through TLS ALPN, else HTTP/1.1. Plain `http://` is always HTTP/1.1.
    case automatic
    /// Never offer HTTP/2.
    case http1Only
}

/// Per-request transport settings.
public struct TransportOptions: Sendable {
    /// Limit for the whole send, redirects included. Nil waits forever.
    public var timeout: Duration?
    /// Limit for the TCP connect of each hop.
    public var connectTimeout: Duration
    /// Accept any server certificate (self-signed, expired, wrong host). Off by default.
    public var allowInsecureTLS: Bool
    public var httpVersion: HTTPVersionPreference
    /// Off by default so the response shown is the one the server sent (see the worker report).
    public var followRedirects: Bool
    public var maxRedirects: Int
    /// Decode `gzip` and `deflate` bodies (brotli is not available; such bodies are returned as received).
    public var decompress: Bool
    /// Add `User-Agent`, `Accept` and `Accept-Encoding` when the request does not set them.
    public var addDefaultHeaders: Bool
    public var userAgent: String
    /// Cookies to send and to update from `Set-Cookie`. Use one jar per identity.
    public var cookieJar: CookieJar?
    /// Directory that body file paths are relative to (the collection root).
    public var fileRoot: URL?
    /// Fixed multipart boundary (tests); random when nil.
    public var multipartBoundary: String?
    /// How many body bytes ``SentRequest/body`` keeps; the rest is sent but not recorded (``SentRequest/bodySize``).
    public var sentBodyCaptureLimit: Int
    /// Responses larger than this (after decoding) fail with ``TransportError/Code/bodyTooLarge``.
    public var maxBodySize: Int
    /// Reuse a pooled connection when one fits, and keep this one for later. Off: open a fresh connection
    /// and close it afterwards (for debugging connect and TLS, or a server that misbehaves on keep-alive).
    public var reuseConnections: Bool
    /// The identity (account) this request runs as. Connections are never shared across identities
    /// (nor across cookie jars).
    public var identity: String?
    /// Outgoing HTTP/HTTPS or SOCKS5 proxy configuration (with bypass hosts). Default `.none`.
    public var proxy: ProxyConfiguration
    /// Per-host client certificate (mTLS) and custom CA bundle configurations.
    public var clientCertificates: [ClientCertificateConfig]

    public init(timeout: Duration? = .seconds(30), connectTimeout: Duration = .seconds(10), allowInsecureTLS: Bool = false,
                httpVersion: HTTPVersionPreference = .automatic, followRedirects: Bool = false, maxRedirects: Int = 10,
                decompress: Bool = true, addDefaultHeaders: Bool = true, userAgent: String = TransportOptions.defaultUserAgent,
                cookieJar: CookieJar? = nil, fileRoot: URL? = nil, multipartBoundary: String? = nil,
                maxBodySize: Int = 256 << 20, reuseConnections: Bool = true, identity: String? = nil,
                sentBodyCaptureLimit: Int = 1 << 20, proxy: ProxyConfiguration = .none,
                clientCertificates: [ClientCertificateConfig] = []) {
        self.sentBodyCaptureLimit = sentBodyCaptureLimit
        self.reuseConnections = reuseConnections
        self.identity = identity
        self.proxy = proxy
        self.clientCertificates = clientCertificates
        self.timeout = timeout
        self.connectTimeout = connectTimeout
        self.allowInsecureTLS = allowInsecureTLS
        self.httpVersion = httpVersion
        self.followRedirects = followRedirects
        self.maxRedirects = maxRedirects
        self.decompress = decompress
        self.addDefaultHeaders = addDefaultHeaders
        self.userAgent = userAgent
        self.cookieJar = cookieJar
        self.fileRoot = fileRoot
        self.multipartBoundary = multipartBoundary
        self.maxBodySize = maxBodySize
    }

    public static let defaultUserAgent = "Specly/0.1"
}

/// Progress of one exchange, in order. With redirects followed, the phases repeat per hop.
public enum TransportEvent: Sendable {
    case dnsResolved(address: String)
    case connected
    /// The hop runs on an already open connection (no DNS, connect or TLS phases follow).
    case connectionReused(id: Int)
    case tlsHandshakeDone(alpn: String?)
    case requestSent(SentRequest)
    case responseHead(status: Int, headers: [HTTPHeader])
    case bodyChunk(Data)
    /// Request body bytes handed to the connection so far. Per hop (and per attempt): first `sent` 0, then at most
    /// every 50 ms or 1% of the total, and always a last one with `sent == total`. Only for requests with a body.
    case uploadProgress(UploadProgress)
    /// A redirect response that is being followed.
    case redirect(ResponseRecord)
    /// Only from ``HTTPTransport/events(for:options:)``: the final response.
    case completed(ResponseRecord)

    /// The core API phase this event marks, if any.
    public var phase: RequestPhase? {
        switch self {
        case .dnsResolved: .dnsResolved
        case .connected: .connected
        case .tlsHandshakeDone: .tlsHandshakeDone
        case .requestSent: .requestSent
        case .responseHead: .firstByte
        case .bodyChunk: .receivingBody
        case .redirect, .completed, .connectionReused, .uploadProgress: nil
        }
    }
}

/// One header a transport will write, and where it comes from.
public struct PlannedHeader: Equatable, Sendable {
    public enum Origin: Equatable, Sendable {
        /// `Host`, from the URL.
        case host
        /// The request's own header at this index (its user, spec and auth headers).
        case request(Int)
        /// Defaults added when the request sets none (``TransportOptions/addDefaultHeaders``).
        case userAgent, accept, acceptEncoding
        /// `Cookie` from the cookie jar (the request has no `Cookie` header).
        case cookieJar
        /// `Content-Type` of the body encoder.
        case contentType
        /// `Content-Length` of the body.
        case contentLength
    }

    public var header: HTTPHeader
    public var origin: Origin
    /// For the request's own `Cookie` header: the jar cookies appended to it (`name=value`).
    public var appendedCookies: [String]

    public init(_ header: HTTPHeader, _ origin: Origin, appendedCookies: [String] = []) {
        self.header = header
        self.origin = origin
        self.appendedCookies = appendedCookies
    }
}

/// How much of a request body has been sent.
public struct UploadProgress: Equatable, Sendable {
    /// Body bytes handed to the connection.
    public var sent: Int64
    /// The body's length (its `Content-Length`); nil when it is not known up front.
    public var total: Int64?

    public init(sent: Int64, total: Int64?) {
        self.sent = sent
        self.total = total
    }

    /// `sent / total` in 0...1, nil when the total is unknown. An empty body is complete.
    public var fraction: Double? {
        guard let total else { return nil }
        return total == 0 ? 1 : Double(sent) / Double(total)
    }
}

/// Why an exchange failed.
public struct TransportError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Code: String, Codable, Sendable {
        case invalidURL
        case unsupportedScheme
        case invalidHeader
        /// A relative body file path with no ``TransportOptions/fileRoot`` to resolve it against.
        case bodyFile
        /// A body file does not exist (or no file was chosen: an empty path).
        case bodyFileMissing
        /// A body file path names a directory.
        case bodyFileIsDirectory
        /// A body file exists but cannot be opened or read.
        case bodyFileUnreadable
        /// A body file got shorter while it was being sent; the request was aborted.
        case bodyFileChanged
        /// GraphQL variables text is not a valid JSON object.
        case invalidGraphQLVariables
        case dns
        case connect
        case tlsCertificate
        case tls
        case timeout
        case cancelled
        case connectionClosed
        case protocolError
        case tooManyRedirects
        case bodyTooLarge
        case decompression
    }

    public var code: Code
    public var message: String
    /// For the `bodyFile*` codes: the file path as written in the request.
    public var path: String?
    /// For ``Code/invalidHeader``: what is wrong with which header (the same issue the headers table shows).
    public var headerIssue: HeaderIssue?
    /// Internal: a reused connection failed before any response byte, so a fresh connection may be tried.
    var isStaleConnection = false

    public init(_ code: Code, _ message: String, path: String? = nil) {
        self.code = code
        self.message = message
        self.path = path
    }

    public var description: String { "\(code.rawValue): \(message)" }

    /// The language-neutral shape for the core API.
    public var info: CoreErrorInfo { CoreErrorInfo(code: code.rawValue, message: message) }
}
