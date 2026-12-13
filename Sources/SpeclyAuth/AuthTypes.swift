// SpeclyAuth: identities' sessions. Login flows and OAuth 2 tokens, refresh on expiry, one resend after a 401,
// and a cookie jar per identity. Depends only on SpeclyCore and SpeclyHTTP.
import Foundation
import SpeclyCore
import SpeclyHTTP

/// Which token state and cookie jar a send uses.
public struct AuthSessionKey: Hashable, Sendable, Codable {
    /// The collection's ``SpeclyCollection/secretScope``, or a spec source id in live mode (no collection on disk).
    public var source: String
    public var environment: String?
    public var identity: String?

    public init(source: String, environment: String? = nil, identity: String? = nil) {
        self.source = source
        self.environment = environment
        self.identity = identity
    }
}

/// Token state of one auth flow in one session. Cached as JSON in the ``SecretStore``
/// (``SecretKey/authCache(collection:environment:identity:flowKey:)``) so a relaunch does not force a login.
public struct TokenState: Codable, Equatable, Sendable {
    public var accessToken: String?
    public var refreshToken: String?
    public var tokenType: String?
    /// Nil: the token does not expire (or its lifetime is unknown).
    public var expiresAt: Date?
    public var obtainedAt: Date
    public var scope: String?
    /// The session's cookies right after the login, so a cookie session also survives a relaunch.
    public var cookies: [Cookie]

    public init(accessToken: String? = nil, refreshToken: String? = nil, tokenType: String? = nil, expiresAt: Date? = nil,
                obtainedAt: Date, scope: String? = nil, cookies: [Cookie] = []) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.tokenType = tokenType
        self.expiresAt = expiresAt
        self.obtainedAt = obtainedAt
        self.scope = scope
        self.cookies = cookies
    }

    /// True when the token does not expire within `skew` of `now`.
    public func isFresh(at now: Date, skew: Duration) -> Bool {
        guard let expiresAt else { return true }
        return expiresAt.timeIntervalSince(now) > skew.seconds
    }
}

/// Settings for every session of an ``AuthSessions`` registry.
public struct AuthSessionOptions: Sendable {
    /// A token that expires within this is renewed before sending. Default 5 s.
    public var expirySkew: Duration
    /// Read and write ``TokenState`` through the secret store. Default true.
    public var cacheTokens: Bool
    /// For the login, refresh and token calls. The session sets `cookieJar` and `identity`.
    public var transportOptions: TransportOptions
    /// The clock, for expiry.
    public var now: @Sendable () -> Date
    /// Opens the authorize URL of an OAuth 2 `authorization_code` sign-in in the user's browser. The core never opens
    /// anything itself. Nil (CLI, CI): such a sign-in fails with ``AuthError/Code/browserUnavailable``.
    public var openURL: (@Sendable (URL) async throws -> Void)?
    /// How long a browser sign-in may take before it fails with ``AuthError/Code/timedOut``. Default 5 minutes.
    public var authorizationTimeout: Duration
    /// Random bytes for the PKCE verifier and the `state` value. Default: the system's secure generator.
    public var randomBytes: @Sendable (Int) -> [UInt8]

    public init(expirySkew: Duration = .seconds(5), cacheTokens: Bool = true,
                transportOptions: TransportOptions = TransportOptions(), now: @escaping @Sendable () -> Date = { Date() },
                openURL: (@Sendable (URL) async throws -> Void)? = nil, authorizationTimeout: Duration = .seconds(300),
                randomBytes: @escaping @Sendable (Int) -> [UInt8] = AuthSessionOptions.systemRandomBytes) {
        self.expirySkew = expirySkew
        self.cacheTokens = cacheTokens
        self.transportOptions = transportOptions
        self.now = now
        self.openURL = openURL
        self.authorizationTimeout = authorizationTimeout
        self.randomBytes = randomBytes
    }

    /// `count` bytes from `SystemRandomNumberGenerator` (a cryptographically secure source on Apple platforms and Linux).
    public static let systemRandomBytes: @Sendable (Int) -> [UInt8] = { count in
        var g = SystemRandomNumberGenerator()
        return (0..<count).map { _ in UInt8.random(in: .min ... .max, using: &g) }
    }
}

/// One login, refresh or token call made for a send.
public struct AuthExchange: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// The request of a ``LoginFlow``.
        case login
        /// The refresh request of a ``LoginFlow``, or an OAuth 2 `refresh_token` grant.
        case refresh
        /// An OAuth 2 token request for a new token (`client_credentials`, an authorization code, or a configured
        /// refresh token).
        case token
        /// The OpenID Connect discovery document read to find the OAuth 2 endpoints.
        case discovery
    }

    public var kind: Kind
    /// The exchange as sent and received, like any other exchange.
    public var response: ResponseRecord

    public init(kind: Kind, response: ResponseRecord) {
        self.kind = kind
        self.response = response
    }
}

/// Progress of a send through a session.
public enum AuthEvent: Sendable {
    /// A login, refresh or token call is starting.
    case loginStarted(AuthExchange.Kind)
    /// It finished (with any status; a failure then throws).
    case loginFinished(AuthExchange)
    /// The request got a 401; the token was renewed and the request is sent once more.
    case unauthorizedResend
    /// An OAuth 2 sign-in is waiting for the user in the browser (``AuthSessionOptions/openURL`` was called with this
    /// URL). Cancel it with ``AuthSession/cancelAuthorization()``.
    case awaitingBrowser(URL)
    /// A progress event of the user's request.
    case transport(TransportEvent)
}

/// The result of a send through a session.
public struct AuthorizedResponse: Sendable {
    /// The final response to the user's request.
    public var response: ResponseRecord
    /// The login, refresh and token calls made for this send, in order. Sends that joined another send's login
    /// list that login too.
    public var authExchanges: [AuthExchange]
    /// True when a 401 caused the one resend.
    public var resent: Bool
    /// True when the resend got a 401 too. ``response`` is that second 401, shown like any response; nothing more is sent.
    public var unauthorizedAfterResend: Bool

    public init(response: ResponseRecord, authExchanges: [AuthExchange], resent: Bool, unauthorizedAfterResend: Bool = false) {
        self.response = response
        self.authExchanges = authExchanges
        self.resent = resent
        self.unauthorizedAfterResend = unauthorizedAfterResend
    }
}

/// Why authenticating failed. Resolution and transport errors are passed through unchanged.
public struct AuthError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Code: String, Codable, Sendable {
        /// The login or token endpoint answered with a status other than 2xx.
        case loginFailed
        /// The token was not found where the flow says.
        case extractionFailed
        /// The refresh call failed and there is no login to fall back to.
        case refreshFailed
        /// The identity named for a send is not defined in the environment.
        case unknownIdentity
        /// The OAuth 2 grant cannot be sent (yet).
        case unsupportedGrant
        /// The flow is incomplete, for example OAuth 2 without `tokenUrl`.
        case invalidFlow
        /// The authorization server sent the browser back with `error` (``AuthError/oauthError``), for example
        /// `access_denied`, or without a code.
        case authorizationFailed
        /// The redirect's `state` is not the one sent: the response is not for this sign-in. Nothing is exchanged.
        case stateMismatch
        /// The browser sign-in did not come back within ``AuthSessionOptions/authorizationTimeout``.
        case timedOut
        /// The browser sign-in was cancelled (``AuthSession/cancelAuthorization()``, or the task was cancelled).
        case cancelled
        /// A browser sign-in is needed but there is no ``AuthSessionOptions/openURL``, or it failed.
        case browserUnavailable
        /// The OpenID Connect discovery document could not be read or has no endpoint needed.
        case discoveryFailed
    }

    public var code: Code
    public var message: String
    /// The response that caused the error, when there is one.
    public var response: ResponseRecord?
    /// The OAuth 2 `error` code from the authorize redirect or the token endpoint (`access_denied`, `invalid_grant`).
    public var oauthError: String?
    /// The OAuth 2 `error_description`, when sent.
    public var oauthErrorDescription: String?

    public init(_ code: Code, _ message: String, response: ResponseRecord? = nil, oauthError: String? = nil,
                oauthErrorDescription: String? = nil) {
        self.code = code
        self.message = message
        self.response = response
        self.oauthError = oauthError
        self.oauthErrorDescription = oauthErrorDescription
    }

    public var description: String { "\(code.rawValue): \(message)" }

    /// The language-neutral shape for the core API.
    public var info: CoreErrorInfo { CoreErrorInfo(code: code.rawValue, message: message) }
}

extension Duration {
    var seconds: Double {
        let (s, atto) = components
        return Double(s) + Double(atto) / 1e18
    }
}

/// A stable 16-hex-digit key for an auth flow: FNV-1a 64 of its JSON with sorted keys. Editing the flow changes the key,
/// which drops its cached token.
public enum AuthFlowKey {
    public static func key(for flow: Auth) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = (try? enc.encode(flow)) ?? Data(flow.typeName.utf8)
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01B3
        }
        let hex = String(hash, radix: 16)
        return String(repeating: "0", count: 16 - hex.count) + hex
    }
}
