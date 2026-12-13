import Foundation
import SpeclyCore
import SpeclyHTTP
import SpeclyOpenAPI

/// Discovery's `SpecFetcher` over `NIOHTTPTransport`.
///
/// `SpeclyOpenAPI` does not depend on `SpeclyHTTP`, so the app plugs the two together here. Each
/// fetch is reported as it starts and finishes, so the Open server sheet can show probe rows live;
/// discovery's own `attempts` (with accepted/rejected reasons) replace them when it returns.
struct NIOSpecFetcher: SpecFetcher {
    /// One fetch, as it happens.
    struct Event: Sendable {
        enum Phase: Sendable { case started, finished(status: Int), failed(String) }
        let url: URL
        let phase: Phase
        let ms: Int
    }

    let transport: NIOHTTPTransport
    let onEvent: @Sendable (Event) -> Void

    init(transport: NIOHTTPTransport = NIOHTTPTransport(), onEvent: @escaping @Sendable (Event) -> Void = { _ in }) {
        self.transport = transport
        self.onEvent = onEvent
    }

    func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        onEvent(Event(url: request.url, phase: .started, ms: 0))
        let clock = ContinuousClock()
        let start = clock.now
        let resolved = ResolvedRequest(
            method: "GET", url: request.url.absoluteString,
            headers: request.headers)
        do {
            // Discovery follows redirects itself and records each hop.
            let record = try await transport.send(
                resolved, options: TransportOptions(timeout: .seconds(15), connectTimeout: .seconds(8), followRedirects: false))
            onEvent(Event(url: request.url, phase: .finished(status: record.status), ms: Self.ms(since: start, clock)))
            return FetchResponse(status: record.status, headers: record.headers, body: record.body)
        } catch {
            onEvent(Event(url: request.url, phase: .failed(String(describing: error)), ms: Self.ms(since: start, clock)))
            throw error
        }
    }

    private static func ms(since start: ContinuousClock.Instant, _ clock: ContinuousClock) -> Int {
        let elapsed = clock.now - start
        return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
    }
}
