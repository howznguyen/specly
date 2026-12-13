import Foundation
import SpeclyCore

/// Discovery settings.
public struct DiscoveryOptions: Sendable, Equatable {
    /// Also probe the usual local dev ports on the same loopback host: `wrangler dev` (8787) and Supabase local (54321, `/rest/v1/`).
    public var includeLocalDevPorts: Bool
    /// Redirect hops followed per probe.
    public var maxRedirects: Int
    /// Requests in flight at once. Results are still reported, and the winner chosen, in candidate order.
    public var maxConcurrentProbes: Int

    public init(includeLocalDevPorts: Bool = true, maxRedirects: Int = 5, maxConcurrentProbes: Int = 4) {
        self.includeLocalDevPorts = includeLocalDevPorts
        self.maxRedirects = maxRedirects
        self.maxConcurrentProbes = max(1, maxConcurrentProbes)
    }
}

/// One URL discovery tried, and what it made of the answer.
public struct ProbeAttempt: Sendable, Codable, Equatable {
    public enum Result: String, Sendable, Codable, Equatable {
        /// The answer parsed as a spec.
        case found
        /// 404, 405 or 410.
        case notFound
        /// 401 or 403: the spec is there but needs credentials.
        case needsAuth
        /// 2xx, but not a spec (an HTML page, other JSON, unreadable).
        case notASpec
        /// 2xx HTML page of a docs viewer (Swagger UI, ReDoc, Scalar, RapiDoc). The spec URLs it names are tried next.
        case docsPage
        /// A script or config document a docs page loads (Swagger UI `swagger-initializer.js`, `configUrl`), read for spec URLs.
        case docsConfig
        /// 3xx with a `Location`; the next attempt is the target.
        case redirected
        /// Any other status.
        case httpError
        /// The fetcher threw (refused, DNS, timeout).
        case networkError
        /// Not tried because an earlier probe of the same origin had a network error.
        case skipped
        /// The redirect limit was reached or a redirect looped.
        case tooManyRedirects
        /// Not needed: an earlier candidate was the spec. Listed so the report holds every candidate.
        case notNeeded
    }

    public var url: String
    public var result: Result
    public var status: Int?
    /// Why: the parse error for `notASpec`, the `Location` for `redirected`, the auth scheme from
    /// `WWW-Authenticate` for `needsAuth` (`Basic`, `Bearer`), the error text for `networkError`,
    /// the viewer name for `docsPage`, the number of spec URLs found for `docsConfig`.
    public var detail: String?
    /// For a URL read from a docs page: that page's URL.
    public var via: String?
    /// How long the request took, in milliseconds. `nil` when no request was made (`skipped`, `notNeeded`).
    /// Timing is not part of the fixtures.
    public var elapsedMs: Int?

    public init(url: String, result: Result, status: Int? = nil, detail: String? = nil, via: String? = nil, elapsedMs: Int? = nil) {
        self.url = url
        self.result = result
        self.status = status
        self.detail = detail
        self.via = via
        self.elapsedMs = elapsedMs
    }
}

/// A spec URL answered 401 or 403: what it asked for. The app asks for ``SpecCredentials`` and tries again.
public struct AuthRequired: Sendable, Equatable {
    /// The URL that answered (after redirects).
    public var url: URL
    /// Its `WWW-Authenticate` challenges, in order; empty when it sent none (then offer every kind).
    public var challenges: [AuthChallenge]
    /// `true` when the request already carried saved credentials: they were refused (wrong or expired).
    public var credentialsRejected: Bool

    public init(url: URL, challenges: [AuthChallenge], credentialsRejected: Bool) {
        self.url = url
        self.challenges = challenges
        self.credentialsRejected = credentialsRejected
    }
}

/// The result of ``SpecDiscovery/fetchSpec(_:)``.
public struct SpecFetchResult: Sendable, Equatable {
    public enum Outcome: String, Sendable, Codable, Equatable {
        case found
        /// See ``SpecFetchResult/authRequired``.
        case authRequired
        /// Not a spec, an HTTP error, a docs page, a redirect problem or a network error: see ``SpecFetchResult/attempts``.
        case failed
    }

    public var outcome: Outcome
    public var specURL: URL?
    public var spec: ParsedSpec?
    public var authRequired: AuthRequired?
    /// The requests made, with redirect hops.
    public var attempts: [ProbeAttempt]
}

/// The outcome of discovery.
public struct DiscoveryResult: Sendable, Equatable {
    public enum Outcome: String, Sendable, Codable, Equatable {
        /// A spec was found at ``DiscoveryResult/specURL``.
        case found
        /// No spec could be read, but at least one candidate answered 401/403. The app asks for credentials for ``DiscoveryResult/authURL``.
        case needsAuth
        /// Nothing found.
        case notFound
    }

    public var outcome: Outcome
    /// The URL the spec was read from (after redirects).
    public var specURL: URL?
    /// The parsed spec, when found.
    public var spec: ParsedSpec?
    /// The first URL (in candidate order) that asked for credentials.
    public var authURL: URL?
    /// The scheme it asked for (`Basic`, `Bearer`), when the server said. The first of ``challenges``.
    public var authScheme: String?
    /// Every candidate, in candidate order (not in the order answers arrived): each request made, with redirect hops
    /// and docs scripts right after the request that led to them; after the winner, the remaining candidates as `notNeeded`.
    public var attempts: [ProbeAttempt]
    /// The challenges in that answer's `WWW-Authenticate` header, in order. Empty when it sent none.
    public var challenges: [AuthChallenge] = []
    /// `true` when that request already carried credentials (from ``SpecDiscovery/credentials``): they were refused.
    public var credentialsRejected = false
    /// For ``Outcome/found``: the docs page that led to the spec, for display (the page the user typed or that was
    /// tried), while ``specURL`` stays the spec's source for auto-sync. Set when the spec was named by a docs page or
    /// found inline in a page or one of its scripts; `nil` when the spec URL itself was a candidate.
    public var pageURL: URL?

    /// For ``Outcome/needsAuth``: what the first protected candidate asked for.
    public var authRequired: AuthRequired? {
        guard outcome == .needsAuth, let authURL else { return nil }
        return AuthRequired(url: authURL, challenges: challenges, credentialsRejected: credentialsRejected)
    }
}

/// Finds a spec on a dev server from a pasted URL ("paste `http://localhost:3000`").
///
/// Candidates, in order: the pasted URL itself; the standard paths under its path; the same two spec names under
/// common versioned prefixes; local dev ports. A docs viewer page (Swagger UI, ReDoc, Scalar, RapiDoc) adds the
/// spec URLs it names right after itself. Up to ``DiscoveryOptions/maxConcurrentProbes`` requests run at once, but
/// answers are taken in candidate order, so the first candidate (in order) that is a spec wins and the report is
/// the same however fast each server answers.
public struct SpecDiscovery: Sendable {
    /// Paths tried under the base path, in order.
    public static let standardPaths = [
        "/openapi.json",
        "/openapi.yaml",
        "/swagger.json",
        "/v3/api-docs",  // Spring springdoc
        "/docs/openapi.json",
        "/api-json",  // NestJS
        "/api-docs",  // Express swagger-jsdoc and others
    ]
    /// Versioned prefixes tried under the base path, each with ``versionedNames``.
    public static let versionedPrefixes = ["/v1", "/v2", "/v3", "/api", "/api/v1"]
    /// Spec names tried under each versioned prefix.
    public static let versionedNames = ["/swagger.json", "/openapi.json"]
    /// Tried under the origin after the versioned names: NestJS spec siblings of its usual docs paths, then common
    /// docs pages (read like any docs page).
    public static let docsPaths = ["/docs-json", "/api/docs-json", "/docs", "/api/docs", "/swagger", "/api"]
    /// Suffixes NestJS serves the spec at next to a docs page path (`/docs` gives `/docs-json` and `/docs-yaml`).
    public static let docsSiblingSuffixes = ["-json", "-yaml"]
    /// Scripts up to this size are still searched for an inline spec (`swaggerDoc`), though not scanned for URLs.
    static let maxInlineScriptBytes = 20_000_000
    /// Supabase local serves its PostgREST spec here on port 54321.
    public static let supabasePath = "/rest/v1/"
    /// Spec URLs read from one docs page that are tried (same host first).
    static let maxSpecURLsPerPage = 5
    /// Same-origin scripts fetched per docs page.
    static let maxScriptsPerPage = 5
    /// Config documents (`configUrl`) fetched per docs page.
    static let maxConfigsPerPage = 2
    /// Scripts larger than this are not scanned (a viewer bundle that slipped past the name check).
    static let maxScriptBytes = 200_000
    static let accept = "application/openapi+json, application/json;q=0.9, application/yaml;q=0.8, application/x-yaml;q=0.8, text/yaml;q=0.8, */*;q=0.5"
    static let pageAccept = "text/html, application/javascript;q=0.9, application/json;q=0.9, */*;q=0.5"

    public let fetcher: any SpecFetcher
    public let options: DiscoveryOptions
    /// Credentials per origin (``SpecCredentials/origin(of:)``). Each request to that origin carries them,
    /// redirects included; requests to other origins never do.
    public let credentials: [String: SpecCredentials]

    public init(fetcher: any SpecFetcher, options: DiscoveryOptions = DiscoveryOptions(), credentials: [String: SpecCredentials] = [:]) {
        self.fetcher = fetcher
        self.options = options
        self.credentials = credentials
    }

    /// The request for a URL: `Accept`, then the origin's credentials if there are any.
    func request(_ url: URL, accept: String) -> FetchRequest {
        FetchRequest(url: url, headers: [HTTPHeader("Accept", accept)] + (credentials[SpecCredentials.origin(of: url)]?.headers ?? []))
    }

    /// The URLs discovery starts with, in order (docs pages may add more while it runs).
    public func candidates(for base: URL) -> [URL] {
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else { return [base] }
        components.query = nil
        components.fragment = nil
        if components.path.isEmpty { components.path = "/" }
        var result: [URL] = []
        if let pasted = components.url { result.append(pasted) }

        // A pasted file (`/spec/openapi.yaml`) puts the other candidates next to it.
        var prefix = components.path
        if let last = prefix.split(separator: "/").last, last.contains(".") {
            prefix = String(prefix.dropLast(last.count))
        }
        if prefix.hasSuffix("/") { prefix.removeLast() }

        // The pasted path, then each parent up to the origin, nearest first.
        var levels = [prefix]
        var level = prefix
        while let slash = level.lastIndex(of: "/"), !level.isEmpty {
            level = String(level[..<slash])
            levels.append(level)
        }
        if levels.last != "" { levels.append("") }
        var paths: [String] = []
        for level in levels {
            for suffix in Self.standardPaths { paths.append(level + suffix) }
            if components.port == 54321 { paths.append(level + Self.supabasePath) }
        }
        for level in [prefix, ""] {
            for version in Self.versionedPrefixes {
                for name in Self.versionedNames { paths.append(level + version + name) }
            }
        }
        paths += Self.docsPaths
        for path in paths {
            var candidate = components
            candidate.path = path
            if let url = candidate.url { result.append(url) }
        }
        if options.includeLocalDevPorts, let host = components.host, Self.isLoopback(host) {
            if components.port != 8787 {
                for suffix in Self.standardPaths {
                    if let url = Self.local(host: host, port: 8787, path: suffix) { result.append(url) }
                }
            }
            if components.port != 54321, let url = Self.local(host: host, port: 54321, path: Self.supabasePath) {
                result.append(url)
            }
        }
        var seen: Set<String> = []
        return result.filter { seen.insert($0.absoluteString).inserted }
    }

    private static func local(host: String, port: Int, path: String) -> URL? {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port
        components.path = path
        return components.url
    }

    static func isLoopback(_ host: String) -> Bool {
        let name = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return name == "localhost" || name == "127.0.0.1" || name == "::1" || name == "0.0.0.0" || name.hasSuffix(".localhost")
    }

    static func origin(_ url: URL) -> String {
        "\(url.scheme ?? "")://\(url.host ?? ""):\(url.port ?? -1)"
    }

    // MARK: Running

    /// What one candidate gave.
    private enum Verdict: Sendable {
        /// The spec, where it was read, and the docs page that led to it when the page itself or its script held it.
        case found(ParsedSpec, URL, page: URL?)
        case docs([URL])
        case auth(URL, [AuthChallenge])
        case unreachable
        case rejected
    }

    private struct Probe: Sendable {
        var attempts: [ProbeAttempt]
        var verdict: Verdict
    }

    private struct Candidate {
        let url: URL
        var via: String?
    }

    /// Probes the candidates and returns at the first one, in candidate order, that is a spec.
    public func discover(from base: URL) async -> DiscoveryResult {
        var candidates = candidates(for: base).map { Candidate(url: $0, via: nil) }
        var listed = Set(candidates.map(\.url.absoluteString))
        var attempts: [ProbeAttempt] = []
        var unreachable: Set<String> = []
        var authURL: URL?
        var authScheme: String?
        var challenges: [AuthChallenge] = []
        var credentialsRejected = false
        var found: (ParsedSpec, URL)?
        var foundPage: URL?

        await withTaskGroup(of: (Int, Probe).self) { group in
            // Candidate ids are indexes into `candidates`; `order` is the reporting order (docs pages insert into it).
            var order = Array(candidates.indices)
            var launched: Set<Int> = []
            var finished: [Int: Probe] = [:]
            var inFlight = 0
            var position = 0

            func launchMore() {
                var index = position
                while inFlight < options.maxConcurrentProbes, index < order.count {
                    let id = order[index]
                    index += 1
                    guard !launched.contains(id) else { continue }
                    launched.insert(id)
                    let candidate = candidates[id]
                    if unreachable.contains(Self.origin(candidate.url)) {
                        // Known dead origin: no request; reported as skipped when its turn comes.
                        finished[id] = Probe(attempts: [], verdict: .unreachable)
                        continue
                    }
                    inFlight += 1
                    group.addTask { (id, await probe(candidate.url, via: candidate.via)) }
                }
            }

            launchMore()
            while position < order.count {
                let id = order[position]
                guard let probe = finished.removeValue(forKey: id) else {
                    guard let (doneID, result) = await group.next() else { break }
                    inFlight -= 1
                    finished[doneID] = result
                    launchMore()
                    continue
                }
                let candidate = candidates[id]
                position += 1
                if unreachable.contains(Self.origin(candidate.url)) {
                    attempts.append(ProbeAttempt(url: candidate.url.absoluteString, result: .skipped, detail: "origin unreachable", via: candidate.via))
                    launchMore()
                    continue
                }
                // `via` is known at report time (a docs page may have moved this candidate up after it was launched).
                attempts += probe.attempts.map { attempt in
                    var attempt = attempt
                    attempt.via = candidate.via
                    return attempt
                }
                switch probe.verdict {
                case .found(let spec, let url, let page):
                    found = (spec, url)
                    foundPage = page ?? candidate.via.flatMap { URL(string: $0) }
                    for rest in order[position...] {
                        let other = candidates[rest]
                        attempts.append(ProbeAttempt(url: other.url.absoluteString, result: .notNeeded, via: other.via))
                    }
                    group.cancelAll()
                    return
                case .docs(let urls):
                    // The page's spec URLs go right after it. One that is already a later candidate moves up.
                    var inserted: [Int] = []
                    for url in urls {
                        let text = url.absoluteString
                        if listed.insert(text).inserted {
                            candidates.append(Candidate(url: url, via: candidate.url.absoluteString))
                            inserted.append(candidates.count - 1)
                        } else if let later = order[position...].firstIndex(where: { candidates[$0].url.absoluteString == text }) {
                            let existing = order.remove(at: later)
                            candidates[existing].via = candidate.url.absoluteString
                            inserted.append(existing)
                        }
                    }
                    order.insert(contentsOf: inserted, at: position)
                case .auth(let url, let found):
                    if authURL == nil {
                        authURL = url
                        authScheme = found.first?.scheme
                        challenges = found
                        credentialsRejected = credentials[SpecCredentials.origin(of: url)] != nil
                    }
                case .unreachable:
                    unreachable.insert(Self.origin(candidate.url))
                case .rejected:
                    break
                }
                launchMore()
            }
        }

        if let (spec, url) = found {
            return DiscoveryResult(
                outcome: .found, specURL: url, spec: spec, authURL: authURL, authScheme: authScheme, attempts: attempts,
                challenges: challenges, credentialsRejected: credentialsRejected, pageURL: foundPage)
        }
        return DiscoveryResult(
            outcome: authURL == nil ? .notFound : .needsAuth, specURL: nil, spec: nil, authURL: authURL,
            authScheme: authScheme, attempts: attempts, challenges: challenges, credentialsRejected: credentialsRejected)
    }

    /// Fetches one known spec URL (auto-sync of a collection's spec), with this discovery's ``credentials``.
    /// Redirects are followed as in discovery; no other candidates are tried and a docs page is not followed.
    public func fetchSpec(_ url: URL) async -> SpecFetchResult {
        let probe = await probe(url, via: nil)
        switch probe.verdict {
        case .found(let spec, let specURL, _):
            return SpecFetchResult(outcome: .found, specURL: specURL, spec: spec, authRequired: nil, attempts: probe.attempts)
        case .auth(let authURL, let challenges):
            let required = AuthRequired(
                url: authURL, challenges: challenges, credentialsRejected: credentials[SpecCredentials.origin(of: authURL)] != nil)
            return SpecFetchResult(outcome: .authRequired, specURL: nil, spec: nil, authRequired: required, attempts: probe.attempts)
        case .docs, .rejected, .unreachable:
            return SpecFetchResult(outcome: .failed, specURL: nil, spec: nil, authRequired: nil, attempts: probe.attempts)
        }
    }

    /// One candidate: follow redirects, then read the answer. Docs pages also fetch their initializer or config.
    private func probe(_ start: URL, via: String?) async -> Probe {
        var attempts: [ProbeAttempt] = []
        var url = start
        var chain: Set<String> = [start.absoluteString]
        var hops = 0
        let clock = ContinuousClock()
        var elapsed: Int?
        func attempt(_ result: ProbeAttempt.Result, status: Int? = nil, detail: String? = nil) {
            attempts.append(ProbeAttempt(url: url.absoluteString, result: result, status: status, detail: detail, via: via, elapsedMs: elapsed))
            elapsed = nil
        }
        while true {
            let response: FetchResponse
            let started = clock.now
            do {
                response = try await fetcher.fetch(request(url, accept: Self.accept))
                elapsed = Self.milliseconds(clock.now - started)
            } catch {
                elapsed = Self.milliseconds(clock.now - started)
                attempt(.networkError, detail: "\(error)")
                return Probe(attempts: attempts, verdict: .unreachable)
            }
            let status = response.status
            if (300..<400).contains(status), let location = response.header("Location") {
                guard hops < options.maxRedirects, let next = URL(string: location, relativeTo: url)?.absoluteURL else {
                    attempt(.tooManyRedirects, status: status, detail: location)
                    return Probe(attempts: attempts, verdict: .rejected)
                }
                attempt(.redirected, status: status, detail: next.absoluteString)
                url = next
                hops += 1
                guard chain.insert(url.absoluteString).inserted else {
                    attempt(.tooManyRedirects, detail: "redirect loop")
                    return Probe(attempts: attempts, verdict: .rejected)
                }
                continue
            }
            switch status {
            case 200..<300:
                if Self.isHTML(response) {
                    let html = String(decoding: response.body, as: UTF8.self)
                    guard let page = DocsPage.read(html: html) else {
                        attempt(.notASpec, status: status, detail: "HTML page")
                        return Probe(attempts: attempts, verdict: .rejected)
                    }
                    let pageURL = url
                    if let spec = Self.inlineSpec(in: html) {
                        attempt(.found, status: status, detail: "\(page.viewer.rawValue), inline spec")
                        return Probe(attempts: attempts, verdict: .found(spec, pageURL, page: pageURL))
                    }
                    attempt(.docsPage, status: status, detail: page.viewer.rawValue)
                    var specURLs = page.specURLs.compactMap { URL(string: $0, relativeTo: pageURL)?.absoluteURL }
                    // The page's own scripts (same origin, bundles left out), then config documents they name.
                    let resolve = { (text: String) in URL(string: text, relativeTo: pageURL)?.absoluteURL }
                    let scripts = page.scripts.compactMap(resolve).filter { Self.origin($0) == Self.origin(pageURL) }
                    let readScripts = page.viewer == .swaggerUI || specURLs.isEmpty
                    var configs = page.configURLs.compactMap(resolve)
                    var seen: Set<String> = []
                    for script in readScripts ? Array(scripts.prefix(Self.maxScriptsPerPage)) : [] where seen.insert(script.absoluteString).inserted {
                        let read = await readFollow(script, via: via)
                        attempts.append(read.attempt)
                        if let spec = read.spec { return Probe(attempts: attempts, verdict: .found(spec, script, page: pageURL)) }
                        specURLs += read.specURLs
                        configs += read.configURLs
                    }
                    var configsRead = 0
                    for config in configs where configsRead < Self.maxConfigsPerPage && seen.insert(config.absoluteString).inserted {
                        configsRead += 1
                        let read = await readFollow(config, via: via)
                        attempts.append(read.attempt)
                        specURLs += read.specURLs
                    }
                    return Probe(attempts: attempts, verdict: .docs(Self.rank(specURLs, page: pageURL) + Self.siblings(of: pageURL)))
                }
                if response.body.isEmpty {
                    attempt(.notASpec, status: status, detail: "empty body")
                    return Probe(attempts: attempts, verdict: .rejected)
                }
                do {
                    let spec = try SpecParser.parse(response.body)
                    attempt(.found, status: status)
                    return Probe(attempts: attempts, verdict: .found(spec, url, page: nil))
                } catch {
                    // A docs script with the spec inline (a known `swagger-ui-init.js` URL, as auto-sync fetches it).
                    if response.body.count <= Self.maxInlineScriptBytes, let spec = Self.inlineSpec(in: String(decoding: response.body, as: UTF8.self)) {
                        attempt(.found, status: status, detail: "inline spec")
                        return Probe(attempts: attempts, verdict: .found(spec, url, page: nil))
                    }
                    attempt(.notASpec, status: status, detail: "\(error.code.rawValue): \(error.message)")
                    return Probe(attempts: attempts, verdict: .rejected)
                }
            case 401, 403:
                let challenges = AuthChallenge.parse(response.header("WWW-Authenticate"))
                attempt(.needsAuth, status: status, detail: challenges.first?.scheme)
                return Probe(attempts: attempts, verdict: .auth(url, challenges))
            case 404, 405, 410:
                attempt(.notFound, status: status)
                return Probe(attempts: attempts, verdict: .rejected)
            default:
                attempt(.httpError, status: status)
                return Probe(attempts: attempts, verdict: .rejected)
            }
        }
    }

    /// Fetches a docs page's script or config document and reads spec URLs (and config URLs) from it.
    private func readFollow(_ url: URL, via: String?) async -> FollowRead {
        let clock = ContinuousClock()
        let started = clock.now
        do {
            let response = try await fetcher.fetch(request(url, accept: Self.pageAccept))
            let elapsed = Self.milliseconds(clock.now - started)
            func done(_ detail: String, _ specs: [URL] = [], _ configs: [URL] = []) -> FollowRead {
                FollowRead(
                    attempt: ProbeAttempt(url: url.absoluteString, result: .docsConfig, status: response.status, detail: detail, via: via, elapsedMs: elapsed),
                    specURLs: specs, configURLs: configs)
            }
            guard (200..<300).contains(response.status) else { return done("0") }
            // An inline spec (NestJS `swaggerDoc`) is the answer itself: no further request.
            if response.body.count <= Self.maxInlineScriptBytes, let spec = Self.inlineSpec(in: String(decoding: response.body, as: UTF8.self)) {
                return FollowRead(
                    attempt: ProbeAttempt(url: url.absoluteString, result: .found, status: response.status, detail: "inline spec", via: via, elapsedMs: elapsed),
                    specURLs: [], configURLs: [], spec: spec)
            }
            guard response.body.count <= Self.maxScriptBytes else { return done("too large") }
            var specs: [String]
            var configs: [String] = []
            if let node = try? JSONNode.parseJSON(response.body), node.objectValue != nil {
                specs = DocsPage.read(config: node)
            } else {
                let script = DocsPage.read(script: String(decoding: response.body, as: UTF8.self))
                specs = script.specURLs
                configs = script.configURLs
            }
            let specURLs = specs.compactMap { URL(string: $0, relativeTo: url)?.absoluteURL }
            let configURLs = configs.compactMap { URL(string: $0, relativeTo: url)?.absoluteURL }
            return done(String(specURLs.count), specURLs, configURLs)
        } catch {
            let elapsed = Self.milliseconds(clock.now - started)
            return FollowRead(
                attempt: ProbeAttempt(url: url.absoluteString, result: .networkError, detail: "\(error)", via: via, elapsedMs: elapsed),
                specURLs: [], configURLs: [])
        }
    }

    private struct FollowRead {
        var attempt: ProbeAttempt
        var specURLs: [URL]
        var configURLs: [URL]
        var spec: ParsedSpec?
    }

    /// The first inline spec in page or script text that parses as a spec.
    static func inlineSpec(in text: String) -> ParsedSpec? {
        guard text.contains("swaggerDoc") || text.contains("spec") else { return nil }
        for candidate in DocsPage.inlineSpecs(in: text) {
            if let spec = try? SpecParser.parse(Data(candidate.utf8)) { return spec }
        }
        return nil
    }

    /// `<page path>-json` and `-yaml` (NestJS serves the spec next to its docs page). None for a page at `/`.
    static func siblings(of page: URL) -> [URL] {
        guard var components = URLComponents(url: page, resolvingAgainstBaseURL: false) else { return [] }
        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        guard !path.isEmpty, !(path.split(separator: "/").last ?? "").contains(".") else { return [] }
        components.query = nil
        components.fragment = nil
        return Self.docsSiblingSuffixes.compactMap { suffix in
            components.path = path + suffix
            return components.url
        }
    }

    static func milliseconds(_ duration: Duration) -> Int {
        Int(duration.components.seconds * 1000 + duration.components.attoseconds / 1_000_000_000_000_000)
    }

    /// Same-host URLs first (a page often names samples on other hosts), order kept otherwise, capped.
    private static func rank(_ urls: [URL], page: URL) -> [URL] {
        var seen: Set<String> = []
        let unique = urls.filter { seen.insert($0.absoluteString).inserted }
        let same = unique.filter { $0.host == page.host }
        let other = unique.filter { $0.host != page.host }
        return Array((same + other).prefix(maxSpecURLsPerPage))
    }

    private static func isHTML(_ response: FetchResponse) -> Bool {
        let contentType = MediaTypeInfo.essence(response.header("Content-Type") ?? "")
        if contentType == "text/html" || contentType == "application/xhtml+xml" { return true }
        let head = String(decoding: response.body.prefix(256), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return head.hasPrefix("<!doctype html") || head.hasPrefix("<html")
    }
}
