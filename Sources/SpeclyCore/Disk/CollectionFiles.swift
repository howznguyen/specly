import Foundation
import Yams

/// Converts each kind of collection file between YAML text and the model.
///
/// File kinds (see `schemas/collection.v1.json`):
/// - `collection.yaml`: format, name, description, variables, auth, openapi, order, scripts
/// - `folder.yaml`: description, variables, auth, order, scripts (optional file)
/// - `<request>.yaml`: method, url, description, query, headers, auth, body, variables, captures, scripts
/// - `environments/<env>.yaml`: description, variables, defaultIdentity, identities
///
/// Writing always uses the field order above and omits defaults (empty lists, `enabled: true`,
/// inherited auth), so a saved file only changes when its content changes.
public enum CollectionFiles {
    public static let collectionFileName = "collection.yaml"
    public static let folderFileName = "folder.yaml"
    public static let environmentsDirectory = "environments"
    /// Root directory for body and upload files. Never read as a folder and never pruned.
    public static let filesDirectory = "files"
    public static let fileExtension = "yaml"
    /// Request and environment files may also use `.yml`; they are written back with the same extension.
    /// `collection.yaml` and `folder.yaml` are always `.yaml`.
    public static let alternateExtension = "yml"

    /// The name and extension (nil for `yaml`) of a request or environment file, or nil for other files.
    static func splitYAMLName(_ entry: String) -> (name: String, ext: String?)? {
        if entry.hasSuffix(".yaml"), entry.count > 5 { return (String(entry.dropLast(5)), nil) }
        if entry.hasSuffix(".yml"), entry.count > 4 { return (String(entry.dropLast(4)), alternateExtension) }
        return nil
    }

    // MARK: Collection

    /// The root metadata of a collection (everything in `collection.yaml`).
    public struct CollectionHeader: Equatable, Sendable {
        public var format: Int
        public var id: String?
        public var name: String
        public var description: String?
        public var variables: [Variable]
        public var auth: Auth
        public var openAPI: OpenAPISource?
        public var order: [String]
        public var scripts: [Script]
    }

    public static func decodeCollection(_ data: Data, file: String = collectionFileName) throws -> CollectionHeader {
        var m = try MappingReader(YAMLLoader.load(data, file: file), file: file, path: "")
        guard let format = try m.int("format") else {
            throw CollectionError(.missingKey, file: file, "missing 'format'")
        }
        guard format == CollectionFormat.current else {
            throw CollectionError(.unsupportedFormat, file: file, path: "format",
                                  "format \(format) is not supported (this build reads format \(CollectionFormat.current))")
        }
        let id = try m.string("id")
        if let id, id.isEmpty {
            throw CollectionError(.invalidValue, file: file, path: "id", "'id' cannot be empty")
        }
        let name = try m.requiredString("name")
        let description = try m.string("description")
        let variables = try decodeVariables(&m, file: file)
        let auth = try decodeAuth(&m, file: file) ?? .none
        if auth == .inherit {
            throw CollectionError(.invalidValue, file: file, path: "auth.type", "the collection has no parent to inherit auth from")
        }
        var openAPI: OpenAPISource?
        if let n = m.node("openapi") {
            var o = try MappingReader(n, file: file, path: "openapi")
            openAPI = OpenAPISource(source: try o.requiredString("source"))
            try o.finish()
        }
        let order = try decodeOrder(&m, file: file)
        let scripts = try decodeScripts(&m, file: file)
        try m.finish()
        return CollectionHeader(format: format, id: id, name: name, description: description, variables: variables,
                                auth: auth, openAPI: openAPI, order: order, scripts: scripts)
    }

    public static func encodeCollection(_ c: SpeclyCollection) -> Data {
        var pairs: [(String, YAMLValue)] = [("format", .int(c.format))]
        if let id = c.id { pairs.append(("id", .string(id))) }
        pairs.append(("name", .string(c.name)))
        if let d = c.description { pairs.append(("description", .string(d))) }
        appendVariables(c.variables, to: &pairs)
        if c.auth != .none { pairs.append(("auth", encodeAuth(c.auth))) }
        if let o = c.openAPI { pairs.append(("openapi", .mapping([("source", .string(o.source))]))) }
        appendOrder(c.order, to: &pairs)
        appendScripts(c.scripts, to: &pairs)
        return Data(YAMLWriter.document(.mapping(pairs)).utf8)
    }

    // MARK: Folder

    /// Decodes `folder.yaml` into a folder with no items.
    public static func decodeFolder(_ data: Data, name: String, file: String) throws -> Folder {
        var m = try MappingReader(YAMLLoader.load(data, file: file), file: file, path: "")
        let description = try m.string("description")
        let variables = try decodeVariables(&m, file: file)
        let auth = try decodeAuth(&m, file: file) ?? .inherit
        let order = try decodeOrder(&m, file: file)
        let scripts = try decodeScripts(&m, file: file)
        try m.finish()
        return Folder(name: name, description: description, variables: variables, auth: auth, order: order, scripts: scripts)
    }

    /// The `folder.yaml` bytes for a folder, or nil when the folder has no metadata and holds items
    /// (no file is written). An empty folder always gets a `folder.yaml` (`{}`) so the directory survives git.
    public static func encodeFolder(_ f: Folder) -> Data? {
        var pairs: [(String, YAMLValue)] = []
        if let d = f.description { pairs.append(("description", .string(d))) }
        appendVariables(f.variables, to: &pairs)
        if f.auth != .inherit { pairs.append(("auth", encodeAuth(f.auth))) }
        appendOrder(f.order, to: &pairs)
        appendScripts(f.scripts, to: &pairs)
        if pairs.isEmpty && !f.items.isEmpty { return nil }
        return Data(YAMLWriter.document(.mapping(pairs)).utf8)
    }

    // MARK: Request

    public static func decodeRequest(_ data: Data, name: String, file: String) throws -> Request {
        var m = try MappingReader(YAMLLoader.load(data, file: file), file: file, path: "")
        let method = try m.requiredString("method")
        let url = try m.requiredString("url")
        let description = try m.string("description")
        let query = try decodeParameters(&m, key: "query", file: file)
        let headers = try decodeParameters(&m, key: "headers", file: file)
        let auth = try decodeAuth(&m, file: file) ?? .inherit
        let body = try decodeBody(&m, file: file) ?? .none
        let variables = try decodeVariables(&m, file: file)
        let captures = try decodeCaptures(&m, file: file)
        let scripts = try decodeScripts(&m, file: file)
        try m.finish()
        return Request(name: name, method: method, url: url, description: description, query: query,
                       headers: headers, auth: auth, body: body, variables: variables, captures: captures,
                       scripts: scripts)
    }

    public static func encodeRequest(_ r: Request) -> Data {
        var pairs: [(String, YAMLValue)] = [("method", .string(r.method)), ("url", .string(r.url))]
        if let d = r.description { pairs.append(("description", .string(d))) }
        if !r.query.isEmpty { pairs.append(("query", .sequence(r.query.map(encodeParameter)))) }
        if !r.headers.isEmpty { pairs.append(("headers", .sequence(r.headers.map(encodeParameter)))) }
        if r.auth != .inherit { pairs.append(("auth", encodeAuth(r.auth))) }
        if r.body != .none { pairs.append(("body", encodeBody(r.body))) }
        appendVariables(r.variables, to: &pairs)
        if !r.captures.isEmpty { pairs.append(("captures", .sequence(r.captures.map(encodeCapture)))) }
        appendScripts(r.scripts, to: &pairs)
        return Data(YAMLWriter.document(.mapping(pairs)).utf8)
    }

    /// `captures:` items: `name`, exactly one source (`body: <JSONPath>`, `header: <name>`, `status: true`,
    /// `cookie: <name>`), then `scope`, `secret`, `enabled`, `when` (defaults `run`, false, true, `success`, omitted).
    private static func decodeCaptures(_ m: inout MappingReader, file: String) throws -> [CaptureRule] {
        var out: [CaptureRule] = []
        for (i, n) in (try m.sequence("captures") ?? []).enumerated() {
            let p = m.sub("captures[\(i)]")
            var c = try MappingReader(n, file: file, path: p)
            let name = try c.requiredString("name")
            try checkVariableName(name, file: file, path: c.sub("name"))
            var sources: [CaptureRule.Source] = []
            if let path = try c.string("body") {
                do {
                    _ = try JSONQuery(path)
                } catch {
                    throw CollectionError(.invalidValue, file: file, path: c.sub("body"), "invalid JSONPath: \(error.message)")
                }
                sources.append(.body(path))
            }
            if let header = try c.string("header") { sources.append(.header(header)) }
            if let status = try c.bool("status") {
                guard status else {
                    throw CollectionError(.invalidValue, file: file, path: c.sub("status"), "write 'status: true' or leave it out")
                }
                sources.append(.status)
            }
            if let cookie = try c.string("cookie") { sources.append(.cookie(cookie)) }
            guard sources.count == 1, let source = sources.first else {
                throw CollectionError(sources.isEmpty ? .missingKey : .invalidValue, file: file, path: p,
                                      "a capture needs exactly one of 'body', 'header', 'status', 'cookie'")
            }
            let scope = try c.string("scope").map { text -> CaptureRule.Scope in
                guard let scope = CaptureRule.Scope(rawValue: text) else {
                    throw CollectionError(.invalidValue, file: file, path: c.sub("scope"), "scope is 'run', 'environment' or 'identity'")
                }
                return scope
            } ?? .run
            let when = try c.string("when").map { text -> CaptureRule.When in
                guard let when = CaptureRule.When(rawValue: text) else {
                    throw CollectionError(.invalidValue, file: file, path: c.sub("when"), "when is 'success' or 'always'")
                }
                return when
            } ?? .success
            let secret = try c.bool("secret") ?? false
            let enabled = try c.bool("enabled") ?? true
            try c.finish()
            out.append(CaptureRule(name: name, source: source, scope: scope, secret: secret, enabled: enabled, when: when))
        }
        return out
    }

    private static func encodeCapture(_ rule: CaptureRule) -> YAMLValue {
        var p: [(String, YAMLValue)] = [("name", .string(rule.name))]
        switch rule.source {
        case .body(let path): p.append(("body", .string(path)))
        case .header(let name): p.append(("header", .string(name)))
        case .status: p.append(("status", .bool(true)))
        case .cookie(let name): p.append(("cookie", .string(name)))
        }
        if rule.scope != .run { p.append(("scope", .string(rule.scope.rawValue))) }
        if rule.secret { p.append(("secret", .bool(true))) }
        if !rule.enabled { p.append(("enabled", .bool(false))) }
        if rule.when != .success { p.append(("when", .string(rule.when.rawValue))) }
        return .mapping(p)
    }

    // MARK: Scripts

    /// `scripts:` items: `listen` (`prerequest` or `test`), `enabled` (default true, omitted), `exec` (the lines).
    private static func decodeScripts(_ m: inout MappingReader, file: String) throws -> [Script] {
        var out: [Script] = []
        for (i, n) in (try m.sequence("scripts") ?? []).enumerated() {
            var s = try MappingReader(n, file: file, path: m.sub("scripts[\(i)]"))
            let text = try s.requiredString("listen")
            guard let listen = Script.Listen(rawValue: text) else {
                throw CollectionError(.invalidValue, file: file, path: s.sub("listen"), "listen is 'prerequest' or 'test'")
            }
            let enabled = try s.bool("enabled") ?? true
            guard let lines = try s.sequence("exec") else {
                throw CollectionError(.missingKey, file: file, path: s.path, "missing 'exec'")
            }
            let exec = try lines.enumerated().map { j, line in
                try MappingReader.scalarString(line, file: file, path: s.sub("exec[\(j)]"))
            }
            try s.finish()
            out.append(Script(listen: listen, enabled: enabled, exec: exec))
        }
        return out
    }

    private static func appendScripts(_ scripts: [Script], to pairs: inout [(String, YAMLValue)]) {
        guard !scripts.isEmpty else { return }
        pairs.append(("scripts", .sequence(scripts.map { script in
            var p: [(String, YAMLValue)] = [("listen", .string(script.listen.rawValue))]
            if !script.enabled { p.append(("enabled", .bool(false))) }
            p.append(("exec", .sequence(script.exec.map { .string($0) })))
            return .mapping(p)
        })))
    }

    // MARK: Environment

    public static func decodeEnvironment(_ data: Data, name: String, file: String) throws -> Environment {
        var m = try MappingReader(YAMLLoader.load(data, file: file), file: file, path: "")
        let description = try m.string("description")
        let vars = try decodeEnvironmentVariables(&m, file: file)
        let defaultIdentity = try m.string("defaultIdentity")
        var identities: [Identity] = []
        var seen = Set<String>()
        for (i, n) in (try m.sequence("identities") ?? []).enumerated() {
            let p = "identities[\(i)]"
            var r = try MappingReader(n, file: file, path: p)
            let iname = try r.requiredString("name")
            guard Identity.isValidName(iname) else {
                throw CollectionError(.invalidValue, file: file, path: r.sub("name"),
                                      "identity names use only letters, digits, '_' and '-'")
            }
            let idesc = try r.string("description")
            let ivars = try decodeEnvironmentVariables(&r, file: file)
            try r.finish()
            guard seen.insert(iname).inserted else {
                throw CollectionError(.duplicateName, file: file, path: p, "identity '\(iname)' is defined twice")
            }
            identities.append(Identity(name: iname, description: idesc, variables: ivars))
        }
        if let d = defaultIdentity, !seen.contains(d) {
            throw CollectionError(.invalidValue, file: file, path: "defaultIdentity", "no identity named '\(d)'")
        }
        try m.finish()
        return Environment(name: name, description: description, variables: vars, identities: identities,
                           defaultIdentity: defaultIdentity)
    }

    /// Names starting with ``SecretKey/reservedPrefix`` (`@`) are Specly's own secret keys; a variable may not use them.
    private static func checkVariableName(_ name: String, file: String, path: String) throws {
        if name.hasPrefix(SecretKey.reservedPrefix) {
            throw CollectionError(.invalidValue, file: file, path: path,
                                  "variable names may not start with '\(SecretKey.reservedPrefix)' (reserved for Specly's own secret keys)")
        }
    }

    private static func decodeEnvironmentVariables(_ m: inout MappingReader, file: String) throws -> [EnvironmentVariable] {
        var vars: [EnvironmentVariable] = []
        var seen = Set<String>()
        for (i, n) in (try m.sequence("variables") ?? []).enumerated() {
            let p = m.sub("variables[\(i)]")
            var v = try MappingReader(n, file: file, path: p)
            let vname = try v.requiredString("name")
            try checkVariableName(vname, file: file, path: v.sub("name"))
            let secret = try v.bool("secret") ?? false
            let value = try v.string("value")
            let literal = try v.bool("literal") ?? false
            try v.finish()
            if literal && secret {
                throw CollectionError(.invalidValue, file: file, path: v.sub("literal"),
                                      "'literal' applies to values; secrets are never expanded")
            }
            if secret && value != nil {
                throw CollectionError(.secretWithValue, file: file, path: p,
                                      "secret '\(vname)' must not have a value in the file; store it in the secret store")
            }
            if !secret && value == nil {
                throw CollectionError(.missingKey, file: file, path: p, "missing 'value' (or mark the variable 'secret: true')")
            }
            guard seen.insert(vname).inserted else {
                throw CollectionError(.duplicateName, file: file, path: p, "variable '\(vname)' is defined twice")
            }
            vars.append(EnvironmentVariable(name: vname, value: value, secret: secret, literal: literal))
        }
        return vars
    }

    public static func encodeEnvironment(_ e: Environment) -> Data {
        var pairs: [(String, YAMLValue)] = []
        if let d = e.description { pairs.append(("description", .string(d))) }
        appendEnvironmentVariables(e.variables, to: &pairs)
        if let d = e.defaultIdentity { pairs.append(("defaultIdentity", .string(d))) }
        if !e.identities.isEmpty {
            pairs.append(("identities", .sequence(e.identities.map { i in
                var p: [(String, YAMLValue)] = [("name", .string(i.name))]
                if let d = i.description { p.append(("description", .string(d))) }
                appendEnvironmentVariables(i.variables, to: &p)
                return .mapping(p)
            })))
        }
        return Data(YAMLWriter.document(.mapping(pairs)).utf8)
    }

    private static func appendEnvironmentVariables(_ vars: [EnvironmentVariable], to pairs: inout [(String, YAMLValue)]) {
        guard !vars.isEmpty else { return }
        pairs.append(("variables", .sequence(vars.map { v in
            var p: [(String, YAMLValue)] = [("name", .string(v.name))]
            if v.secret {
                p.append(("secret", .bool(true)))
            } else {
                p.append(("value", .string(v.value ?? "")))
                if v.literal { p.append(("literal", .bool(true))) }
            }
            return .mapping(p)
        })))
    }

    // MARK: Shared pieces

    private static func decodeVariables(_ m: inout MappingReader, file: String) throws -> [Variable] {
        var out: [Variable] = []
        var seen = Set<String>()
        for (i, n) in (try m.sequence("variables") ?? []).enumerated() {
            let p = m.sub("variables[\(i)]")
            var v = try MappingReader(n, file: file, path: p)
            let name = try v.requiredString("name")
            try checkVariableName(name, file: file, path: v.sub("name"))
            let value = try v.requiredString("value")
            if try v.bool("secret") == true {
                throw CollectionError(.invalidValue, file: file, path: p,
                                      "secrets belong in an environment file, not in shared variables")
            }
            try v.finish()
            guard seen.insert(name).inserted else {
                throw CollectionError(.duplicateName, file: file, path: p, "variable '\(name)' is defined twice")
            }
            out.append(Variable(name: name, value: value))
        }
        return out
    }

    private static func appendVariables(_ vars: [Variable], to pairs: inout [(String, YAMLValue)]) {
        guard !vars.isEmpty else { return }
        pairs.append(("variables", .sequence(vars.map { .mapping([("name", .string($0.name)), ("value", .string($0.value))]) })))
    }

    private static func decodeOrder(_ m: inout MappingReader, file: String) throws -> [String] {
        try (m.sequence("order") ?? []).enumerated().map { i, n in
            try MappingReader.scalarString(n, file: file, path: m.sub("order[\(i)]"))
        }
    }

    private static func appendOrder(_ order: [String], to pairs: inout [(String, YAMLValue)]) {
        guard !order.isEmpty else { return }
        pairs.append(("order", .sequence(order.map { .string($0) })))
    }

    private static func decodeParameters(_ m: inout MappingReader, key: String, file: String) throws -> [Parameter] {
        try (m.sequence(key) ?? []).enumerated().map { i, n in
            var p = try MappingReader(n, file: file, path: m.sub("\(key)[\(i)]"))
            let param = Parameter(name: try p.requiredString("name"), value: try p.string("value") ?? "",
                                  enabled: try p.bool("enabled") ?? true)
            try p.finish()
            return param
        }
    }

    private static func encodeParameter(_ p: Parameter) -> YAMLValue {
        var pairs: [(String, YAMLValue)] = [("name", .string(p.name)), ("value", .string(p.value))]
        if !p.enabled { pairs.append(("enabled", .bool(false))) }
        return .mapping(pairs)
    }

    private static func decodeAuth(_ m: inout MappingReader, file: String) throws -> Auth? {
        guard let n = m.node("auth") else { return nil }
        var a = try MappingReader(n, file: file, path: m.sub("auth"))
        let type = try a.requiredString("type")
        let auth: Auth
        switch type {
        case "none": auth = .none
        case "inherit": auth = .inherit
        case "bearer": auth = .bearer(token: try a.requiredString("token"))
        case "basic": auth = .basic(username: try a.requiredString("username"), password: try a.string("password") ?? "")
        case "apiKey":
            let name = try a.requiredString("name")
            let value = try a.requiredString("value")
            let inRaw = try a.string("in") ?? "header"
            guard let loc = APIKeyLocation(rawValue: inRaw) else {
                throw CollectionError(.invalidValue, file: file, path: a.sub("in"), "expected 'header' or 'query'")
            }
            auth = .apiKey(name: name, value: value, location: loc)
        case "oauth2":
            let grant = try a.requiredString("grantType")
            let issuer = try a.string("issuer")
            let authorizationURL = try a.string("authorizationUrl")
            let tokenURL = try a.string("tokenUrl")
            let clientID = try a.string("clientId")
            let clientSecret = try a.string("clientSecret")
            let scope = try a.string("scope")
            let audience = try a.string("audience")
            let methodRaw = try a.string("clientAuthentication") ?? "basic"
            guard let method = OAuth2ClientAuthentication(rawValue: methodRaw) else {
                throw CollectionError(.invalidValue, file: file, path: a.sub("clientAuthentication"), "expected 'basic' or 'body'")
            }
            let refreshToken = try a.string("refreshToken")
            let redirectURI = try a.string("redirectUri")
            // A template (`{{redirectUri}}`) is checked when sent; literal text must be a loopback redirect.
            if let r = redirectURI, !r.contains("{{"), OAuth2Redirect.parse(r) == nil {
                throw CollectionError(.invalidValue, file: file, path: a.sub("redirectUri"),
                                      "expected a loopback redirect such as http://127.0.0.1:53682/callback")
            }
            let pkce = try a.bool("pkce") ?? true
            let parameters = try decodeParameters(&a, key: "authorizationParameters", file: file)
            let apply = try decodePlacement(&a, file: file) ?? .bearer
            auth = .oauth2(OAuth2Settings(grantType: grant, issuer: issuer, authorizationURL: authorizationURL,
                                          tokenURL: tokenURL, clientID: clientID, clientSecret: clientSecret,
                                          scope: scope, audience: audience, clientAuthentication: method,
                                          refreshToken: refreshToken, redirectURI: redirectURI, pkce: pkce,
                                          authorizationParameters: parameters, apply: apply))
        case "login":
            guard let rn = a.node("request") else {
                throw CollectionError(.missingKey, file: file, path: a.path, "missing 'request'")
            }
            let request = try decodeLoginRequest(rn, file: file, path: a.sub("request"))
            let extract = try decodeExtraction(&a, file: file) ?? .default
            let apply = try decodePlacement(&a, file: file) ?? .bearer
            let refresh = try a.node("refresh").map { try decodeLoginRequest($0, file: file, path: a.sub("refresh")) }
            auth = .login(LoginFlow(request: request, extract: extract, apply: apply, refresh: refresh))
        case "awsSigV4":
            let accessKeyID = try a.requiredString("accessKeyId")
            let secretAccessKey = try a.requiredString("secretAccessKey")
            let sessionToken = try a.string("sessionToken")
            let region = try a.requiredString("region")
            let service = try a.requiredString("service")
            let addRaw = try a.string("addAuthDataTo") ?? "headers"
            guard let addAuthDataTo = AWSSigV4Location(rawValue: addRaw) else {
                throw CollectionError(.invalidValue, file: file, path: a.sub("addAuthDataTo"), "expected 'headers' or 'query'")
            }
            auth = .awsSigV4(AWSSigV4Settings(
                accessKeyID: accessKeyID,
                secretAccessKey: secretAccessKey,
                sessionToken: sessionToken,
                region: region,
                service: service,
                addAuthDataTo: addAuthDataTo
            ))
        default:
            throw CollectionError(.invalidValue, file: file, path: a.sub("type"),
                                  "unknown auth type '\(type)' (none, inherit, bearer, basic, apiKey, oauth2, login, awsSigV4)")
        }
        try a.finish()
        return auth
    }

    private static func encodeAuth(_ auth: Auth) -> YAMLValue {
        var p: [(String, YAMLValue)] = [("type", .string(auth.typeName))]
        switch auth {
        case .none, .inherit: break
        case .bearer(let t): p.append(("token", .string(t)))
        case .basic(let u, let pw): p += [("username", .string(u)), ("password", .string(pw))]
        case .apiKey(let n, let v, let l): p += [("name", .string(n)), ("value", .string(v)), ("in", .string(l.rawValue))]
        case .oauth2(let s):
            p.append(("grantType", .string(s.grantType)))
            if let v = s.issuer { p.append(("issuer", .string(v))) }
            if let v = s.authorizationURL { p.append(("authorizationUrl", .string(v))) }
            if let v = s.tokenURL { p.append(("tokenUrl", .string(v))) }
            if let v = s.clientID { p.append(("clientId", .string(v))) }
            if let v = s.clientSecret { p.append(("clientSecret", .string(v))) }
            if let v = s.scope { p.append(("scope", .string(v))) }
            if let v = s.audience { p.append(("audience", .string(v))) }
            if s.clientAuthentication != .basic { p.append(("clientAuthentication", .string(s.clientAuthentication.rawValue))) }
            if let v = s.refreshToken { p.append(("refreshToken", .string(v))) }
            if let v = s.redirectURI { p.append(("redirectUri", .string(v))) }
            if !s.pkce { p.append(("pkce", .bool(false))) }
            if !s.authorizationParameters.isEmpty {
                p.append(("authorizationParameters", .sequence(s.authorizationParameters.map(encodeParameter))))
            }
            if s.apply != .bearer { p.append(("apply", encodePlacement(s.apply))) }
        case .login(let f):
            p.append(("request", encodeLoginRequest(f.request)))
            if f.extract != .default {
                var e: [(String, YAMLValue)] = []
                if let v = f.extract.accessToken { e.append(("accessToken", .string(v))) }
                if let v = f.extract.refreshToken { e.append(("refreshToken", .string(v))) }
                if let v = f.extract.expiresIn { e.append(("expiresIn", .string(v))) }
                p.append(("extract", .mapping(e)))
            }
            if f.apply != .bearer { p.append(("apply", encodePlacement(f.apply))) }
            if let r = f.refresh { p.append(("refresh", encodeLoginRequest(r))) }
        case .awsSigV4(let s):
            p.append(("accessKeyId", .string(s.accessKeyID)))
            p.append(("secretAccessKey", .string(s.secretAccessKey)))
            if let token = s.sessionToken, !token.isEmpty { p.append(("sessionToken", .string(token))) }
            p.append(("region", .string(s.region)))
            p.append(("service", .string(s.service)))
            if s.addAuthDataTo != .headers { p.append(("addAuthDataTo", .string(s.addAuthDataTo.rawValue))) }
        }
        return .mapping(p)
    }

    private static func decodeLoginRequest(_ n: Node, file: String, path: String) throws -> LoginRequest {
        var r = try MappingReader(n, file: file, path: path)
        let method = try r.string("method") ?? "POST"
        let url = try r.requiredString("url")
        let headers = try decodeParameters(&r, key: "headers", file: file)
        let body = try decodeBody(&r, file: file) ?? .none
        try r.finish()
        return LoginRequest(method: method, url: url, headers: headers, body: body)
    }

    private static func encodeLoginRequest(_ r: LoginRequest) -> YAMLValue {
        var p: [(String, YAMLValue)] = [("method", .string(r.method)), ("url", .string(r.url))]
        if !r.headers.isEmpty { p.append(("headers", .sequence(r.headers.map(encodeParameter)))) }
        if r.body != .none { p.append(("body", encodeBody(r.body))) }
        return .mapping(p)
    }

    private static func decodeExtraction(_ m: inout MappingReader, file: String) throws -> TokenExtraction? {
        guard let n = m.node("extract") else { return nil }
        var e = try MappingReader(n, file: file, path: m.sub("extract"))
        var out = TokenExtraction()
        for key in ["accessToken", "refreshToken", "expiresIn"] {
            guard let v = try e.string(key) else { continue }
            guard TokenSource.parse(v) != nil else {
                throw CollectionError(.invalidValue, file: file, path: e.sub(key),
                                      "expected a path like $.data.token, header:Name or cookie:name")
            }
            switch key {
            case "accessToken": out.accessToken = v
            case "refreshToken": out.refreshToken = v
            default: out.expiresIn = v
            }
        }
        try e.finish()
        return out
    }

    private static func decodePlacement(_ m: inout MappingReader, file: String) throws -> TokenPlacement? {
        guard let n = m.node("apply") else { return nil }
        var a = try MappingReader(n, file: file, path: m.sub("apply"))
        let raw = try a.string("in") ?? "header"
        guard let loc = TokenPlacement.Location(rawValue: raw) else {
            throw CollectionError(.invalidValue, file: file, path: a.sub("in"), "expected 'header', 'query', 'cookie' or 'none'")
        }
        let name = try a.string("name")
        let value = try a.string("value")
        try a.finish()
        switch loc {
        case .none:
            return .cookieJar
        case .header:
            let n = name ?? "Authorization"
            let isAuthorization = n.caseInsensitiveCompare("Authorization") == .orderedSame
            return TokenPlacement(location: .header, name: n,
                                  value: value ?? (isAuthorization ? "Bearer {{accessToken}}" : "{{accessToken}}"))
        case .query, .cookie:
            guard let name, !name.isEmpty else {
                throw CollectionError(.missingKey, file: file, path: a.path, "missing 'name'")
            }
            return TokenPlacement(location: loc, name: name, value: value ?? "{{accessToken}}")
        }
    }

    private static func encodePlacement(_ t: TokenPlacement) -> YAMLValue {
        var p: [(String, YAMLValue)] = [("in", .string(t.location.rawValue))]
        if t.location != .none { p += [("name", .string(t.name)), ("value", .string(t.value))] }
        return .mapping(p)
    }

    private static func decodeBody(_ m: inout MappingReader, file: String) throws -> Body? {
        guard let n = m.node("body") else { return nil }
        var b = try MappingReader(n, file: file, path: m.sub("body"))
        let type = try b.requiredString("type")
        let body: Body
        switch type {
        case "none": body = .none
        case "json": body = .json(try b.requiredString("content"))
        case "form": body = .formURLEncoded(try decodeParameters(&b, key: "fields", file: file))
        case "multipart":
            body = .multipart(try (b.sequence("parts") ?? []).enumerated().map { i, n in
                let path = b.sub("parts[\(i)]")
                var p = try MappingReader(n, file: file, path: path)
                let name = try p.requiredString("name")
                let value = try p.string("value")
                let filePath = try p.string("file")
                let filename = try p.string("filename")
                let contentType = try p.string("contentType")
                let enabled = try p.bool("enabled") ?? true
                try p.finish()
                let content: MultipartPart.Content
                switch (value, filePath) {
                case (let v?, nil):
                    if filename != nil {
                        throw CollectionError(.invalidValue, file: file, path: path, "'filename' only applies to file parts")
                    }
                    content = .text(v)
                case (nil, let f?): content = .file(path: f, filename: filename)
                default:
                    throw CollectionError(.invalidValue, file: file, path: path, "a part needs exactly one of 'value' or 'file'")
                }
                return MultipartPart(name: name, content: content, contentType: contentType, enabled: enabled)
            })
        case "raw": body = .raw(content: try b.string("content") ?? "", contentType: try b.string("contentType"))
        case "file": body = .file(path: try b.requiredString("path"), contentType: try b.string("contentType"))
        case "graphql":
            body = .graphql(query: try b.requiredString("query"),
                            variables: try b.string("variables"),
                            operationName: try b.string("operationName"))
        default:
            throw CollectionError(.invalidValue, file: file, path: b.sub("type"),
                                  "unknown body type '\(type)' (none, json, form, multipart, raw, file, graphql)")
        }
        try b.finish()
        return body
    }

    private static func encodeBody(_ body: Body) -> YAMLValue {
        var p: [(String, YAMLValue)] = [("type", .string(body.typeName))]
        switch body {
        case .none: break
        case .json(let s): p.append(("content", .string(s)))
        case .formURLEncoded(let f): p.append(("fields", .sequence(f.map(encodeParameter))))
        case .multipart(let parts):
            p.append(("parts", .sequence(parts.map { part in
                var q: [(String, YAMLValue)] = [("name", .string(part.name))]
                switch part.content {
                case .text(let v): q.append(("value", .string(v)))
                case .file(let path, let filename):
                    q.append(("file", .string(path)))
                    if let f = filename { q.append(("filename", .string(f))) }
                }
                if let ct = part.contentType { q.append(("contentType", .string(ct))) }
                if !part.enabled { q.append(("enabled", .bool(false))) }
                return .mapping(q)
            })))
        case .raw(let s, let ct):
            p.append(("content", .string(s)))
            if let ct { p.append(("contentType", .string(ct))) }
        case .file(let path, let ct):
            p.append(("path", .string(path)))
            if let ct { p.append(("contentType", .string(ct))) }
        case .graphql(let query, let variables, let operationName):
            p.append(("query", .string(query)))
            if let variables { p.append(("variables", .string(variables))) }
            if let operationName { p.append(("operationName", .string(operationName))) }
        }
        return .mapping(p)
    }
}
