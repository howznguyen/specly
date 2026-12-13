import Foundation
import SpeclyOpenAPI
import Testing

/// Opt-in smoke test against worker-0's dev auth server (`specly dev-auth-server --port 18090`, GET requests only):
/// `SPECLY_LIVE_AUTH=http://127.0.0.1:18090 swift test --filter liveAuth`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SPECLY_LIVE_AUTH"] != nil))
func liveAuth() async throws {
    let base = try #require(URL(string: ProcessInfo.processInfo.environment["SPECLY_LIVE_AUTH"] ?? ""))
    let privateURL = base.appendingPathComponent("private/openapi.json")
    let origin = SpecCredentials.origin(of: privateURL)

    // 1. The protected spec without credentials: authRequired with a Basic challenge.
    let bare = await SpecDiscovery(fetcher: URLSessionFetcher()).fetchSpec(privateURL)
    print("[live auth] no credentials: \(bare.outcome.rawValue), challenges \(bare.authRequired?.challenges ?? [])")
    #expect(bare.outcome == .authRequired)
    #expect(bare.authRequired?.challenges.first?.kind == .basic)

    // 2. Wrong, then right credentials.
    let wrong = await SpecDiscovery(fetcher: URLSessionFetcher(), credentials: [origin: .basic(username: "spec", password: "nope")])
        .fetchSpec(privateURL)
    print("[live auth] wrong password: \(wrong.outcome.rawValue), rejected \(wrong.authRequired?.credentialsRejected ?? false)")
    #expect(wrong.authRequired?.credentialsRejected == true)
    let good = await SpecDiscovery(fetcher: URLSessionFetcher(), credentials: [origin: .basic(username: "spec", password: "spec-pass")])
        .fetchSpec(privateURL)
    print("[live auth] spec-pass: \(good.outcome.rawValue) \(good.spec?.spec.title ?? "")")
    let parsed = try #require(good.spec)

    // 3. What the spec says about auth.
    let suggestions = AuthAdvisor.suggestions(for: parsed)
    print("[live auth] schemes: " + suggestions.schemes.map { "\($0.schemeKey)=\($0.kind.rawValue)" }.joined(separator: ", "))
    print("[live auth] logins: " + suggestions.logins.map { "\($0.method.rawValue.uppercased()) \($0.path) \($0.tokenPaths) \($0.reasons.map(\.rawValue))" }.joined(separator: "; "))
    for proposal in AuthProposals.make(for: parsed) {
        print("[live auth] proposal \(proposal.id) ready=\(proposal.ready) vars=\(proposal.variables.map(\.name)) \(proposal.auth)")
    }

    // 4. OIDC discovery on the same server.
    let oidc = await OIDCDiscovery(fetcher: URLSessionFetcher()).discover(base)
    print("[live auth] oidc: \(oidc.outcome.rawValue) token \(oidc.configuration?.tokenEndpoint ?? "-") grants \(oidc.configuration?.grantTypesSupported ?? []) problems \(oidc.problems)")
    #expect(oidc.configuration?.tokenEndpoint != nil)
}
