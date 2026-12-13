import AppKit

/// What kind of server a base URL or environment points at, so the toolbar picker can carry a
/// colour dot: production stands out at a glance.
enum EnvironmentKind: Sendable {
    case local, staging, production

    /// Guesses from a base URL: loopback and private addresses are local, hosts that name a
    /// test stage are staging, anything else is treated as production (the safe assumption).
    init(baseURL: String) {
        let host = (URL(string: baseURL)?.host ?? baseURL).lowercased()
        if host == "localhost" || host.hasSuffix(".local") || host.hasSuffix(".localhost") || Self.isPrivateIPv4(host) || host == "::1" {
            self = .local
        } else if ["staging", "stage", "dev", "test", "sandbox", "qa", "preview"].contains(where: { host.contains($0) }) {
            self = .staging
        } else {
            self = .production
        }
    }

    /// Mock environments are named `local`, `staging`, `production`.
    init(name: String, isProduction: Bool) {
        if isProduction { self = .production } else if name.lowercased().contains("local") { self = .local } else { self = .staging }
    }

    var title: String {
        switch self {
        case .local: String(localized: "Local")
        case .staging: String(localized: "Staging")
        case .production: String(localized: "Production")
        }
    }

    var color: NSColor {
        switch self {
        case .local: Palette.ok.nsColor
        case .staging: Palette.warn.nsColor
        case .production: Palette.bad.nsColor
        }
    }

    /// A small filled dot for menu items and the pop-up button.
    @MainActor var dot: NSImage {
        let color = self.color
        let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in
            color.setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2)).fill()
            return true
        }
        image.accessibilityDescription = title
        return image
    }

    /// 127/8, 10/8, 172.16/12, 192.168/16 and 100.64/10 (CGNAT, used by Tailscale).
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
