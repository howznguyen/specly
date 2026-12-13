import Foundation

/// A GET request discovery wants made.
public struct FetchRequest: Sendable, Equatable {
    public var url: URL
    /// Request headers, in order. Discovery sends an `Accept` that asks for JSON or YAML (Supabase needs `application/openapi+json`).
    public var headers: [HTTPHeader]

    public init(url: URL, headers: [HTTPHeader] = []) {
        self.url = url
        self.headers = headers
    }

    /// Headers from a dictionary, sorted by name so the order is stable.
    public init(url: URL, headers: [String: String]) {
        self.init(url: url, headers: headers.sorted { $0.key < $1.key }.map { HTTPHeader($0.key, $0.value) })
    }
}

/// What came back for a ``FetchRequest``.
public struct FetchResponse: Sendable, Equatable {
    public var status: Int
    /// Response headers as received (order and repeats kept); discovery looks names up case-insensitively.
    public var headers: [HTTPHeader]
    public var body: Data

    public init(status: Int, headers: [HTTPHeader] = [], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// Headers from a dictionary, sorted by name so the order is stable.
    public init(status: Int, headers: [String: String], body: Data = Data()) {
        self.init(status: status, headers: headers.sorted { $0.key < $1.key }.map { HTTPHeader($0.key, $0.value) }, body: body)
    }

    /// The first header with this name, compared case-insensitively.
    package func header(_ name: String) -> String? {
        headers.first(named: name)
    }
}

/// Fetches URLs for discovery. `SpeclyOpenAPI` does not depend on `SpeclyHTTP` (ARCHITECTURE.md rule 3),
/// so the caller plugs in a transport.
///
/// Implementations should not follow redirects: return the 3xx response with its `Location` and
/// discovery follows it and records each hop. Throw for network failures (refused, DNS, timeout).
/// Discovery runs several fetches at once (``DiscoveryOptions/maxConcurrentProbes``), so implementations must be
/// safe to call concurrently, should reuse connections per origin, and should stop when their task is cancelled.
public protocol SpecFetcher: Sendable {
    func fetch(_ request: FetchRequest) async throws -> FetchResponse
}
