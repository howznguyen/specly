import Foundation

/// Sources of dynamic values (`{{$timestamp}}`, `{{$isoTimestamp}}`, `{{$uuid}}`). Inject fixed ones in tests.
public struct DynamicValues: Sendable {
    public var now: @Sendable () -> Date
    public var uuid: @Sendable () -> UUID

    public init(now: @escaping @Sendable () -> Date, uuid: @escaping @Sendable () -> UUID) {
        self.now = now
        self.uuid = uuid
    }

    /// The real clock and random UUIDs.
    public static let system = DynamicValues(now: { Date() }, uuid: { UUID() })

    /// A fixed time and a fixed sequence of UUIDs (repeating the last one when exhausted).
    public static func fixed(now: Date, uuids: [UUID]) -> DynamicValues {
        let seq = UUIDSequence(uuids)
        return DynamicValues(now: { now }, uuid: { seq.next() })
    }

    /// Names that start with `$` and are understood.
    public static let supportedNames = ["$timestamp", "$isoTimestamp", "$uuid"]

    func value(for name: String) -> String? {
        switch name {
        case "$timestamp": return String(Int(now().timeIntervalSince1970.rounded(.down)))
        case "$isoTimestamp":
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            f.timeZone = TimeZone(identifier: "UTC")
            return f.string(from: now())
        case "$uuid": return uuid().uuidString.lowercased()
        default: return nil
        }
    }
}

private final class UUIDSequence: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [UUID]
    private var index = 0
    init(_ items: [UUID]) { self.items = items }
    func next() -> UUID {
        lock.withLock {
            guard !items.isEmpty else { return UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)) }
            let u = items[min(index, items.count - 1)]
            index += 1
            return u
        }
    }
}

/// Why a template or request could not be resolved. Lists every problem found, not only the first.
public struct ResolutionError: Error, Equatable, Sendable, CustomStringConvertible {
    public struct Issue: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable {
            /// No scope defines the name.
            case unresolved
            /// The environment marks the name secret, but the secret store has no value.
            case missingSecret
            /// The secret store failed.
            case secretStoreFailure
            /// Variables refer to each other in a loop.
            case cycle
            /// `{{$name}}` that is not a known dynamic value.
            case unknownDynamic
            /// The auth type cannot be applied yet (OAuth 2).
            case unsupportedAuth
        }

        public var kind: Kind
        public var name: String
        /// Where it was used: `url`, `query`, `header Authorization`, `body`, `auth`.
        public var location: String
    }

    public var issues: [Issue]

    public var description: String {
        issues.map { i in
            switch i.kind {
            case .unresolved:
                "Unresolved variable '\(i.name)' in \(i.location). Define it on the request, a folder, the collection or the active environment."
            case .missingSecret:
                "Secret '\(i.name)' (used in \(i.location)) has no value. Set it in the secret store, or as an environment variable on CI."
            case .secretStoreFailure: "Could not read secret '\(i.name)' (used in \(i.location))."
            case .cycle: "Variable '\(i.name)' refers to itself through other variables (in \(i.location))."
            case .unknownDynamic:
                "Unknown dynamic value '\(i.name)' in \(i.location). Known: \(DynamicValues.supportedNames.joined(separator: ", "))."
            case .unsupportedAuth: "Auth type '\(i.name)' is not supported yet (in \(i.location))."
            }
        }.joined(separator: "\n")
    }
}

/// Resolves `{{name}}` templates. Scopes are searched in precedence order:
/// run (values captured at run time), request, folders (innermost first), identity, environment, collection. Collection variables are defaults that the
/// active environment overrides (as in Postman and Bruno). Values may contain templates themselves.
public struct VariableResolver: Sendable {
    /// One scope of variables, for example the collection's.
    public struct Scope: Sendable {
        public enum Value: Sendable, Equatable {
            case plain(String)
            /// Used exactly as it is: `{{...}}` inside is not expanded (values captured from a response).
            case literal(String)
            /// Looked up in the secret store when used.
            case secret(SecretKey)
        }

        /// For messages: `request`, `folder admin`, `collection`, `environment dev`.
        public var label: String
        public var values: [String: Value]

        public init(label: String, values: [String: Value]) {
            self.label = label
            self.values = values
        }
    }

    public let scopes: [Scope]
    public let secrets: SecretStore
    public let dynamic: DynamicValues
    /// How deep variables may refer to other variables before resolution stops.
    public static let maxDepth = 16

    public init(scopes: [Scope], secrets: SecretStore, dynamic: DynamicValues = .system) {
        self.scopes = scopes
        self.secrets = secrets
        self.dynamic = dynamic
    }

    /// Builds the scopes for a request inside a collection.
    /// - Parameters:
    ///   - folders: The folders containing the request, outermost first.
    ///   - collectionID: The collection part of ``SecretKey``. Defaults to ``SpeclyCollection/secretScope`` (id, else name).
    ///   - identity: The account the request runs as. Its variables come after the request and folders and before the
    ///     environment; its secrets use ``SecretKey/identity(collection:environment:identity:name:)``.
    ///   - run: values captured at run time (``RunVariables``). They come first, so a captured value wins over every
    ///     variable written in a file. This is the one place scopes are built, so the app and the CLI agree.
    public init(request: Request?, folders: [Folder], collection: SpeclyCollection, environment: Environment?,
                identity: Identity? = nil, run: RunVariables = RunVariables(), secrets: SecretStore,
                collectionID: String? = nil, dynamic: DynamicValues = .system) {
        func plain(_ vars: [Variable]) -> [String: Scope.Value] {
            Dictionary(vars.map { ($0.name, .plain($0.value)) }, uniquingKeysWith: { a, _ in a })
        }
        var scopes: [Scope] = []
        if !run.values.isEmpty { scopes.append(Scope(label: "run", values: run.values.mapValues { .literal($0.value) })) }
        if let request { scopes.append(Scope(label: "request", values: plain(request.variables))) }
        for f in folders.reversed() { scopes.append(Scope(label: "folder \(f.name)", values: plain(f.variables))) }
        let cid = collectionID ?? collection.secretScope
        if let identity {
            let envName = environment?.name ?? ""
            var values: [String: Scope.Value] = [:]
            for v in identity.variables where values[v.name] == nil {
                values[v.name] = v.secret
                    ? .secret(.identity(collection: cid, environment: envName, identity: identity.name, name: v.name))
                    : v.literal ? .literal(v.value ?? "") : .plain(v.value ?? "")
            }
            scopes.append(Scope(label: "identity \(identity.name)", values: values))
        }
        if let env = environment {
            var values: [String: Scope.Value] = [:]
            for v in env.variables where values[v.name] == nil {
                values[v.name] = v.secret
                    ? .secret(SecretKey(collection: cid, environment: env.name, name: v.name))
                    : v.literal ? .literal(v.value ?? "") : .plain(v.value ?? "")
            }
            scopes.append(Scope(label: "environment \(env.name)", values: values))
        }
        scopes.append(Scope(label: "collection", values: plain(collection.variables)))
        self.init(scopes: scopes, secrets: secrets, dynamic: dynamic)
    }

    /// Resolves one template, throwing every problem found.
    public func resolve(_ template: String, location: String = "value") throws -> String {
        var issues: [ResolutionError.Issue] = []
        let out = resolve(template, location: location, issues: &issues)
        if !issues.isEmpty { throw ResolutionError(issues: issues) }
        return out
    }

    func resolve(_ template: String, location: String, issues: inout [ResolutionError.Issue]) -> String {
        expand(template, location: location, stack: [], issues: &issues)
    }

    private func expand(_ template: String, location: String, stack: [String], issues: inout [ResolutionError.Issue]) -> String {
        var out = ""
        var rest = Substring(template)
        while let open = rest.range(of: "{{") {
            out += rest[..<open.lowerBound]
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: "}}") else {
                out += rest[open.lowerBound...]
                return out
            }
            let rawName = afterOpen[..<close.lowerBound]
            let name = rawName.trimmingCharacters(in: .whitespaces)
            if name.isEmpty || name.contains(where: { $0.isWhitespace || $0 == "{" || $0 == "}" }) {
                // Not a variable reference; keep the braces as text.
                out += "{{"
                rest = afterOpen
                continue
            }
            out += value(of: name, location: location, stack: stack, issues: &issues) ?? "{{\(rawName)}}"
            rest = afterOpen[close.upperBound...]
        }
        out += rest
        return out
    }

    private func value(of name: String, location: String, stack: [String], issues: inout [ResolutionError.Issue]) -> String? {
        func add(_ kind: ResolutionError.Issue.Kind) {
            let issue = ResolutionError.Issue(kind: kind, name: name, location: location)
            if !issues.contains(issue) { issues.append(issue) }
        }
        if name.hasPrefix("$") {
            guard let v = dynamic.value(for: name) else { add(.unknownDynamic); return nil }
            return v
        }
        if stack.contains(name) || stack.count >= Self.maxDepth { add(.cycle); return nil }
        for scope in scopes {
            guard let v = scope.values[name] else { continue }
            switch v {
            case .plain(let raw):
                return expand(raw, location: location, stack: stack + [name], issues: &issues)
            case .literal(let text):
                return text
            case .secret(let key):
                do {
                    guard let s = try secrets.secret(for: key) else { add(.missingSecret); return nil }
                    return s
                } catch {
                    add(.secretStoreFailure)
                    return nil
                }
            }
        }
        add(.unresolved)
        return nil
    }

    /// Resolves a whole request: URL and query, headers, effective auth, body.
    ///
    /// Auth is applied as a header (`Authorization`, API key header) unless the request already has a header
    /// with that name, or as a query parameter for API keys `in: query`.
    public func resolveRequest(_ request: Request, folders: [Folder], collection: SpeclyCollection) throws -> ResolvedRequest {
        try resolveRequest(request, folders: folders, collection: collection, deferSessionAuth: false).request
    }

    /// Resolves everything except session auth (``Auth/login(_:)``, ``Auth/oauth2(_:)``), which is returned unresolved
    /// for an auth session to apply. Static auth (bearer, basic, API key) is applied as in ``resolveRequest(_:folders:collection:)``.
    public func resolveRequestDeferringSessionAuth(_ request: Request, folders: [Folder], collection: SpeclyCollection)
        throws -> (request: ResolvedRequest, sessionAuth: Auth?) {
        try resolveRequest(request, folders: folders, collection: collection, deferSessionAuth: true)
    }

    /// Resolves the request of a login flow (or its refresh call). Disabled headers are dropped.
    public func resolve(_ login: LoginRequest) throws -> ResolvedRequest {
        var issues: [ResolutionError.Issue] = []
        let url = resolve(login.url, location: "auth url", issues: &issues)
        let headers = login.headers.filter(\.enabled).map {
            HTTPHeader(resolve($0.name, location: "auth header", issues: &issues),
                       resolve($0.value, location: "auth header \($0.name)", issues: &issues))
        }
        let body = resolveBody(login.body, issues: &issues)
        if !issues.isEmpty { throw ResolutionError(issues: issues) }
        return ResolvedRequest(method: login.method, url: url, headers: headers, body: body)
    }

    private func resolveRequest(_ request: Request, folders: [Folder], collection: SpeclyCollection, deferSessionAuth: Bool)
        throws -> (request: ResolvedRequest, sessionAuth: Auth?) {
        var issues: [ResolutionError.Issue] = []
        var sessionAuth: Auth?
        var url = resolve(request.url, location: "url", issues: &issues)
        var query: [(String, String)] = request.query.filter(\.enabled).map {
            (resolve($0.name, location: "query", issues: &issues), resolve($0.value, location: "query \($0.name)", issues: &issues))
        }
        var headers: [HTTPHeader] = request.headers.filter(\.enabled).map {
            HTTPHeader(resolve($0.name, location: "header", issues: &issues),
                       resolve($0.value, location: "header \($0.name)", issues: &issues))
        }
        let auth = Self.effectiveAuth(request: request, folders: folders, collection: collection)
        applyStaticAuth(auth, headers: &headers, query: &query, issues: &issues)
        if auth.needsSession || auth.needsSigning {
            if deferSessionAuth {
                sessionAuth = auth
            } else {
                issues.append(.init(kind: .unsupportedAuth, name: auth.typeName, location: "auth"))
            }
        }
        url = Self.appendQuery(query, to: url)
        let body = resolveBody(request.body, issues: &issues)
        if !issues.isEmpty { throw ResolutionError(issues: issues) }
        return (ResolvedRequest(method: request.method, url: url, headers: headers, body: body), sessionAuth)
    }

    /// Applies bearer, basic and API key auth to an already resolved request, as ``resolveRequest(_:folders:collection:)``
    /// does: a header the request already has (same name) wins; an API key `in: query` is appended to the URL.
    /// Session auth (login, OAuth 2) and none/inherit change nothing.
    public func applyStaticAuth(_ auth: Auth, to request: ResolvedRequest) throws -> ResolvedRequest {
        var issues: [ResolutionError.Issue] = []
        var out = request
        var query: [(String, String)] = []
        applyStaticAuth(auth, headers: &out.headers, query: &query, issues: &issues)
        if !issues.isEmpty { throw ResolutionError(issues: issues) }
        out.url = Self.appendQuery(query, to: out.url)
        return out
    }

    private func applyStaticAuth(_ auth: Auth, headers: inout [HTTPHeader], query: inout [(String, String)],
                                 issues: inout [ResolutionError.Issue]) {
        switch auth {
        case .bearer(let token):
            let t = resolve(token, location: "auth", issues: &issues)
            if !headers.contains(named: "Authorization") { headers.append(HTTPHeader("Authorization", "Bearer \(t)")) }
        case .basic(let u, let p):
            let user = resolve(u, location: "auth", issues: &issues)
            let pass = resolve(p, location: "auth", issues: &issues)
            if !headers.contains(named: "Authorization") {
                headers.append(HTTPHeader("Authorization", "Basic " + Data("\(user):\(pass)".utf8).base64EncodedString()))
            }
        case .apiKey(let n, let v, let loc):
            let name = resolve(n, location: "auth", issues: &issues)
            let value = resolve(v, location: "auth", issues: &issues)
            switch loc {
            case .header: if !headers.contains(named: name) { headers.append(HTTPHeader(name, value)) }
            case .query: query.append((name, value))
            }
        case .none, .inherit, .oauth2, .login, .awsSigV4:
            break
        }
    }

    private func resolveBody(_ body: Body, issues: inout [ResolutionError.Issue]) -> Body {
        switch body {
        case .none: return .none
        case .json(let s): return .json(resolve(s, location: "body", issues: &issues))
        case .formURLEncoded(let fields):
            return .formURLEncoded(fields.filter(\.enabled).map {
                Parameter(name: resolve($0.name, location: "body", issues: &issues),
                          value: resolve($0.value, location: "body field \($0.name)", issues: &issues))
            })
        case .multipart(let parts):
            return .multipart(parts.filter(\.enabled).map { p in
                let content: MultipartPart.Content
                switch p.content {
                case .text(let v): content = .text(resolve(v, location: "body part \(p.name)", issues: &issues))
                case .file(let path, let filename):
                    content = .file(path: resolve(path, location: "body part \(p.name)", issues: &issues),
                                    filename: filename.map { resolve($0, location: "body part \(p.name)", issues: &issues) })
                }
                return MultipartPart(name: resolve(p.name, location: "body", issues: &issues), content: content,
                                     contentType: p.contentType)
            })
        case .raw(let s, let ct): return .raw(content: resolve(s, location: "body", issues: &issues), contentType: ct)
        case .file(let path, let ct): return .file(path: resolve(path, location: "body", issues: &issues), contentType: ct)
        case .graphql(let query, let variables, let operationName):
            return .graphql(
                query: resolve(query, location: "body", issues: &issues),
                variables: variables.map { resolve($0, location: "body variables", issues: &issues) },
                operationName: operationName.map { resolve($0, location: "body operationName", issues: &issues) }
            )
        }
    }

    /// The auth that applies to a request: its own, else the innermost folder's that does not inherit, else the collection's.
    public static func effectiveAuth(request: Request, folders: [Folder], collection: SpeclyCollection) -> Auth {
        if request.auth != .inherit { return request.auth }
        for f in folders.reversed() where f.auth != .inherit { return f.auth }
        return collection.auth == .inherit ? .none : collection.auth
    }

    /// Appends query pairs, percent-encoding everything outside RFC 3986 unreserved characters,
    /// before any `#fragment`.
    public static func appendQuery(_ pairs: [(String, String)], to url: String) -> String {
        guard !pairs.isEmpty else { return url }
        var base = url
        var fragment = ""
        if let hash = url.firstIndex(of: "#") {
            base = String(url[..<hash])
            fragment = String(url[hash...])
        }
        let encoded = pairs.map { percentEncode($0.0) + "=" + percentEncode($0.1) }.joined(separator: "&")
        let sep: String
        if !base.contains("?") { sep = "?" } else if base.hasSuffix("?") || base.hasSuffix("&") { sep = "" } else { sep = "&" }
        return base + sep + encoded + fragment
    }

    /// Percent-encodes UTF-8 bytes outside `A-Z a-z 0-9 - . _ ~`.
    public static func percentEncode(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            switch b {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
                 UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"), UInt8(ascii: "~"):
                out.append(Character(Unicode.Scalar(b)))
            default:
                out += "%" + String(b, radix: 16, uppercase: true).leftPadded(to: 2)
            }
        }
        return out
    }
}

extension String {
    func leftPadded(to n: Int) -> String {
        count >= n ? self : String(repeating: "0", count: n - count) + self
    }
}
