# SpeclyAuth contract (round 4, specly-worker-0)

**Revision 2** (t42 follow-ups): reserved `@` secret keys, a second 401 is returned (not thrown), `unknownIdentity`,
dev server revoke endpoints. Deltas are marked "rev 2".

**Revision 3** (round 7, specly-worker-1): OAuth 2 authorization code with PKCE and OIDC discovery. Additive only;
see section 5.

Stable from this version. Any change is announced to t42 first. Names are final; doc comments in code may add detail.

## 1. Where things live

| Type | Target | Who uses it |
|---|---|---|
| `Identity`, `Environment.identities`, `Environment.defaultIdentity` | SpeclyCore | worker-2 (picker, editor), worker-1 |
| `Auth.login(LoginFlow)`, `LoginFlow`, `LoginRequest`, `TokenExtraction`, `TokenPlacement` | SpeclyCore | worker-1 (proposes flows from `securitySchemes`), worker-2 (editor) |
| `OAuth2Settings` (extended), `OAuth2ClientAuthentication` | SpeclyCore | worker-1, worker-2 |
| `JSONPath` (subset), `SecretKey.identity(...)` helpers | SpeclyCore | everyone |
| `AuthSession`, `AuthSessions`, `AuthenticatedSender`, `TokenState`, `AuthError`, `AuthEvent`, `AuthorizedResponse` | SpeclyAuth | app, CLI, MCP |

SpeclyAuth depends only on SpeclyCore and SpeclyHTTP. The model stays in SpeclyCore so the YAML format, the JSON schema and the OpenAPI side need no network code.

## 2. Model (SpeclyCore)

### Identity

Why it differs from the brief's `Identity { name, auth, login }`: the login flow is usually the same for every account of an
environment, and the spec says auth is inherited collection > folder > request with a different login per folder. So the **flow**
lives in `Auth` (collection, folder or request), and an **identity** only carries the values that differ between accounts
(`username`, `password`, `clientSecret`, a static `token`, ...). A folder that uses another login still runs as the selected identity.
An identity-level `auth` override can be added later as an optional field without breaking files.

```swift
public struct Identity: Codable, Equatable, Hashable, Sendable {
    /// `[A-Za-z0-9_-]+`, unique in the environment. Shown as `as: <name>`.
    public var name: String
    public var description: String?
    /// Values for this account. Secret ones live in the SecretStore under ``SecretKey/identity(collection:environment:identity:name:)``.
    public var variables: [EnvironmentVariable]
}

extension Environment {
    public var identities: [Identity]          // sorted as in the file, default []
    public var defaultIdentity: String?        // must name an identity when set
    public func identity(named: String) -> Identity?
}
```

On disk (`environments/dev.yaml`, `format: 1` unchanged, both keys optional, written after `variables`):

```yaml
description: Local dev
variables:
  - name: baseUrl
    value: http://localhost:18090
defaultIdentity: admin
identities:
  - name: admin
    description: Full access
    variables:
      - name: username
        value: admin@specly.dev
      - name: password
        secret: true
  - name: member
    variables:
      - name: username
        value: member@specly.dev
      - name: password
        secret: true
```

Secret keys (no secret value is ever written to a file):

| What | `SecretKey(collection, environment, name)` name |
|---|---|
| Identity variable `password` of `admin` | `@identity.admin.password` (rev 2: `@` prefix) |
| Cached token state, with identity | `@identity.admin.auth.<flowKey>` (rev 2) |
| Cached token state, no identity | `@auth.<flowKey>` (rev 2) |

rev 2: names starting with `@` (`SecretKey.reservedPrefix`) are Specly's own. A variable name (collection, folder,
request, environment or identity) may not start with `@` (`invalidValue` when reading), so a user variable such as
`identity.admin.password` (dots stay allowed, Postman imports use them) never shares a key with these.

`flowKey` is 16 lower-case hex chars: FNV-1a 64 of the flow's canonical JSON (sorted keys, no spaces, `/` not escaped, defaults filled in). Editing the flow drops the cache.
Helpers: `SecretKey.identity(collection:environment:identity:name:)`, `SecretKey.authCache(collection:environment:identity:flowKey:)`.

**Variable precedence** when an identity is active: request > folders > **identity** > environment > collection.
`VariableResolver.init(request:folders:collection:environment:identity:secrets:collectionID:dynamic:)` gains `identity: Identity? = nil`.

### Auth

```swift
public enum Auth {
    case none, inherit, bearer(token:), basic(username:password:), apiKey(name:value:location:)  // unchanged
    case oauth2(OAuth2Settings)   // now sendable through SpeclyAuth
    case login(LoginFlow)         // new
    /// True for `.oauth2` and `.login`: needs an AuthSession to send.
    public var needsSession: Bool
}
```

`VariableResolver.resolveRequest(...)` keeps failing with `unsupportedAuth` for `oauth2` and `login` (it cannot do network).
New, for the session path:

```swift
/// Resolves everything except session auth (`.login`, `.oauth2`), which is returned unresolved for an AuthSession.
public func resolveRequestDeferringSessionAuth(_ request: Request, folders: [Folder], collection: SpeclyCollection)
    throws -> (request: ResolvedRequest, sessionAuth: Auth?)
```

### LoginFlow

```swift
public struct LoginFlow: Codable, Equatable, Hashable, Sendable {
    /// Sent to log in. Templates see identity and environment variables (`{{username}}`, `{{password}}`).
    public var request: LoginRequest
    /// Where the tokens are in the login (and refresh) response.
    public var extract: TokenExtraction          // default: accessToken `$.accessToken`, refreshToken `$.refreshToken`, expiresIn `$.expiresIn`
    /// How the token goes on each request.
    public var apply: TokenPlacement             // default: header Authorization "Bearer {{accessToken}}"
    /// Optional refresh call; templates also see `{{refreshToken}}`. Nil: log in again when the token expires or a 401 comes back.
    public var refresh: LoginRequest?
}

public struct LoginRequest: Codable, Equatable, Hashable, Sendable {
    public var method: String                    // default POST
    public var url: String                       // template
    public var headers: [Parameter]              // templates, e.g. Origin: {{baseUrl}}
    public var body: Body                        // any Body, templates resolved
}

public struct TokenExtraction: Codable, Equatable, Hashable, Sendable {
    /// Each is a source: `$.a.b[0]` (JSON body, JSONPath subset), `header:Name`, or `cookie:name` (from Set-Cookie).
    public var accessToken: String?              // nil: cookie session, nothing to extract
    public var refreshToken: String?             // missing in a response keeps the previous refresh token
    public var expiresIn: String?                // seconds; when absent, a JWT access token's `exp` is used; else no expiry
}

public struct TokenPlacement: Codable, Equatable, Hashable, Sendable {
    public enum Location: String, Codable, Sendable { case header, query, cookie, none }
    public var location: Location                // `in:` on disk; `none` = the identity cookie jar carries the session
    public var name: String                      // header, query or cookie name
    public var value: String                     // template, sees `{{accessToken}}`, `{{refreshToken}}`, `{{tokenType}}`
}
```

Placement is skipped when the request already has a header (or cookie) with that name, as for static auth today.
A login counts as successful on any 2xx; otherwise `AuthError.loginFailed` carries the response.

On disk (inside any `auth:`):

```yaml
auth:
  type: login
  request:
    method: POST
    url: "{{baseUrl}}/auth/login"
    headers:
      - name: Origin
        value: "{{baseUrl}}"
    body:
      type: json
      content: '{"username":"{{username}}","password":"{{password}}"}'
  extract:                    # optional, defaults shown
    accessToken: $.accessToken
    refreshToken: $.refreshToken
    expiresIn: $.expiresIn
  apply:                      # optional, defaults shown
    in: header
    name: Authorization
    value: "Bearer {{accessToken}}"
  refresh:                    # optional
    url: "{{baseUrl}}/auth/refresh"
    body:
      type: json
      content: '{"refreshToken":"{{refreshToken}}"}'
```

Better Auth style cookie session: `extract: {}` (nothing to extract) and `apply: { in: none }`. The session cookie from
`Set-Cookie` stays in the identity's jar and goes out with every later request of that identity.

### OAuth2Settings (extended, old files still read)

```swift
public struct OAuth2Settings: Codable, Equatable, Hashable, Sendable {
    public var grantType: String                 // "client_credentials" | "refresh_token" now; others kept for later
                                                 // ("authorization_code", "urn:ietf:params:oauth:grant-type:device_code", "password")
    public var tokenURL: String?                 // template
    public var clientID: String?                 // template
    public var clientSecret: String?             // template, normally a secret variable: "{{clientSecret}}"
    public var scope: String?
    public var audience: String?
    public var clientAuthentication: OAuth2ClientAuthentication   // .basic (default) | .body
    public var refreshToken: String?             // template, for grant refresh_token (a token issued beforehand, e.g. on CI)
    public var apply: TokenPlacement             // default bearer
}
public enum OAuth2ClientAuthentication: String, Codable, Sendable { case basic, body }
```

Token request: `POST tokenURL`, `application/x-www-form-urlencoded`, `grant_type`, `scope`, `audience` when set; client credentials
in `Authorization: Basic base64(urlencode(id):urlencode(secret))` or as `client_id` / `client_secret` fields.
The response is read per RFC 6749 (`access_token`, `token_type`, `expires_in`, `refresh_token`, `scope`). A returned
`refresh_token` is used for later refreshes; if refresh fails, client credentials fetch a new token.
Unsupported grants fail with `AuthError(.unsupportedGrant)`.

### JSONPath subset

```swift
public enum JSONPath {
    /// `$`, `$.a`, `$.a.b[0]`, `$['a-b']`, `$.a[2].c` → pointer tokens. Nil for anything else (filters, wildcards, `..`).
    public static func tokens(_ path: String) -> [String]?
}
extension JSONNode { public func value(atPath path: String) -> JSONNode? }
```

A string, number or bool is turned into text; objects, arrays and null count as missing.

## 3. SpeclyAuth

```swift
/// Which token state and cookie jar a send uses.
public struct AuthSessionKey: Hashable, Sendable, Codable {
    public var source: String        // collection secretScope, or a spec source id
    public var environment: String?
    public var identity: String?
}

/// Token state of one session. Cached as JSON in the SecretStore (see the key table).
public struct TokenState: Codable, Equatable, Sendable {
    public var accessToken: String?
    public var refreshToken: String?
    public var tokenType: String?
    public var expiresAt: Date?
    public var obtainedAt: Date
    public var scope: String?
    /// Session cookies after login, so a relaunch keeps a cookie session too.
    public var cookies: [Cookie]
    public func isFresh(at now: Date, skew: Duration) -> Bool
}

public struct AuthSessionOptions: Sendable {
    public var expirySkew: Duration              // default 5 s: refresh when the token expires within it
    public var cacheTokens: Bool                 // default true: read and write TokenState through the SecretStore
    public var transportOptions: TransportOptions // for login and refresh calls (cookieJar and identity are set by the session)
    public var now: @Sendable () -> Date
}

/// One identity's sessions: one cookie jar, and one token state per flow. Concurrent sends share one in-flight login or refresh.
public actor AuthSession {
    public nonisolated let key: AuthSessionKey
    public nonisolated let cookieJar: CookieJar
    public func state(for flow: Auth) -> TokenState?
    /// Applies the token for `flow`, logging in or refreshing first when there is no fresh token.
    /// `resolver` resolves the flow's templates (identity and environment variables).
    public func authorize(_ request: ResolvedRequest, flow: Auth, resolver: VariableResolver) async throws -> ResolvedRequest
    /// Sends with this session's cookie jar and identity. On 401: refresh (or log in again when there is no refresh token,
    /// or the refresh fails), resend once. rev 2: a second 401 is returned as the response with
    /// `unauthorizedAfterResend == true` (not thrown); failed login, refresh or token calls still throw.
    /// If another send already replaced the token the 401 was sent with, it resends with the new token without logging in again.
    /// `flow` nil: only the cookie jar and identity apply (static auth already resolved into the request).
    public func send(_ request: ResolvedRequest, flow: Auth?, resolver: VariableResolver, options: TransportOptions,
                     onEvent: @escaping @Sendable (AuthEvent) -> Void) async throws -> AuthorizedResponse
    public func login(flow: Auth, resolver: VariableResolver) async throws -> TokenState     // force
    public func invalidate(flow: Auth?)          // drop token(s), memory and cache; nil = all flows
    public func logout()                         // invalidate all and clear the cookie jar
}

/// Registry: one AuthSession per key.
public actor AuthSessions {
    public init(transport: HTTPTransport, secrets: SecretStore, options: AuthSessionOptions = .init())
    public func session(for key: AuthSessionKey) -> AuthSession
    public func removeAll()
}

/// Convenience over a collection request: resolves with the identity, picks the session, sends.
public struct AuthenticatedSender: Sendable {
    public init(sessions: AuthSessions, secrets: SecretStore)
    /// `identity` nil: the environment's `defaultIdentity`, else no identity.
    /// rev 2: a name the environment does not define throws `AuthError(.unknownIdentity)`.
    public func send(_ request: Request, folders: [Folder], collection: SpeclyCollection, environment: Environment?,
                     identity: String?, options: TransportOptions = .init(),
                     onEvent: @escaping @Sendable (AuthEvent) -> Void = { _ in }) async throws -> AuthorizedResponse
}

public struct AuthorizedResponse: Sendable {
    public var response: ResponseRecord          // the final response of the user's request
    public var authExchanges: [AuthExchange]     // login / refresh calls made for this send, in order (for the timeline)
    public var resent: Bool                      // true when a 401 caused the one resend
    public var unauthorizedAfterResend: Bool     // rev 2: the resend got 401 too; `response` is that 401
    public init(response:authExchanges:resent:unauthorizedAfterResend: Bool = false)
}

public struct AuthExchange: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case login, refresh, token }   // token = OAuth 2 token endpoint
    public var kind: Kind
    public var response: ResponseRecord          // shown as sent, like any exchange
}

public enum AuthEvent: Sendable {
    case loginStarted(AuthExchange.Kind)
    case loginFinished(AuthExchange)
    case unauthorizedResend                      // got 401, token renewed, resending once
    case transport(TransportEvent)               // events of the user's request (round 5: including uploadProgress; a 401 resend starts it again at 0)
}

public struct AuthError: Error, Equatable, Sendable, CustomStringConvertible {
    public enum Code: String, Codable, Sendable {
        case loginFailed          // login/token endpoint answered non-2xx
        case extractionFailed     // token not found at the configured path
        case refreshFailed        // refresh failed and no login to fall back to
        case unknownIdentity      // rev 2: the identity is not defined in the environment (replaces `unauthorized`, removed)
        case unsupportedGrant
        case invalidFlow          // e.g. oauth2 without tokenUrl
    }
    public var code: Code
    public var message: String
    public var response: ResponseRecord?         // the response that caused it, when there is one
    public var info: CoreErrorInfo
}
```

Resolution and transport errors pass through unchanged (`ResolutionError`, `TransportError`).

## 4. Dev auth server (live checks for workers 1 and 2)

`specly dev-auth-server [--port 18090]`, binds the loopback addresses only (127.0.0.1 and ::1), hidden from help. Credentials are fixed and listed in the report:

| Path | What |
|---|---|
| `GET /openapi.json` | OpenAPI 3.1 with `securitySchemes`: `bearerLogin` (http bearer, login at `POST /auth/login`), `apiKey` (header `X-API-Key`), `basic`, `oauth2` (clientCredentials, `tokenUrl: /oauth/token`), `cookieSession` (apiKey in cookie) |
| `GET /private/openapi.json` | Same spec, needs Basic `spec:spec-pass` (401 with `WWW-Authenticate: Basic` otherwise) |
| `GET /.well-known/openid-configuration` | issuer, `token_endpoint`, `grant_types_supported` |
| `POST /auth/login` | JSON `{username,password}` → `{accessToken, refreshToken, expiresIn: 30, tokenType}` |
| `POST /auth/refresh` | JSON `{refreshToken}` → new pair (refresh tokens are single use) |
| `POST /oauth/token` | `client_credentials` and `refresh_token`, client auth basic or body |
| `POST /api/auth/sign-in/email` | Better Auth style; checks `Origin`; sets `specly.session_token` cookie |
| `POST /api/auth/sign-out` | Ends the session cookie |
| `POST /auth/revoke` | rev 2: JSON `{accessToken}` (or the request's bearer token) is invalidated; its refresh token stays valid. `{revoked: 0/1}` |
| `POST /auth/revoke-all` | rev 2: every access token and cookie session (optional JSON `{user}` limits it to one user) is invalidated; refresh tokens stay valid. `{revokedTokens, endedSessions}` |
| `GET /api/me`, `GET /api/items`, `GET /api/admin/stats` | bearer (login or OAuth token), `X-API-Key`, Basic, or session cookie; 401 otherwise; stats is admin only (403) |
| `POST /api/upload` | round 5: auth as `/api/items`. Multipart: `{user, via, contentType, size, sha256, parts: [{name, filename?, contentType?, size, sha256}]}` (names and filenames as sent, escapes kept); any other body: the same without `parts`. 400 with `error` for a multipart body without its closing boundary. The body is hashed as it arrives, never kept, so large uploads are fine. In the spec with a `multipart/form-data` body (text part `title`, binary part `file`) and an `application/octet-stream` body |

Access tokens expire after 30 s (`--token-ttl <s>`).

## 5. Revision 3: authorization code with PKCE (round 7)

Additive; nothing existing changes meaning. Behaviour is pinned by `fixtures/auth/oauth2-auth-code-*.yaml` and
`oauth2-oidc-discovery-failed.yaml` (rules in `fixtures/auth/README.md`).

Model (SpeclyCore):

```swift
public enum OAuth2Grant: String { case clientCredentials = "client_credentials", authorizationCode = "authorization_code",
                                  refreshToken = "refresh_token" }
extension OAuth2Settings {
    public var issuer: String?                    // OIDC issuer: fills a missing authorizationURL / tokenURL
    public var authorizationURL: String?          // `authorizationUrl` on disk
    public var redirectURI: String?               // fixed loopback redirect; nil = 127.0.0.1:<random>/callback
    public var pkce: Bool                         // default true (S256)
    public var authorizationParameters: [Parameter]   // extra authorize URL query (prompt, access_type, ...)
    public var grant: OAuth2Grant? { get }
}
public enum OAuth2Redirect { public static func parse(_ text: String) -> (port: Int, path: String)? }
```

The new fields are encoded only when not default, so `AuthFlowKey` of every older flow is unchanged.

SpeclyAuth:

```swift
extension AuthSessionOptions {
    public var openURL: (@Sendable (URL) async throws -> Void)?   // the app opens the system browser; nil: no browser
    public var authorizationTimeout: Duration                     // default 300 s
    public var randomBytes: @Sendable (Int) -> [UInt8]            // default system CSPRNG (tests inject bytes)
}
extension AuthSession { public func cancelAuthorization() }       // ends waiting browser sign-ins: `cancelled`
extension AuthEvent { case awaitingBrowser(URL) }                 // show "continue in your browser" + Cancel
extension AuthExchange.Kind { case discovery }
extension AuthError {
    public var oauthError: String?              // `error` of the redirect or token response
    public var oauthErrorDescription: String?
}
extension AuthError.Code { case authorizationFailed, stateMismatch, timedOut, cancelled, browserUnavailable, discoveryFailed }
public struct PKCE { verifier, challenge; init(bytes:), init(verifier:), static func challenge(for:) }
public enum Base64URL { static func encode(_:) -> String }
```

The loopback listener (SwiftNIO) binds `127.0.0.1` only, answers one redirect, gives 404 to other paths and closes.
Cancelling the send that started a sign-in cancels it too. The core never opens a browser itself.

Dev auth server additions: `GET /oauth/authorize` (HTML login form; loopback `redirect_uri` only; PKCE S256 required
for the public client `specly-desktop`), `POST /oauth/authorize` (the form: `action=allow|deny`, wrong password 401
with the form again, else 302 back with `code` or `error=access_denied`), `authorization_code` at `/oauth/token`
(single-use codes valid 60 s, `redirect_uri` and `code_verifier` checked). Discovery lists `authorization_endpoint`,
`code_challenge_methods_supported: [S256]`; the spec lists the `authorizationCode` flow and both paths.
