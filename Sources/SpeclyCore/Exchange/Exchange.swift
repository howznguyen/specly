import Foundation

/// One header line. Order and case are kept exactly.
public struct HTTPHeader: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var value: String

    public init(_ name: String, _ value: String) {
        self.name = name
        self.value = value
    }
}

extension Array where Element == HTTPHeader {
    /// The first value for a header name, compared case-insensitively.
    public func first(named name: String) -> String? {
        first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// All values for a header name, compared case-insensitively.
    public func values(named name: String) -> [String] {
        filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }.map(\.value)
    }

    public func contains(named name: String) -> Bool { first(named: name) != nil }
}

/// A request with every template resolved, auth applied and disabled entries dropped: what a transport sends.
public struct ResolvedRequest: Codable, Equatable, Sendable {
    public var method: String
    /// The full URL including the query string.
    public var url: String
    /// Headers in the order given by the user (auth headers last). Transports add Host, Content-Length and defaults.
    public var headers: [HTTPHeader]
    /// The body. File paths stay relative to the collection root; transports take the root separately.
    public var body: Body

    public init(method: String, url: String, headers: [HTTPHeader] = [], body: Body = .none) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }
    enum CodingKeys: String, CodingKey { case method, url, headers, body }

    /// `headers` and `body` may be omitted (no headers, no body).
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        method = try c.decode(String.self, forKey: .method)
        url = try c.decode(String.self, forKey: .url)
        headers = try c.decodeIfPresent([HTTPHeader].self, forKey: .headers) ?? []
        body = try c.decodeIfPresent(Body.self, forKey: .body) ?? .none
    }
}

/// When each phase of one exchange (one hop) ended, in milliseconds since the hop started.
///
/// Every stored value is an offset from the same start, so a timeline is drawn directly from them; nil when
/// the phase did not happen (no TLS for `http://`; no DNS, connect or TLS on a reused connection, see
/// ``ResponseRecord/reused``). Marks never decrease in the order listed.
/// The JSON carries only the marks; durations are computed from them (``queue``, ``dns``, ``connect``, ``tls``, ``send``,
/// ``wait``, ``download``, ``total``).
public struct Timings: Codable, Equatable, Sendable {
    /// The send stopped waiting for a connection: it was queued behind the per-host connection limit, or
    /// waited for another send's connect to the same host. Absent when it did not wait (and in older JSON).
    public var dequeued: Double?
    /// Name resolution finished (an IP literal still resolves, in about 0 ms).
    public var dnsResolved: Double?
    /// TCP connection established.
    public var connected: Double?
    /// TLS handshake finished (and ALPN chose the protocol).
    public var tlsHandshakeDone: Double?
    /// The whole request (head and body) was handed to the connection. Nil when the response began first (the server
    /// answered before the whole body was sent).
    public var requestSent: Double?
    /// The first byte of the response arrived. Connection-level bytes (HTTP/2 SETTINGS) do not count.
    public var firstByte: Double?
    /// The response ended.
    public var completed: Double?

    public init(dequeued: Double? = nil, dnsResolved: Double? = nil, connected: Double? = nil, tlsHandshakeDone: Double? = nil,
                requestSent: Double? = nil, firstByte: Double? = nil, completed: Double? = nil) {
        self.dequeued = dequeued
        self.dnsResolved = dnsResolved
        self.connected = connected
        self.tlsHandshakeDone = tlsHandshakeDone
        self.requestSent = requestSent
        self.firstByte = firstByte
        self.completed = completed
    }

    private static func span(_ from: Double?, _ to: Double?) -> Double? {
        guard let from, let to else { return nil }
        return to - from
    }

    /// Time spent waiting for a connection: `dequeued` (nil when the send did not wait).
    public var queue: Double? { dequeued }
    /// Duration of name resolution: `dnsResolved - (dequeued ?? 0)`.
    public var dns: Double? { Self.span(dequeued ?? 0, dnsResolved) }
    /// Duration of the TCP connect: `connected - dnsResolved`.
    public var connect: Double? { Self.span(dnsResolved, connected) }
    /// Duration of the TLS handshake: `tlsHandshakeDone - connected`.
    public var tls: Double? { Self.span(connected, tlsHandshakeDone) }
    /// Time to hand over the request: `requestSent - (tlsHandshakeDone ?? connected ?? dequeued ?? 0)`.
    /// On a reused connection (no connect marks) it counts from the end of any queue wait, else the start of the hop.
    public var send: Double? { Self.span(tlsHandshakeDone ?? connected ?? dequeued ?? 0, requestSent) }
    /// Server time (time to first byte after sending): `firstByte - requestSent`.
    public var wait: Double? { Self.span(requestSent, firstByte) }
    /// Receiving the response: `completed - firstByte`.
    public var download: Double? { Self.span(firstByte, completed) }
    /// The whole hop: `completed`.
    public var total: Double? { completed }
}

/// The request exactly as it went on the wire.
public struct SentRequest: Codable, Equatable, Sendable {
    public var method: String
    public var url: String
    /// `HTTP/1.1` or `HTTP/2`.
    public var httpVersion: String
    /// For HTTP/1.1 the head lines in order; for HTTP/2 the header list in the HEADERS frame,
    /// pseudo-headers (`:method`, `:scheme`, `:authority`, `:path`) first.
    public var headers: [HTTPHeader]
    /// HTTP/1.1 only: the exact head bytes, request line to the blank line, as text.
    public var head: String?
    /// Body bytes sent: all of them, or the first `TransportOptions.sentBodyCaptureLimit` bytes of a larger body
    /// (see ``bodySize`` and ``bodyTruncated``).
    public var body: Data
    /// How many body bytes were sent. In JSON only when it differs from `body`'s length.
    public var bodySize: Int64

    /// ``body`` holds only the start of the body.
    public var bodyTruncated: Bool { Int64(body.count) < bodySize }

    public init(method: String, url: String, httpVersion: String, headers: [HTTPHeader], head: String?, body: Data,
                bodySize: Int64? = nil) {
        self.method = method
        self.url = url
        self.httpVersion = httpVersion
        self.headers = headers
        self.head = head
        self.body = body
        self.bodySize = bodySize ?? Int64(body.count)
    }

    enum CodingKeys: String, CodingKey { case method, url, httpVersion, headers, head, body, bodySize }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        method = try c.decode(String.self, forKey: .method)
        url = try c.decode(String.self, forKey: .url)
        httpVersion = try c.decode(String.self, forKey: .httpVersion)
        headers = try c.decode([HTTPHeader].self, forKey: .headers)
        head = try c.decodeIfPresent(String.self, forKey: .head)
        body = try c.decode(Data.self, forKey: .body)
        bodySize = try c.decodeIfPresent(Int64.self, forKey: .bodySize) ?? Int64(body.count)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(method, forKey: .method)
        try c.encode(url, forKey: .url)
        try c.encode(httpVersion, forKey: .httpVersion)
        try c.encode(headers, forKey: .headers)
        try c.encodeIfPresent(head, forKey: .head)
        try c.encode(body, forKey: .body)
        // Only when it says more than `body` does, so the JSON of a fully recorded body is unchanged.
        if bodyTruncated { try c.encode(bodySize, forKey: .bodySize) }
    }
}

/// A completed exchange: what was sent, what came back, and how long each phase took.
public struct ResponseRecord: Codable, Equatable, Sendable {
    public var status: Int
    public var reason: String
    /// `HTTP/1.1`, `HTTP/1.0` or `HTTP/2`.
    public var httpVersion: String
    /// The protocol agreed by TLS ALPN (`h2`, `http/1.1`), nil without TLS or ALPN.
    public var alpn: String?
    /// The peer address, for example `127.0.0.1:8080`.
    public var remoteAddress: String?
    public var sent: SentRequest
    /// Response headers in the order received.
    public var headers: [HTTPHeader]
    /// The body after content decoding (see ``contentEncoding``).
    public var body: Data
    /// The `Content-Encoding` that was decoded (`gzip`, `deflate`), nil when the body arrived as is.
    public var decodedContentEncoding: String?
    /// Body bytes as received on the wire, before decoding.
    public var wireBodySize: Int
    public var timings: Timings
    /// Earlier responses when redirects were followed, oldest first.
    public var redirects: [ResponseRecord]
    /// True when this hop ran on a connection kept open from an earlier exchange: its ``timings`` then have no
    /// `dnsResolved`, `connected` or `tlsHandshakeDone` marks.
    public var reused: Bool
    /// Identifies the connection within the process (same number = same connection), nil if unknown.
    public var connectionID: Int?

    public init(status: Int, reason: String, httpVersion: String, alpn: String?, remoteAddress: String?,
                sent: SentRequest, headers: [HTTPHeader], body: Data, decodedContentEncoding: String?,
                wireBodySize: Int, timings: Timings, redirects: [ResponseRecord] = [], reused: Bool = false,
                connectionID: Int? = nil) {
        self.reused = reused
        self.connectionID = connectionID
        self.status = status
        self.reason = reason
        self.httpVersion = httpVersion
        self.alpn = alpn
        self.remoteAddress = remoteAddress
        self.sent = sent
        self.headers = headers
        self.body = body
        self.decodedContentEncoding = decodedContentEncoding
        self.wireBodySize = wireBodySize
        self.timings = timings
        self.redirects = redirects
    }

    enum CodingKeys: String, CodingKey {
        case status, reason, httpVersion, alpn, remoteAddress, sent, headers, body, decodedContentEncoding,
             wireBodySize, timings, redirects, reused, connectionID
    }

    /// `reused` may be omitted (false), `connectionID` too.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = try c.decode(Int.self, forKey: .status)
        reason = try c.decode(String.self, forKey: .reason)
        httpVersion = try c.decode(String.self, forKey: .httpVersion)
        alpn = try c.decodeIfPresent(String.self, forKey: .alpn)
        remoteAddress = try c.decodeIfPresent(String.self, forKey: .remoteAddress)
        sent = try c.decode(SentRequest.self, forKey: .sent)
        headers = try c.decode([HTTPHeader].self, forKey: .headers)
        body = try c.decode(Data.self, forKey: .body)
        decodedContentEncoding = try c.decodeIfPresent(String.self, forKey: .decodedContentEncoding)
        wireBodySize = try c.decode(Int.self, forKey: .wireBodySize)
        timings = try c.decode(Timings.self, forKey: .timings)
        redirects = try c.decode([ResponseRecord].self, forKey: .redirects)
        reused = try c.decodeIfPresent(Bool.self, forKey: .reused) ?? false
        connectionID = try c.decodeIfPresent(Int.self, forKey: .connectionID)
    }
}
