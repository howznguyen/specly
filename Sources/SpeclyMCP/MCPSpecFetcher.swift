import Foundation
import SpeclyCore
import SpeclyHTTP
import SpeclyOpenAPI

/// Bridges `SpeclyOpenAPI.SpecFetcher` to `SpeclyHTTP.HTTPTransport` inside `SpeclyMCP`.
///
/// Keeps `SpeclyHTTP` and `SpeclyOpenAPI` decoupled per ARCHITECTURE.md rule 3.
public struct MCPSpecFetcher: SpecFetcher, Sendable {
    public let transport: any HTTPTransport
    public let timeout: Duration
    public let connectTimeout: Duration

    public init(
        transport: any HTTPTransport,
        timeout: Duration = .seconds(15),
        connectTimeout: Duration = .seconds(8)
    ) {
        self.transport = transport
        self.timeout = timeout
        self.connectTimeout = connectTimeout
    }

    public func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        let resolved = ResolvedRequest(
            method: "GET",
            url: request.url.absoluteString,
            headers: request.headers
        )
        let record = try await transport.send(
            resolved,
            options: TransportOptions(
                timeout: timeout,
                connectTimeout: connectTimeout,
                followRedirects: false
            )
        )
        return FetchResponse(status: record.status, headers: record.headers, body: record.body)
    }
}
