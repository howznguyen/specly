import Foundation
import SpeclyCore

/// Endpoints and capabilities read from an OpenID Connect discovery document (or OAuth 2 authorization server
/// metadata, RFC 8414). Plain values, so OAuth settings can be filled from them without a dependency on SpeclyAuth.
public struct OIDCConfiguration: Sendable, Codable, Equatable {
    public var issuer: String?
    public var authorizationEndpoint: String?
    public var tokenEndpoint: String?
    public var deviceAuthorizationEndpoint: String?
    public var userinfoEndpoint: String?
    public var jwksURI: String?
    public var revocationEndpoint: String?
    public var endSessionEndpoint: String?
    /// `grant_types_supported`. When the document leaves it out, the OpenID Connect default
    /// `["authorization_code", "implicit"]` (see ``grantTypesDeclared``).
    public var grantTypesSupported: [String]
    /// `false` when ``grantTypesSupported`` is the default, not what the provider wrote.
    public var grantTypesDeclared: Bool
    public var scopesSupported: [String]
    public var responseTypesSupported: [String]
    /// `token_endpoint_auth_methods_supported`, default `["client_secret_basic"]`.
    public var tokenEndpointAuthMethodsSupported: [String]
    public var codeChallengeMethodsSupported: [String]

    public init(
        issuer: String? = nil, authorizationEndpoint: String? = nil, tokenEndpoint: String? = nil,
        deviceAuthorizationEndpoint: String? = nil, userinfoEndpoint: String? = nil, jwksURI: String? = nil,
        revocationEndpoint: String? = nil, endSessionEndpoint: String? = nil,
        grantTypesSupported: [String] = OIDCDiscovery.defaultGrantTypes, grantTypesDeclared: Bool = false,
        scopesSupported: [String] = [], responseTypesSupported: [String] = [],
        tokenEndpointAuthMethodsSupported: [String] = ["client_secret_basic"], codeChallengeMethodsSupported: [String] = []
    ) {
        self.issuer = issuer
        self.authorizationEndpoint = authorizationEndpoint
        self.tokenEndpoint = tokenEndpoint
        self.deviceAuthorizationEndpoint = deviceAuthorizationEndpoint
        self.userinfoEndpoint = userinfoEndpoint
        self.jwksURI = jwksURI
        self.revocationEndpoint = revocationEndpoint
        self.endSessionEndpoint = endSessionEndpoint
        self.grantTypesSupported = grantTypesSupported
        self.grantTypesDeclared = grantTypesDeclared
        self.scopesSupported = scopesSupported
        self.responseTypesSupported = responseTypesSupported
        self.tokenEndpointAuthMethodsSupported = tokenEndpointAuthMethodsSupported
        self.codeChallengeMethodsSupported = codeChallengeMethodsSupported
    }
}

/// Something wrong with a discovery document. Reading continues past every problem.
public struct OIDCProblem: Sendable, Codable, Equatable {
    public enum Code: String, Sendable, Codable, Equatable {
        /// The body is not JSON.
        case notJSON
        /// The JSON is not an object.
        case notAnObject
        case missingIssuer
        /// `issuer` is not the URL the document was looked up for (OpenID Connect Discovery 1.0, section 4.3).
        case issuerMismatch
        case missingTokenEndpoint
        case missingAuthorizationEndpoint
        /// An endpoint that is not an absolute `https` URL (`http` is allowed on loopback hosts). It is left out.
        case invalidURL
        /// A field of the wrong JSON type. It is left out (defaults apply).
        case wrongType
    }

    public var code: Code
    /// The document field (`token_endpoint`), when the problem is about one.
    public var field: String?

    public init(_ code: Code, field: String? = nil) {
        self.code = code
        self.field = field
    }
}

/// The result of ``OIDCDiscovery/discover(_:)``.
public struct OIDCDiscoveryResult: Sendable, Equatable {
    public enum Outcome: String, Sendable, Codable, Equatable {
        /// A document with no problems.
        case found
        /// A document was read, with ``OIDCDiscoveryResult/problems``; the usable values are in the configuration.
        case partial
        /// A document was fetched but nothing usable is in it.
        case invalid
        /// No discovery document at any of the URLs tried.
        case notFound
        /// The document needs credentials (401/403).
        case needsAuth
        /// The server could not be reached.
        case networkError
    }

    public var outcome: Outcome
    /// The URL the document was read from.
    public var documentURL: URL?
    public var configuration: OIDCConfiguration?
    public var problems: [OIDCProblem]
    /// Every request made, in order.
    public var attempts: [ProbeAttempt]
}

/// Finds and reads `/.well-known/openid-configuration` through a ``SpecFetcher``.
/// Pinned by `fixtures/openapi/security/oidc/`.
public struct OIDCDiscovery: Sendable {
    /// The OpenID Connect default for a missing `grant_types_supported`.
    public static let defaultGrantTypes = ["authorization_code", "implicit"]
    static let accept = "application/json"

    public let fetcher: any SpecFetcher

    public init(fetcher: any SpecFetcher) {
        self.fetcher = fetcher
    }

    /// The URLs tried, in order, and the issuer each expects. A URL with a `/.well-known/` path is used as is (the
    /// issuer is the part before it). Otherwise it is the issuer: `<issuer>/.well-known/openid-configuration`, then the
    /// RFC 8414 form `<origin>/.well-known/oauth-authorization-server<issuer path>`.
    public static func documentURLs(for input: URL) -> [(url: URL, issuer: String)] {
        let text = input.absoluteString
        if let range = text.range(of: "/.well-known/") {
            var issuer = String(text[..<range.lowerBound])
            // RFC 8414 puts the issuer path after the well-known name.
            if text.contains("/.well-known/oauth-authorization-server/"),
               let suffix = text.components(separatedBy: "/.well-known/oauth-authorization-server").last {
                issuer += suffix
            }
            return [(input, issuer)]
        }
        var issuer = text
        while issuer.hasSuffix("/") { issuer.removeLast() }
        var out: [(url: URL, issuer: String)] = []
        if let url = URL(string: issuer + "/.well-known/openid-configuration") { out.append((url, issuer)) }
        if var components = URLComponents(url: input, resolvingAgainstBaseURL: false) {
            var path = components.path
            while path.hasSuffix("/") { path.removeLast() }
            components.path = "/.well-known/oauth-authorization-server" + path
            components.query = nil
            components.fragment = nil
            if let url = components.url { out.append((url, issuer)) }
        }
        return out
    }

    /// Fetches the first discovery document that answers and reads it.
    public func discover(_ input: URL) async -> OIDCDiscoveryResult {
        var attempts: [ProbeAttempt] = []
        var authURL: URL?
        for (url, issuer) in Self.documentURLs(for: input) {
            let response: FetchResponse
            do {
                response = try await fetcher.fetch(FetchRequest(url: url, headers: [HTTPHeader("Accept", Self.accept)]))
            } catch {
                attempts.append(ProbeAttempt(url: url.absoluteString, result: .networkError, detail: "\(error)"))
                return OIDCDiscoveryResult(outcome: .networkError, documentURL: nil, configuration: nil, problems: [], attempts: attempts)
            }
            switch response.status {
            case 200..<300:
                let (configuration, problems) = Self.read(response.body, expectedIssuer: issuer)
                let outcome: OIDCDiscoveryResult.Outcome = configuration == nil ? .invalid : problems.isEmpty ? .found : .partial
                attempts.append(ProbeAttempt(url: url.absoluteString, result: configuration == nil ? .notASpec : .found, status: response.status))
                return OIDCDiscoveryResult(outcome: outcome, documentURL: url, configuration: configuration, problems: problems, attempts: attempts)
            case 401, 403:
                attempts.append(ProbeAttempt(url: url.absoluteString, result: .needsAuth, status: response.status,
                                             detail: AuthChallenge.parse(response.header("WWW-Authenticate")).first?.scheme))
                if authURL == nil { authURL = url }
            case 404, 405, 410:
                attempts.append(ProbeAttempt(url: url.absoluteString, result: .notFound, status: response.status))
            default:
                attempts.append(ProbeAttempt(url: url.absoluteString, result: .httpError, status: response.status))
            }
        }
        return OIDCDiscoveryResult(outcome: authURL == nil ? .notFound : .needsAuth, documentURL: authURL, configuration: nil,
                                   problems: [], attempts: attempts)
    }

    /// Reads a discovery document. `nil` configuration when the body is not a JSON object or has no usable endpoint.
    /// `expectedIssuer` (when given) must equal the document's `issuer`, ignoring one trailing `/`.
    public static func read(_ data: Data, expectedIssuer: String? = nil) -> (OIDCConfiguration?, [OIDCProblem]) {
        let node: JSONNode
        do {
            node = try JSONNode.parseJSON(data)
        } catch {
            return (nil, [OIDCProblem(.notJSON)])
        }
        guard node.objectValue != nil else { return (nil, [OIDCProblem(.notAnObject)]) }
        var problems: [OIDCProblem] = []

        func string(_ field: String) -> String? {
            guard let value = node[field], value != .null else { return nil }
            guard let text = value.stringValue else {
                problems.append(OIDCProblem(.wrongType, field: field))
                return nil
            }
            return text
        }
        func endpoint(_ field: String) -> String? {
            guard let text = string(field) else { return nil }
            guard isAllowedEndpoint(text) else {
                problems.append(OIDCProblem(.invalidURL, field: field))
                return nil
            }
            return text
        }
        func strings(_ field: String) -> [String]? {
            guard let value = node[field], value != .null else { return nil }
            guard let items = value.arrayValue, items.allSatisfy({ $0.stringValue != nil }) else {
                problems.append(OIDCProblem(.wrongType, field: field))
                return nil
            }
            return items.compactMap(\.stringValue)
        }

        var configuration = OIDCConfiguration()
        configuration.issuer = string("issuer")
        configuration.authorizationEndpoint = endpoint("authorization_endpoint")
        configuration.tokenEndpoint = endpoint("token_endpoint")
        configuration.deviceAuthorizationEndpoint = endpoint("device_authorization_endpoint")
        configuration.userinfoEndpoint = endpoint("userinfo_endpoint")
        configuration.jwksURI = endpoint("jwks_uri")
        configuration.revocationEndpoint = endpoint("revocation_endpoint")
        configuration.endSessionEndpoint = endpoint("end_session_endpoint")
        if let grants = strings("grant_types_supported") {
            configuration.grantTypesSupported = grants
            configuration.grantTypesDeclared = true
        }
        configuration.scopesSupported = strings("scopes_supported") ?? []
        configuration.responseTypesSupported = strings("response_types_supported") ?? []
        configuration.tokenEndpointAuthMethodsSupported = strings("token_endpoint_auth_methods_supported") ?? ["client_secret_basic"]
        configuration.codeChallengeMethodsSupported = strings("code_challenge_methods_supported") ?? []

        if let issuer = configuration.issuer {
            if let expected = expectedIssuer, trimmed(issuer) != trimmed(expected) {
                problems.append(OIDCProblem(.issuerMismatch, field: "issuer"))
            }
        } else if !problems.contains(where: { $0.field == "issuer" }) {
            problems.append(OIDCProblem(.missingIssuer, field: "issuer"))
        }
        if configuration.tokenEndpoint == nil, !problems.contains(where: { $0.field == "token_endpoint" }) {
            problems.append(OIDCProblem(.missingTokenEndpoint, field: "token_endpoint"))
        }
        if configuration.authorizationEndpoint == nil, !problems.contains(where: { $0.field == "authorization_endpoint" }) {
            problems.append(OIDCProblem(.missingAuthorizationEndpoint, field: "authorization_endpoint"))
        }
        let endpoints = [
            configuration.authorizationEndpoint, configuration.tokenEndpoint, configuration.deviceAuthorizationEndpoint,
            configuration.userinfoEndpoint,
        ]
        guard endpoints.contains(where: { $0 != nil }) else { return (nil, problems) }
        return (configuration, problems)
    }

    /// Absolute `https`, or `http` on a loopback host (local dev servers).
    static func isAllowedEndpoint(_ text: String) -> Bool {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host, !host.isEmpty else { return false }
        if scheme == "https" { return true }
        return scheme == "http" && SpecDiscovery.isLoopback(host)
    }

    private static func trimmed(_ text: String) -> String {
        text.hasSuffix("/") ? String(text.dropLast()) : text
    }
}
