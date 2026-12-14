import SpeclyCore

/// Finds values that look like credentials but would be written to a file, so the import report can offer to move
/// them into the secret store. A value made only of `{{templates}}` is never a candidate (it already points elsewhere).
enum SecretHeuristics {
    /// Name parts that suggest a credential (compared lower-cased, with `-` and `_` removed).
    static let words = ["token", "secret", "password", "passwd", "apikey", "accesskey", "privatekey", "clientsecret",
                        "credential", "auth", "session", "cookie"]
    /// Header names whose value is a credential.
    static let headers: Set<String> = ["authorization", "proxy-authorization", "cookie", "x-api-key", "api-key", "apikey",
                                       "x-auth-token", "x-access-token"]

    static func looksSecret(name: String) -> Bool {
        let n = name.lowercased().filter { $0 != "-" && $0 != "_" && $0 != "." }
        return words.contains { n.contains($0) } || n.hasSuffix("key")
    }

    /// True when the value is empty or only templates and spaces.
    static func isOnlyTemplates(_ value: String) -> Bool {
        var rest = Substring(value)
        while let open = rest.range(of: "{{") {
            if !rest[..<open.lowerBound].allSatisfy({ $0 == " " }) { return false }
            guard let close = rest[open.upperBound...].range(of: "}}") else { return false }
            rest = rest[close.upperBound...]
        }
        return rest.allSatisfy { $0 == " " }
    }

    /// Literal credential values in a request's auth and headers.
    static func candidates(in request: Request, path: String, location: String) -> [ImportReport.SecretCandidate] {
        var out = authCandidates(request.auth, path: path, location: location)
        for h in request.headers where headers.contains(h.name.lowercased()) && !isOnlyTemplates(literalPart(h.value)) {
            out.append(.init(path: path, location: location, what: "header \(h.name)"))
        }
        return out
    }

    static func authCandidates(_ auth: Auth, path: String, location: String) -> [ImportReport.SecretCandidate] {
        func check(_ value: String?, _ what: String) -> [ImportReport.SecretCandidate] {
            guard let value, !isOnlyTemplates(value) else { return [] }
            return [.init(path: path, location: location, what: what)]
        }
        switch auth {
        case .bearer(let t): return check(t, "auth token")
        case .basic(_, let p): return check(p, "auth password")
        case .apiKey(_, let v, _): return check(v, "auth API key")
        case .oauth2(let o): return check(o.clientSecret, "auth client secret") + check(o.refreshToken, "auth refresh token")
        case .awsSigV4(let s): return check(s.secretAccessKey, "auth AWS secret access key") + check(s.sessionToken, "auth AWS session token")
        default: return []
        }
    }

    /// `Bearer abc` -> `abc`, `Basic xyz` -> `xyz`: the part after a scheme word.
    static func literalPart(_ value: String) -> String {
        let parts = value.split(separator: " ", maxSplits: 1)
        if parts.count == 2, ["bearer", "basic", "token", "digest"].contains(parts[0].lowercased()) { return String(parts[1]) }
        return value
    }
}
