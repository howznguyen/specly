import Foundation

/// Guard that prevents autonomous AI agents from sending state-mutating HTTP requests to
/// production environments unless the human operator explicitly enables `--allow-prod-writes`.
public enum ProductionWriteGuard: Sendable {
    public enum EnvironmentClassification: String, Codable, Equatable, Sendable {
        case local
        case staging
        case production
    }

    public enum Decision: Equatable, Sendable {
        case allowed
        case blocked(reason: String)
    }

    private static let writeMethods: Set<String> = ["POST", "PUT", "PATCH", "DELETE"]
    private static let stagingKeywords = ["staging", "stage", "dev", "test", "sandbox", "qa", "preview"]

    public static func isWriteMethod(_ method: String) -> Bool {
        writeMethods.contains(method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased())
    }

    /// Classifies an environment by its name (if provided) and target URL host.
    ///
    /// Matches the Mac app's `EnvironmentKind` heuristic:
    /// - Environment names containing `prod` are always `.production`.
    /// - Loopback and private IPv4/IPv6 addresses are `.local`.
    /// - Hosts or environment names containing staging/dev/test/sandbox/qa/preview are `.staging`.
    /// - Anything else defaults to `.production` (safe by default).
    public static func classify(environmentName: String?, url: String?) -> EnvironmentClassification {
        if let env = environmentName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !env.isEmpty {
            if env.contains("prod") { return .production }
            if env.contains("local") { return .local }
            if stagingKeywords.contains(where: { env.contains($0) }) { return .staging }
        }
        guard let url, !url.isEmpty else {
            return .staging
        }
        let host = (URL(string: url)?.host ?? url).lowercased()
        if host == "localhost"
            || host.hasSuffix(".local")
            || host.hasSuffix(".localhost")
            || host == "::1"
            || isPrivateIPv4(host)
        {
            return .local
        }
        if stagingKeywords.contains(where: { host.contains($0) }) {
            return .staging
        }
        return .production
    }

    /// Evaluates whether a request may be sent under the current MCP safety policy.
    public static func evaluate(
        method: String,
        url: String,
        environmentName: String?,
        allowProductionWrites: Bool
    ) -> Decision {
        let upper = method.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard isWriteMethod(upper) else { return .allowed }
        let kind = classify(environmentName: environmentName, url: url)
        guard kind == .production else { return .allowed }
        if allowProductionWrites { return .allowed }

        let target = environmentName.map { "environment '\($0)'" } ?? "target URL"
        return .blocked(
            reason: "Blocked \(upper) request to production (\(target)). Specly MCP blocks write requests (POST/PUT/PATCH/DELETE) against production by default to protect live data. Target a local/staging environment, or start the MCP server with --allow-prod-writes if you intentionally want AI agents to mutate production."
        )
    }

    /// 127/8, 10/8, 172.16/12, 192.168/16 and 100.64/10 (CGNAT / Tailscale).
    private static func isPrivateIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".").compactMap { Int($0) }
        guard parts.count == 4 else { return false }
        switch (parts[0], parts[1]) {
        case (127, _), (10, _), (192, 168): return true
        case (172, 16...31): return true
        case (100, 64...127): return true
        default: return false
        }
    }
}
