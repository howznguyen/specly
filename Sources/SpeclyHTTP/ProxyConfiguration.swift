import Foundation

/// Outgoing network proxy settings (HTTP/HTTPS proxy or SOCKS5 proxy) with host bypass rules.
public struct ProxyConfiguration: Codable, Equatable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public enum Mode: Codable, Equatable, Hashable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        case none
        case http(host: String, port: Int, username: String? = nil, password: String? = nil, useTLS: Bool = false)
        case socks5(host: String, port: Int, username: String? = nil, password: String? = nil)

        public var description: String {
            switch self {
            case .none:
                return "none"
            case let .http(host, port, username, password, useTLS):
                let scheme = useTLS ? "https" : "http"
                let auth = (username?.isEmpty == false || password?.isEmpty == false) ? "<redacted>@" : ""
                return "\(scheme)://\(auth)\(host):\(port)"
            case let .socks5(host, port, username, password):
                let auth = (username?.isEmpty == false || password?.isEmpty == false) ? "<redacted>@" : ""
                return "socks5://\(auth)\(host):\(port)"
            }
        }

        public var debugDescription: String { description }
    }

    public var mode: Mode
    /// Hosts that bypass the proxy: exact host (`localhost`, `127.0.0.1`), domain suffix (`.internal.corp`),
    /// wildcard (`*.local`), or `*` for all hosts.
    public var bypassHosts: [String]

    public init(mode: Mode = .none, bypassHosts: [String] = []) {
        self.mode = mode
        self.bypassHosts = bypassHosts
    }

    public static let none = ProxyConfiguration(mode: .none, bypassHosts: [])

    public static func http(
        host: String,
        port: Int,
        username: String? = nil,
        password: String? = nil,
        useTLS: Bool = false,
        bypassHosts: [String] = []
    ) -> ProxyConfiguration {
        ProxyConfiguration(
            mode: .http(host: host, port: port, username: username, password: password, useTLS: useTLS),
            bypassHosts: bypassHosts
        )
    }

    public static func socks5(
        host: String,
        port: Int,
        username: String? = nil,
        password: String? = nil,
        bypassHosts: [String] = []
    ) -> ProxyConfiguration {
        ProxyConfiguration(
            mode: .socks5(host: host, port: port, username: username, password: password),
            bypassHosts: bypassHosts
        )
    }

    /// True when requests to `host` (and optional `port`) should connect directly instead of through the proxy.
    public func shouldBypass(host: String, port: Int? = nil) -> Bool {
        let normalizedHost = Self.normalizeHost(host)
        guard !normalizedHost.isEmpty else { return false }
        for rawPattern in bypassHosts {
            let trimmed = rawPattern.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else { continue }
            if trimmed == "*" { return true }

            let patternHost: String
            let patternPort: Int?
            if let split = Self.splitHostPort(trimmed) {
                patternHost = Self.normalizeHost(split.host)
                patternPort = split.port
            } else {
                patternHost = Self.normalizeHost(trimmed)
                patternPort = nil
            }
            if let patternPort, let port, patternPort != port {
                continue
            }
            if Self.hostMatches(normalizedHost, pattern: patternHost) {
                return true
            }
        }
        return false
    }

    /// The proxy mode that applies to a given target host/port (returns `.none` if disabled or bypassed).
    public func activeMode(forHost host: String, port: Int? = nil) -> Mode {
        switch mode {
        case .none:
            return .none
        case .http(let proxyHost, let proxyPort, _, _, _) where proxyHost.trimmingCharacters(in: .whitespaces).isEmpty || proxyPort <= 0:
            return .none
        case .socks5(let proxyHost, let proxyPort, _, _) where proxyHost.trimmingCharacters(in: .whitespaces).isEmpty || proxyPort <= 0:
            return .none
        default:
            return shouldBypass(host: host, port: port) ? .none : mode
        }
    }

    public var description: String {
        if bypassHosts.isEmpty { return "ProxyConfiguration(\(mode))" }
        return "ProxyConfiguration(\(mode), bypass: \(bypassHosts.joined(separator: ", ")))"
    }

    public var debugDescription: String { description }

    /// Parses comma/newline/semicolon-separated bypass host text into normalized patterns.
    public static func parseBypassHosts(_ text: String) -> [String] {
        text
            .split { $0 == "," || $0 == "\n" || $0 == ";" }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func normalizeHost(_ host: String) -> String {
        var h = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if h.hasPrefix("[") && h.hasSuffix("]") {
            h = String(h.dropFirst().dropLast())
        }
        return h
    }

    static func hostMatches(_ host: String, pattern: String) -> Bool {
        if pattern == "*" { return true }
        if host == pattern { return true }
        if pattern.hasPrefix("*.") {
            let suffix = String(pattern.dropFirst(2))
            guard !suffix.isEmpty else { return false }
            return host.hasSuffix("." + suffix)
        }
        if pattern.hasPrefix(".") {
            let suffix = String(pattern.dropFirst(1))
            guard !suffix.isEmpty else { return false }
            return host == suffix || host.hasSuffix("." + suffix)
        }
        return false
    }

    private static func splitHostPort(_ value: String) -> (host: String, port: Int)? {
        if value.hasPrefix("[") {
            guard let close = value.firstIndex(of: "]") else { return nil }
            let after = value[value.index(after: close)...]
            guard after.hasPrefix(":"), let port = Int(after.dropFirst()) else { return nil }
            return (String(value[...close]), port)
        }
        // Only treat `:` as host:port when there is exactly one colon (not raw IPv6).
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, let port = Int(parts[1]) else { return nil }
        return (String(parts[0]), port)
    }
}
