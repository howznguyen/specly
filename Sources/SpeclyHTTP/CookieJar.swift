import Foundation

/// One stored cookie (RFC 6265 section 5.3 storage model).
public struct Cookie: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var value: String
    /// Lower-case, without a leading dot.
    public var domain: String
    /// True when the cookie had no `Domain` attribute: sent only to exactly this host.
    public var hostOnly: Bool
    public var path: String
    /// Nil for session cookies.
    public var expires: Date?
    public var secure: Bool
    /// Kept so scripts can be denied access later; does not change what HTTP sends.
    public var httpOnly: Bool
    /// `Strict`, `Lax` or `None` as given; stored only.
    public var sameSite: String?
    public var created: Date

    public init(name: String, value: String, domain: String, hostOnly: Bool, path: String, expires: Date? = nil,
                secure: Bool = false, httpOnly: Bool = false, sameSite: String? = nil, created: Date) {
        self.name = name
        self.value = value
        self.domain = domain
        self.hostOnly = hostOnly
        self.path = path
        self.expires = expires
        self.secure = secure
        self.httpOnly = httpOnly
        self.sameSite = sameSite
        self.created = created
    }
}

/// A cookie jar implementing the basics of RFC 6265: domain and path matching, host-only cookies,
/// `Secure`, expiry through `Max-Age` (wins) or `Expires`, replacement and deletion.
///
/// Not implemented: the public suffix list (a server can set a cookie for `com`), SameSite enforcement,
/// and per-jar size limits. Thread-safe.
public final class CookieJar: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(cookie: Cookie, seq: Int)] = []
    private var nextSeq = 0
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    /// All cookies that have not expired, in storage order.
    public var cookies: [Cookie] {
        lock.withLock {
            purgeExpired(at: now())
            return stored.map(\.cookie)
        }
    }

    /// Returns all non-expired cookies currently in the jar.
    public func allCookies() -> [Cookie] {
        cookies
    }

    /// Returns all non-expired cookies stored for `domain` (case-insensitive, leading dot ignored).
    public func cookies(forDomain domain: String) -> [Cookie] {
        let normalized = Self.normalizeDomain(domain)
        return lock.withLock {
            purgeExpired(at: now())
            return stored.map(\.cookie).filter { $0.domain == normalized }
        }
    }

    /// Inserts or replaces a single cookie by `(name, domain, path)` and purges expired cookies.
    public func upsert(_ cookie: Cookie) {
        var normalized = cookie
        normalized.domain = Self.normalizeDomain(cookie.domain)
        if normalized.path.isEmpty { normalized.path = "/" }
        lock.withLock {
            if let i = stored.firstIndex(where: {
                $0.cookie.name == normalized.name
                    && $0.cookie.domain == normalized.domain
                    && $0.cookie.path == normalized.path
            }) {
                normalized.created = stored[i].cookie.created
                stored[i].cookie = normalized
            } else {
                stored.append((normalized, nextSeq))
                nextSeq += 1
            }
            purgeExpired(at: now())
        }
    }

    /// Deletes the cookie matching `name`, `domain`, and `path`.
    public func delete(name: String, domain: String, path: String) {
        let normalizedDomain = Self.normalizeDomain(domain)
        let normalizedPath = path.isEmpty ? "/" : path
        lock.withLock {
            stored.removeAll {
                $0.cookie.name == name
                    && $0.cookie.domain == normalizedDomain
                    && $0.cookie.path == normalizedPath
            }
        }
    }

    /// Removes every cookie belonging to `domain` (case-insensitive, leading dot ignored).
    public func clearDomain(_ domain: String) {
        let normalized = Self.normalizeDomain(domain)
        lock.withLock {
            stored.removeAll { $0.cookie.domain == normalized }
        }
    }

    /// Removes every cookie from the jar.
    public func clearAll() {
        removeAll()
    }

    public func removeAll() {
        lock.withLock { stored.removeAll() }
    }

    private static func normalizeDomain(_ raw: String) -> String {
        var d = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while d.hasPrefix(".") { d.removeFirst() }
        return d
    }

    /// Stores every `Set-Cookie` value from a response to `url`.
    public func store(setCookieHeaders values: [String], from url: URL) {
        for v in values { store(setCookie: v, from: url) }
    }

    /// Parses one `Set-Cookie` value (RFC 6265 section 5.2) and stores it (section 5.3). Invalid cookies are ignored.
    public func store(setCookie header: String, from url: URL) {
        guard let host = url.host?.lowercased(), !host.isEmpty else { return }
        let at = now()
        let parts = header.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        guard let pair = parts.first, let eq = pair.firstIndex(of: "=") else { return }
        let name = pair[..<eq].trimmingCharacters(in: .whitespaces)
        let value = pair[pair.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }

        var expires: Date?
        var maxAge: Date?
        var domainAttr: String?
        var path: String?
        var secure = false
        var httpOnly = false
        var sameSite: String?
        for raw in parts.dropFirst() {
            let attr: String
            let attrValue: String
            if let i = raw.firstIndex(of: "=") {
                attr = raw[..<i].trimmingCharacters(in: .whitespaces).lowercased()
                attrValue = raw[raw.index(after: i)...].trimmingCharacters(in: .whitespaces)
            } else {
                attr = raw.trimmingCharacters(in: .whitespaces).lowercased()
                attrValue = ""
            }
            switch attr {
            case "expires": if let d = Self.parseDate(attrValue) { expires = d }
            case "max-age":
                if let secs = Int(attrValue) {
                    maxAge = secs <= 0 ? Date.distantPast : at.addingTimeInterval(TimeInterval(secs))
                }
            case "domain":
                var d = attrValue.lowercased()
                if d.hasPrefix(".") { d.removeFirst() }
                if !d.isEmpty { domainAttr = d }
            case "path": path = attrValue.hasPrefix("/") ? attrValue : nil
            case "secure": secure = true
            case "httponly": httpOnly = true
            case "samesite": sameSite = attrValue
            default: break
            }
        }

        let hostOnly: Bool
        let domain: String
        if let d = domainAttr {
            guard Self.domainMatches(host: host, domain: d) else { return }
            hostOnly = false
            domain = d
        } else {
            hostOnly = true
            domain = host
        }
        let cookie = Cookie(name: name, value: value, domain: domain, hostOnly: hostOnly,
                            path: path ?? Self.defaultPath(url), expires: maxAge ?? expires,
                            secure: secure, httpOnly: httpOnly, sameSite: sameSite, created: at)
        lock.withLock {
            if let i = stored.firstIndex(where: { $0.cookie.name == name && $0.cookie.domain == domain && $0.cookie.path == cookie.path }) {
                var replaced = cookie
                replaced.created = stored[i].cookie.created
                stored[i].cookie = replaced
            } else {
                stored.append((cookie, nextSeq))
                nextSeq += 1
            }
            purgeExpired(at: at)
        }
    }

    /// Stores cookies as they are, for example ones saved from an earlier session. A cookie with the same name, domain
    /// and path is replaced. Expired cookies are dropped.
    public func insert(_ cookies: [Cookie]) {
        lock.withLock {
            for cookie in cookies {
                if let i = stored.firstIndex(where: { $0.cookie.name == cookie.name && $0.cookie.domain == cookie.domain
                    && $0.cookie.path == cookie.path }) {
                    stored[i].cookie = cookie
                } else {
                    stored.append((cookie, nextSeq))
                    nextSeq += 1
                }
            }
            purgeExpired(at: now())
        }
    }

    /// The `Cookie` header value for a request to `url`, or nil when no cookie applies.
    /// Order: longer paths first, then older cookies first (RFC 6265 section 5.4).
    public func cookieHeader(for url: URL) -> String? {
        guard let host = url.host?.lowercased() else { return nil }
        let isSecure = url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "wss"
        let requestPath = url.path.isEmpty ? "/" : url.path
        let matching: [(cookie: Cookie, seq: Int)] = lock.withLock {
            purgeExpired(at: now())
            return stored.filter { entry in
                let c = entry.cookie
                let domainOK = c.hostOnly ? host == c.domain : Self.domainMatches(host: host, domain: c.domain)
                return domainOK && Self.pathMatches(requestPath, c.path) && (!c.secure || isSecure)
            }
        }
        guard !matching.isEmpty else { return nil }
        let sorted = matching.sorted { a, b in
            if a.cookie.path.count != b.cookie.path.count { return a.cookie.path.count > b.cookie.path.count }
            if a.cookie.created != b.cookie.created { return a.cookie.created < b.cookie.created }
            return a.seq < b.seq
        }
        return sorted.map { "\($0.cookie.name)=\($0.cookie.value)" }.joined(separator: "; ")
    }

    private func purgeExpired(at date: Date) {
        stored.removeAll { entry in entry.cookie.expires.map { $0 <= date } ?? false }
    }

    // MARK: RFC 6265 helpers

    static func domainMatches(host: String, domain: String) -> Bool {
        if host == domain { return true }
        guard host.hasSuffix("." + domain) else { return false }
        // IP addresses only match exactly.
        let isIPv4 = host.split(separator: ".").count == 4 && host.allSatisfy { $0.isNumber || $0 == "." }
        return !isIPv4 && !host.contains(":")
    }

    static func pathMatches(_ requestPath: String, _ cookiePath: String) -> Bool {
        if requestPath == cookiePath { return true }
        guard requestPath.hasPrefix(cookiePath) else { return false }
        if cookiePath.hasSuffix("/") { return true }
        return requestPath.dropFirst(cookiePath.count).first == "/"
    }

    static func defaultPath(_ url: URL) -> String {
        let path = url.path
        guard path.hasPrefix("/"), let last = path.lastIndex(of: "/"), last != path.startIndex else { return "/" }
        return String(path[..<last])
    }

    private static let dateFormats = [
        "EEE, dd MMM yyyy HH:mm:ss zzz",  // RFC 1123
        "EEEE, dd-MMM-yy HH:mm:ss zzz",   // RFC 850
        "EEE, dd-MMM-yyyy HH:mm:ss zzz",  // common Netscape variant
        "EEE MMM d HH:mm:ss yyyy",        // asctime
    ]

    static func parseDate(_ s: String) -> Date? {
        for format in dateFormats {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(identifier: "GMT")
            f.dateFormat = format
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}

/// One cookie jar per identity, so `as: admin` and `as: member` keep separate sessions.
public final class CookieJars: @unchecked Sendable {
    private let lock = NSLock()
    private var jars: [String: CookieJar] = [:]
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    /// The jar for an identity, created empty on first use.
    public func jar(for identity: String) -> CookieJar {
        lock.withLock {
            if let j = jars[identity] { return j }
            let j = CookieJar(now: now)
            jars[identity] = j
            return j
        }
    }

    public var identities: [String] { lock.withLock { jars.keys.sorted() } }
}
