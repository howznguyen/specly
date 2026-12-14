import Foundation
import SpeclyCore

/// A request printed as a cURL command.
public struct CurlCommand: Equatable, Sendable {
    /// Every option on one line (a body with line breaks keeps them inside its quotes).
    public var singleLine: String
    /// One option per line, joined with ` \` continuations.
    public var multiLine: String
    /// Names shown as `{{name}}` instead of their value: secrets (unless revealed), the session token, and variables
    /// with no value.
    public var placeholders: [String]
}

/// "Copy as cURL": prints a request as a POSIX shell cURL command that ``CurlImport`` reads back to the same request.
/// Rules in `fixtures/import/README.md`; pinned by `fixtures/import/curl/export.yaml`.
public enum CurlExport {
    /// Prints an already resolved request.
    public static func command(_ request: ResolvedRequest, placeholders: [String] = []) -> CurlCommand {
        let args = arguments(request)
        let single = (["curl"] + args).joined(separator: " ")
        let multi = (["curl " + (args.first ?? "")] + args.dropFirst()).joined(separator: " \\\n  ")
        return CurlCommand(singleLine: single, multiLine: multi, placeholders: placeholders)
    }

    /// Resolves a collection request and prints it. Secrets show as `{{name}}` unless `revealSecrets` is true;
    /// variables with no value stay `{{name}}` instead of failing. Session auth (login, OAuth 2) is placed as its
    /// ``TokenPlacement`` says, with `{{accessToken}}` unless an `accessToken` is given and `revealSecrets` is true.
    public static func command(request: Request, folders: [Folder], collection: SpeclyCollection, environment: Environment?,
                               identity: Identity? = nil, secrets: SecretStore, revealSecrets: Bool = false,
                               accessToken: String? = nil, dynamic: DynamicValues = .system) throws -> CurlCommand {
        let (resolved, shown) = try resolved(request: request, folders: folders, collection: collection, environment: environment,
                                             identity: identity, secrets: secrets, revealSecrets: revealSecrets,
                                             accessToken: accessToken, dynamic: dynamic)
        return command(resolved, placeholders: shown)
    }

    /// The request as ``command(request:folders:collection:environment:identity:secrets:revealSecrets:accessToken:dynamic:)``
    /// prints it, and the names shown as placeholders.
    static func resolved(request: Request, folders: [Folder], collection: SpeclyCollection, environment: Environment?,
                         identity: Identity?, secrets: SecretStore, revealSecrets: Bool, accessToken: String?,
                         dynamic: DynamicValues) throws -> (ResolvedRequest, [String]) {
        let base = VariableResolver(request: request, folders: folders, collection: collection, environment: environment,
                                    identity: identity, secrets: secrets, dynamic: dynamic)
        let shown = ShownNames()
        let store: SecretStore = revealSecrets ? secrets : MaskingSecretStore(shown: shown)
        // Every name used anywhere falls back to a placeholder instead of failing.
        var fallback: [String: VariableResolver.Scope.Value] = [:]
        for name in templateNames(in: request, folders: folders, collection: collection, scopes: base.scopes) {
            fallback[name] = .secret(SecretKey(collection: MaskingSecretStore.unresolved, environment: "", name: name))
        }
        let resolver = VariableResolver(scopes: base.scopes + [.init(label: "unresolved", values: fallback)],
                                        secrets: FallbackStore(inner: store, shown: shown), dynamic: dynamic)
        var (resolved, session) = try resolver.resolveRequestDeferringSessionAuth(request, folders: folders, collection: collection)
        if let session {
            switch session {
            case .awsSigV4(let s):
                let region = (try? resolver.resolve(s.region, location: "auth")) ?? s.region
                let service = (try? resolver.resolve(s.service, location: "auth")) ?? s.service
                let accessKey = (try? resolver.resolve(s.accessKeyID, location: "auth")) ?? s.accessKeyID
                if !resolved.headers.contains(named: "Authorization") {
                    resolved.headers.append(HTTPHeader("Authorization", "AWS4-HMAC-SHA256 Credential=\(accessKey)/<date>/\(region)/\(service)/aws4_request, SignedHeaders=host;x-amz-date, Signature=<computed>"))
                }
            default:
                let placement: TokenPlacement
                switch session {
                case .oauth2(let o): placement = o.apply
                case .login(let l): placement = l.apply
                default: placement = .cookieJar
                }
                let token: String
                if revealSecrets, let accessToken { token = accessToken } else { token = "{{accessToken}}"; shown.add("accessToken") }
                let value = placement.value.replacingOccurrences(of: "{{accessToken}}", with: token)
                switch placement.location {
                case .header where !resolved.headers.contains(named: placement.name):
                    resolved.headers.append(HTTPHeader(placement.name, value))
                case .query:
                    resolved.url = appendRawQuery(placement.name + "=" + value, to: resolved.url)
                case .cookie:
                    if let i = resolved.headers.firstIndex(where: { $0.name.lowercased() == "cookie" }) {
                        resolved.headers[i].value += "; \(placement.name)=\(value)"
                    } else {
                        resolved.headers.append(HTTPHeader("Cookie", "\(placement.name)=\(value)"))
                    }
                case .header, .none:
                    break
                }
            }
        }
        // A placeholder in the query was percent-encoded with the other query values; show it as written.
        for name in shown.names {
            resolved.url = resolved.url.replacingOccurrences(of: "%7B%7B" + VariableResolver.percentEncode(name) + "%7D%7D",
                                                             with: "{{\(name)}}")
        }
        return (resolved, shown.names)
    }

    // MARK: Printing

    static func arguments(_ r: ResolvedRequest) -> [String] {
        var args: [String] = [ShellQuote.quote(r.url)]
        if r.url.contains(where: { "[]{}".contains($0) }) { args.append("--globoff") }
        var headers = r.headers
        // Basic auth as -u, when it is the last header (where the resolver puts auth).
        var user: String?
        if let last = headers.last, last.name.lowercased() == "authorization", let pair = basicPair(last.value) {
            user = pair
            headers.removeLast()
        }
        let method = r.method
        let implied: String
        switch r.body {
        case .none: implied = "GET"
        default: implied = "POST"
        }
        if method == "HEAD", case .none = r.body {
            args.append("--head")
        } else if method != implied {
            args.append("-X " + ShellQuote.quote(method))
        }
        for h in headers {
            args.append("-H " + ShellQuote.quote(h.value.isEmpty ? h.name + ";" : h.name + ": " + h.value))
        }
        if let user { args.append("-u " + ShellQuote.quote(user)) }
        let hasContentType = headers.contains(named: "Content-Type")
        func contentType(_ value: String) {
            if !hasContentType { args.append("-H " + ShellQuote.quote("Content-Type: " + value)) }
        }
        switch r.body {
        case .none:
            break
        case .json(let s):
            contentType("application/json")
            args.append("--data-raw " + ShellQuote.quote(s))
        case .raw(let s, let ct):
            contentType(ct ?? "text/plain")
            args.append("--data-raw " + ShellQuote.quote(s))
        case .formURLEncoded(let fields):
            for f in fields where f.enabled {
                args.append("--data-raw " + ShellQuote.quote(FormEncoding.encode(f.name) + "=" + FormEncoding.encode(f.value)))
            }
            if fields.allSatisfy({ !$0.enabled }) { args.append("--data-raw ''") }
        case .multipart(let parts):
            for p in parts where p.enabled {
                switch p.content {
                case .text(let v):
                    let unsafe = v.hasPrefix("@") || v.hasPrefix("<") || v.contains(";type=")
                    if unsafe || (p.contentType == nil && v.contains(";")) {
                        args.append("--form-string " + ShellQuote.quote(p.name + "=" + v))
                    } else {
                        args.append("-F " + ShellQuote.quote(p.name + "=" + v + (p.contentType.map { ";type=" + $0 } ?? "")))
                    }
                case .file(let path, let filename):
                    var spec = p.name + "=@" + formPath(path)
                    if let filename { spec += ";filename=" + formPath(filename) }
                    if let ct = p.contentType { spec += ";type=" + ct }
                    args.append("-F " + ShellQuote.quote(spec))
                }
            }
        case .file(let path, let ct):
            contentType(ct ?? ContentTypes.guess(path: path))
            args.append("--data-binary " + ShellQuote.quote("@" + path))
        case .graphql(let query, let variables, let operationName):
            contentType("application/json")
            var members: [(String, JSONNode)] = [("query", .string(query))]
            if let op = operationName, !op.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                members.append(("operationName", .string(op)))
            }
            if let vars = variables {
                let trimmed = vars.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    if let parsed = try? JSONNode.parseJSON(trimmed), case .object = parsed {
                        members.append(("variables", parsed))
                    } else {
                        members.append(("variables", .string(vars)))
                    }
                }
            }
            args.append("--data-raw " + ShellQuote.quote(JSONNode.object(JSONObject(members)).jsonText()))
        }
        return args
    }

    /// A path inside `-F` is quoted when it holds `;`, `,`, `"` or `\` (curl reads those as separators otherwise).
    static func formPath(_ path: String) -> String {
        guard path.contains(where: { ";,\"\\".contains($0) }) else { return path }
        return "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// `user:password` from `Basic base64`, when it decodes to UTF-8 text with a colon.
    static func basicPair(_ value: String) -> String? {
        let parts = value.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "basic", let data = Data(base64Encoded: String(parts[1])),
              let text = String(data: data, encoding: .utf8), text.contains(":") else { return nil }
        return text
    }

    static func appendRawQuery(_ pair: String, to url: String) -> String {
        var base = url
        var fragment = ""
        if let hash = url.firstIndex(of: "#") { base = String(url[..<hash]); fragment = String(url[hash...]) }
        let sep = !base.contains("?") ? "?" : (base.hasSuffix("?") || base.hasSuffix("&") ? "" : "&")
        return base + sep + pair + fragment
    }

    // MARK: Placeholders

    /// Every `{{name}}` in the request, its folders, the collection and the scopes' values.
    static func templateNames(in request: Request, folders: [Folder], collection: SpeclyCollection,
                              scopes: [VariableResolver.Scope]) -> Set<String> {
        var texts: [String] = [request.url]
        texts += (request.query + request.headers).flatMap { [$0.name, $0.value] }
        func auth(_ a: Auth) {
            switch a {
            case .bearer(let t): texts.append(t)
            case .basic(let u, let p): texts += [u, p]
            case .apiKey(let n, let v, _): texts += [n, v]
            case .oauth2(let o): texts += [o.apply.value, o.apply.name]
            case .login(let l): texts += [l.apply.value, l.apply.name]
            case .awsSigV4(let s): texts += [s.accessKeyID, s.secretAccessKey, s.sessionToken ?? "", s.region, s.service]
            default: break
            }
        }
        auth(request.auth)
        folders.forEach { auth($0.auth) }
        auth(collection.auth)
        switch request.body {
        case .json(let s), .raw(let s, _), .file(let s, _): texts.append(s)
        case .graphql(let query, let variables, let operationName):
            texts.append(query)
            if let variables { texts.append(variables) }
            if let operationName { texts.append(operationName) }
        case .formURLEncoded(let f): texts += f.flatMap { [$0.name, $0.value] }
        case .multipart(let parts):
            for p in parts {
                texts.append(p.name)
                switch p.content {
                case .text(let v): texts.append(v)
                case .file(let path, let fn): texts += [path, fn ?? ""]
                }
            }
        case .none: break
        }
        for scope in scopes {
            for case .plain(let v) in scope.values.values { texts.append(v) }
        }
        var names = Set<String>()
        for t in texts { names.formUnion(templateNames(t)) }
        names = names.filter { !$0.hasPrefix("$") }
        return names
    }

    static func templateNames(_ s: String) -> [String] {
        var out: [String] = []
        var rest = Substring(s)
        while let open = rest.range(of: "{{"), let close = rest[open.upperBound...].range(of: "}}") {
            let name = rest[open.upperBound..<close.lowerBound].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty, !name.contains(where: { $0.isWhitespace || $0 == "{" || $0 == "}" }) { out.append(name) }
            rest = rest[close.upperBound...]
        }
        return out
    }
}

/// Names that were shown as placeholders, in first-use order.
final class ShownNames: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    func add(_ name: String) { lock.withLock { if !list.contains(name) { list.append(name) } } }
    var names: [String] { lock.withLock { list } }
}

/// Answers every secret with `{{name}}` (the variable's own name, also for identity secrets).
struct MaskingSecretStore: SecretStore {
    static let unresolved = "@unresolved"
    let shown: ShownNames

    static func variableName(_ key: SecretKey) -> String {
        let identity = SecretKey.reservedPrefix + "identity."
        if key.name.hasPrefix(identity) {
            let rest = key.name.dropFirst(identity.count)
            if let dot = rest.firstIndex(of: ".") { return String(rest[rest.index(after: dot)...]) }
        }
        return key.name
    }

    func secret(for key: SecretKey) throws -> String? {
        let name = Self.variableName(key)
        shown.add(name)
        return "{{\(name)}}"
    }
    func setSecret(_ value: String, for key: SecretKey) throws { throw SecretStoreError.readOnly }
    func removeSecret(for key: SecretKey) throws { throw SecretStoreError.readOnly }
}

/// The real (or masking) store, plus `{{name}}` for variables no scope defines.
struct FallbackStore: SecretStore {
    let inner: SecretStore
    let shown: ShownNames

    func secret(for key: SecretKey) throws -> String? {
        if key.collection == MaskingSecretStore.unresolved {
            shown.add(key.name)
            return "{{\(key.name)}}"
        }
        if let v = try inner.secret(for: key) { return v }
        // A secret with no value: show its name rather than fail.
        let name = MaskingSecretStore.variableName(key)
        shown.add(name)
        return "{{\(name)}}"
    }
    func setSecret(_ value: String, for key: SecretKey) throws { throw SecretStoreError.readOnly }
    func removeSecret(for key: SecretKey) throws { throw SecretStoreError.readOnly }
}
