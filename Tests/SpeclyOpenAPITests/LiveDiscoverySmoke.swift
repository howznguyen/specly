import Foundation
import SpeclyOpenAPI
import Testing

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

/// Test-only fetcher over URLSession (the real transport lives in SpeclyHTTP, which this target must not use).
/// URLSession follows redirects itself, so hops do not show in the report here.
struct URLSessionFetcher: SpecFetcher {
    func fetch(_ request: FetchRequest) async throws -> FetchResponse {
        var urlRequest = URLRequest(url: request.url, timeoutInterval: 10)
        for header in request.headers { urlRequest.setValue(header.value, forHTTPHeaderField: header.name) }
        let (data, response) = try await URLSession.shared.data(for: urlRequest)
        let http = response as? HTTPURLResponse
        var headers: [String: String] = [:]
        for (key, value) in http?.allHeaderFields ?? [:] { headers["\(key)"] = "\(value)" }
        return FetchResponse(status: http?.statusCode ?? 0, headers: headers, body: data)
    }
}

/// Opt-in smoke test against a real server: `SPECLY_LIVE_DISCOVERY=https://petstore.swagger.io/ swift test --filter liveDiscovery`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SPECLY_LIVE_DISCOVERY"] != nil))
func liveDiscovery() async throws {
    let base = try #require(URL(string: ProcessInfo.processInfo.environment["SPECLY_LIVE_DISCOVERY"] ?? ""))
    let clock = ContinuousClock()
    var result: DiscoveryResult?
    let elapsed = await clock.measure { result = await SpecDiscovery(fetcher: URLSessionFetcher()).discover(from: base) }
    let found = try #require(result)
    print("[live] \(base) -> \(found.outcome.rawValue) \(found.specURL?.absoluteString ?? "-") in \(elapsed)")
    for attempt in found.attempts {
        print("[live]   \(attempt.result.rawValue) \(attempt.status.map(String.init) ?? "-") \(attempt.elapsedMs.map { "\($0) ms" } ?? "-") \(attempt.url) \(attempt.detail ?? "")")
    }
    #expect(found.outcome == .found)
}
