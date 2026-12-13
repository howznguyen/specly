import Foundation
import SpeclyCore

/// How an OpenAPI spec classifies authentication for one operation after applying operation-level
/// `security` over top-level `spec.security`.
public enum OperationAuthRequirement: String, Sendable, Codable, Equatable {
    /// Every effective security alternative requires at least one security scheme.
    case required
    /// Effective security includes an empty requirement (`{}`), so anonymous calls are allowed.
    case optionalAnonymous
    /// No security applies: neither the operation nor the spec declares one, or the operation
    /// explicitly overrides top-level security with `security: []`.
    case nonePublic

    /// True only when the spec requires authentication (false for public and anonymous-optional operations).
    public var requiresAuth: Bool { self == .required }
}

extension APISpec {
    /// Effective security requirements for `operation`: its own `security` when present, else top-level `security`.
    public func effectiveSecurity(for operation: APIOperation) -> [SecurityRequirement] {
        operation.security ?? security
    }

    /// Classifies `operation`'s OpenAPI security requirement into `.required`, `.optionalAnonymous`, or `.nonePublic`.
    public func authRequirement(for operation: APIOperation) -> OperationAuthRequirement {
        let requirements = effectiveSecurity(for: operation)
        if requirements.isEmpty { return .nonePublic }
        if requirements.contains(where: { $0.schemes.isEmpty }) { return .optionalAnonymous }
        return .required
    }

    /// True when the OpenAPI spec requires authentication for `operation` (false for public or anonymous-optional endpoints).
    public func requiresAuth(for operation: APIOperation) -> Bool {
        authRequirement(for: operation).requiresAuth
    }
}

/// One challenge from a `WWW-Authenticate` header (RFC 9110 section 11.6.1), for example `Basic realm="docs"`.
public struct AuthChallenge: Sendable, Codable, Equatable {
    public enum Kind: String, Sendable, Codable, Equatable {
        case basic, bearer, other
    }

    /// The scheme as written (`Basic`, `Bearer`, `Digest`).
    public var scheme: String
    public var kind: Kind
    /// The `realm` parameter, when given.
    public var realm: String?
    /// All parameters, names lowercased, quoted values unquoted (`error`, `error_description`, `scope`, ...).
    public var parameters: [String: String]
    /// A token68 value instead of parameters (`Negotiate abc==`).
    public var token68: String?

    public init(scheme: String, realm: String? = nil, parameters: [String: String] = [:], token68: String? = nil) {
        self.scheme = scheme
        switch scheme.lowercased() {
        case "basic": kind = .basic
        case "bearer": kind = .bearer
        default: kind = .other
        }
        self.realm = realm ?? parameters["realm"]
        self.parameters = parameters
        self.token68 = token68
    }

    /// Every challenge in a header value, in order. Empty for `nil`, an empty value or text that is not a challenge.
    /// Pinned by `fixtures/openapi/security/challenges.yaml`.
    public static func parse(_ header: String?) -> [AuthChallenge] {
        guard let header else { return [] }
        var scanner = ChallengeScanner(Array(header.unicodeScalars))
        return scanner.challenges()
    }
}

/// Credentials for fetching a spec (or a docs page) that needs sign-in. Sent only to the origin they were saved for.
public enum SpecCredentials: Sendable, Codable, Equatable {
    /// `Authorization: Basic base64(username:password)`.
    case basic(username: String, password: String)
    /// `Authorization: Bearer <token>`.
    case bearer(token: String)
    /// A key in a header of the given name.
    case apiKey(header: String, value: String)

    /// The headers these credentials add to a request.
    public var headers: [HTTPHeader] {
        switch self {
        case .basic(let username, let password):
            [HTTPHeader("Authorization", "Basic " + Data("\(username):\(password)".utf8).base64EncodedString())]
        case .bearer(let token):
            [HTTPHeader("Authorization", "Bearer \(token)")]
        case .apiKey(let header, let value):
            [HTTPHeader(header, value)]
        }
    }

    /// The key credentials are stored and matched under: `scheme://host` plus `:port` when it is not the default
    /// (`https://docs.example.com`, `http://localhost:18090`). Lowercased.
    public static func origin(of url: URL) -> String {
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased() ?? ""
        let defaultPort = scheme == "https" ? 443 : scheme == "http" ? 80 : nil
        let port = url.port.flatMap { $0 == defaultPort ? nil : $0 }
        return "\(scheme)://\(host)" + (port.map { ":\($0)" } ?? "")
    }
}

// MARK: - Header scanning

/// RFC 9110 challenge grammar: `scheme [ token68 / #auth-param ]`, challenges and parameters both comma-separated.
private struct ChallengeScanner {
    let chars: [Unicode.Scalar]
    var index = 0

    init(_ chars: [Unicode.Scalar]) {
        self.chars = chars
    }

    static let separators: Set<Unicode.Scalar> = [" ", "\t", ",", "=", "\""]

    var atEnd: Bool { index >= chars.count }
    var current: Unicode.Scalar? { atEnd ? nil : chars[index] }

    mutating func skipSpaces() {
        while let c = current, c == " " || c == "\t" { index += 1 }
    }

    mutating func skipSpacesAndCommas() {
        while let c = current, c == " " || c == "\t" || c == "," { index += 1 }
    }

    mutating func token() -> String {
        var out = String.UnicodeScalarView()
        while let c = current, !Self.separators.contains(c) {
            out.append(c)
            index += 1
        }
        return String(out)
    }

    mutating func quoted() -> String {
        index += 1  // opening quote
        var out = String.UnicodeScalarView()
        while let c = current, c != "\"" {
            if c == "\\", index + 1 < chars.count {
                index += 1
                out.append(chars[index])
            } else {
                out.append(c)
            }
            index += 1
        }
        if current == "\"" { index += 1 }
        return String(out)
    }

    mutating func challenges() -> [AuthChallenge] {
        var out: [AuthChallenge] = []
        skipSpacesAndCommas()
        var pendingScheme: String?
        while !atEnd || pendingScheme != nil {
            let scheme = pendingScheme ?? token()
            pendingScheme = nil
            guard !scheme.isEmpty else {
                // Not a token here (stray `=` or quote): skip one character.
                index += 1
                skipSpacesAndCommas()
                continue
            }
            var parameters: [String: String] = [:]
            var token68: String?
            skipSpaces()
            var first = true
            while !atEnd {
                if current == "," {
                    skipSpacesAndCommas()
                    first = false
                    continue
                }
                let start = index
                let name = token()
                skipSpaces()
                if current == "=" {
                    // `name=value` or token68 padding (`abc==`).
                    let afterEquals = index + 1
                    let next = afterEquals < chars.count ? chars[afterEquals] : nil
                    if next == nil || next == "=" || next == "," {
                        var value = name
                        while current == "=" {
                            value += "="
                            index += 1
                        }
                        if first { token68 = value }
                        skipSpaces()
                        first = false
                        continue
                    }
                    index += 1
                    skipSpaces()
                    let value = current == "\"" ? quoted() : token()
                    if !name.isEmpty { parameters[name.lowercased()] = value }
                    skipSpaces()
                    first = false
                    continue
                }
                if name.isEmpty {
                    index = max(index, start + 1)
                    continue
                }
                if first, current == nil || current == "," {
                    token68 = name
                    first = false
                    continue
                }
                // A bare token after a comma starts the next challenge.
                pendingScheme = name
                break
            }
            out.append(AuthChallenge(scheme: scheme, parameters: parameters, token68: token68))
            skipSpacesAndCommas()
        }
        return out
    }
}
