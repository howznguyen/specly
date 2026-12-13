// OAuth 2 authorization code with PKCE (RFC 6749 section 4.1, RFC 7636, RFC 8252 loopback redirect).
import Crypto
import Foundation
import SpeclyCore

/// A PKCE verifier and its S256 challenge (RFC 7636).
public struct PKCE: Equatable, Sendable {
    /// 43 characters: 32 random bytes in base64url without padding.
    public let verifier: String
    /// `base64url(SHA-256(ASCII(verifier)))`.
    public let challenge: String

    public init(verifier: String) {
        self.verifier = verifier
        self.challenge = Self.challenge(for: verifier)
    }

    /// The verifier made from `bytes` (32 random bytes).
    public init(bytes: [UInt8]) {
        self.init(verifier: Base64URL.encode(bytes))
    }

    /// The S256 challenge of `verifier`.
    public static func challenge(for verifier: String) -> String {
        Base64URL.encode(Array(SHA256.hash(data: Data(verifier.utf8))))
    }
}

/// base64url without padding (RFC 4648 section 5).
public enum Base64URL {
    public static func encode(_ bytes: [UInt8]) -> String {
        Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Builds the authorize URL and reads the redirect. No state; ``AuthSession`` runs the sign-in.
enum AuthorizationCode {
    /// The default loopback redirect path.
    static let defaultPath = "/callback"

    /// `authorizationURL` with `response_type`, `client_id`, `redirect_uri`, `scope`, `audience`, `state`,
    /// `code_challenge`, `code_challenge_method`, then the extra parameters, in that order (RFC 3986 encoded).
    static func authorizeURL(_ s: OAuth2Settings, authorizationURL: String, redirectURI: String, state: String,
                             pkce: PKCE?, resolver: VariableResolver) throws -> String {
        var query: [(String, String)] = [("response_type", "code")]
        if let id = s.clientID { query.append(("client_id", try resolver.resolve(id, location: "auth clientId"))) }
        query.append(("redirect_uri", redirectURI))
        if let scope = s.scope, !scope.isEmpty { query.append(("scope", try resolver.resolve(scope, location: "auth scope"))) }
        if let audience = s.audience, !audience.isEmpty {
            query.append(("audience", try resolver.resolve(audience, location: "auth audience")))
        }
        query.append(("state", state))
        if let pkce {
            query.append(("code_challenge", pkce.challenge))
            query.append(("code_challenge_method", "S256"))
        }
        for p in s.authorizationParameters where p.enabled {
            query.append((p.name, try resolver.resolve(p.value, location: "auth authorizationParameters.\(p.name)")))
        }
        return VariableResolver.appendQuery(query, to: authorizationURL)
    }

    /// The code from the redirect's query. The state is checked first, so a forged error cannot end a sign-in either.
    static func code(from query: [URLQueryItem], expectedState: String) throws -> String {
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        guard value("state") == expectedState else {
            throw AuthError(.stateMismatch, value("state") == nil
                ? "the sign-in redirect has no state" : "the sign-in redirect's state is not the one sent")
        }
        if let error = value("error") {
            let description = value("error_description")
            var message = "the authorization server answered \(error)"
            if let description { message += " (\(description))" }
            throw AuthError(.authorizationFailed, message, oauthError: error, oauthErrorDescription: description)
        }
        guard let code = value("code"), !code.isEmpty else {
            throw AuthError(.authorizationFailed, "the sign-in redirect has no code")
        }
        return code
    }
}
