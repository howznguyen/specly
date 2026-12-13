# Auth fixtures

Cases for auth sessions: login flows, OAuth 2 tokens (client credentials, refresh token, authorization code with PKCE), expiry, the one resend after a 401, per-identity token state
and cookie jars, and the token cache. Swift runner: `Tests/SpeclyAuthTests/AuthFixtureTests.swift`, over a scripted
transport (no network). The model (`Identity`, `Auth` `login` and `oauth2`) and its YAML are pinned in
`fixtures/collection/` (`read/identities-and-login`, `normalize/auth-defaults`, the `identity-*`, `login-*` and
`oauth2-*` invalid cases, and the `identity-*`, `login-*`, `oauth2-*` request resolution cases).

## Behaviour every implementation must follow

- **Session key.** One session per `(source, environment, identity)`. `source` is the collection's secret scope (its
  `id`, else its name), or a spec source id when there is no collection on disk (live mode). A session owns one cookie
  jar and one token state per auth flow. Login, refresh and token calls go through that jar, as do the requests.
- **Variables.** Flow templates resolve like any request: identity variables come after the request and folders and
  before the environment. Identity secrets are `SecretKey(source, environment, "@identity.<identity>.<name>")`.
  Names starting with `@` are reserved for Specly's keys; variable names cannot start with `@`, so they never collide.
  Auth templates (`apply.value`, the refresh request) also see `{{accessToken}}`, `{{refreshToken}}` and `{{tokenType}}`
  (default `Bearer`).
- **Getting a token.** Before a send, a token is used when it does not expire within the skew (default 5 s). Otherwise:
  - login flow: the refresh request when there is a refresh token and a `refresh:` request, else the login request.
    A failed refresh (non-2xx or no token in it) falls back to the login request.
  - `oauth2` `client_credentials`: `grant_type=refresh_token` when the last response issued a refresh token, else (or
    when that fails) a new `client_credentials` request.
  - `oauth2` `refresh_token`: the last issued refresh token, else (or when that fails and differs) the configured
    `refreshToken`. When that fails too: `refreshFailed`.
  - `oauth2` `authorization_code`: `grant_type=refresh_token` when there is a refresh token, else (or when that
    fails) a browser sign-in (below).
  - Other grants: `unsupportedGrant`, nothing is sent. `oauth2` without `tokenUrl` (and no `issuer`): `invalidFlow`.
  Any login, refresh or token call that answers non-2xx is `loginFailed` (never retried in a loop).
- **Concurrency.** Sends that need a token while a call for the same flow is running wait for it and use its result.
- **401.** A 401 on the user's request renews the token as above and resends exactly once. If the token was already
  replaced after this request was sent (another send renewed it), the resend uses the new token without a call. A
  second 401 is returned as the response with `unauthorizedAfterResend: true` (not an error); nothing more is sent.
- **Identity.** A `send` step naming an identity the environment does not define fails with `unknownIdentity`.
- **Extraction** (login and refresh responses): each of `accessToken`, `refreshToken`, `expiresIn` is a source:
  `$.a.b[0]` / `$['a-b']` (JSONPath subset on the JSON body), `header:Name`, or `cookie:name` (from `Set-Cookie`).
  A configured `accessToken` that is not found is `extractionFailed`. A missing refresh token keeps the previous one.
  Expiry is `now + expiresIn` seconds; without it, the JWT `exp` claim of the access token; else none.
  `extract: {}` (no access token) is a cookie session: nothing is extracted, the jar carries the session.
- **OAuth 2 token request**: `POST tokenUrl`, header `Accept: application/json`, form fields in the order
  `grant_type`, `refresh_token`, `scope`, `audience`, then (`clientAuthentication: body`) `client_id`, `client_secret`.
  With `basic` (default): `Authorization: Basic base64(enc(id) ":" enc(secret))`, where `enc` percent-encodes every
  byte outside `A-Z a-z 0-9 - . _ ~`. The response is read per RFC 6749 section 5.1 (`access_token`, `token_type`,
  `expires_in`, `refresh_token`, `scope`).
- **Endpoints from discovery.** With `issuer` and a missing `tokenUrl` (or, for `authorization_code`, a missing
  `authorizationUrl`): `GET <issuer>/.well-known/openid-configuration` (the issuer as is when it contains
  `/.well-known/`; trailing `/` dropped first), header `Accept: application/json`, a `discovery` exchange. Its
  `authorization_endpoint` and `token_endpoint` (absolute http or https) fill what is missing; configured URLs win.
  Read once per session per document URL. Non-2xx, not a JSON object, or the needed endpoint missing:
  `discoveryFailed`.
- **Browser sign-in** (`authorization_code`, RFC 6749 section 4.1, RFC 7636, RFC 8252):
  1. No `openURL` (CLI, CI): `browserUnavailable`; nothing is sent or listened on.
  2. Listen on `127.0.0.1` only: `redirectUri` when set (`http`, host `127.0.0.1` or `localhost`, a port, no query;
     the listener still binds 127.0.0.1), else a random port with path `/callback`; `redirect_uri` is
     `http://127.0.0.1:<port>/callback`, or the `redirectUri` text exactly.
  3. Random bytes: 32 for the PKCE verifier (base64url, no padding: 43 characters) when `pkce` is true (default),
     then 16 for `state` (base64url). Challenge: `base64url(SHA-256(verifier))`, method `S256`.
  4. Authorize URL: `authorizationUrl` plus, RFC 3986 encoded and appended with `?` or `&`: `response_type=code`,
     `client_id`, `redirect_uri`, `scope`, `audience` (when set), `state`, `code_challenge`, `code_challenge_method`
     (with PKCE), then the enabled `authorizationParameters` in order. The event `awaitingBrowser` comes first, then
     `openURL(url)`. `openURL` throwing: `browserUnavailable` (`cancelled` when it throws a cancellation).
  5. Wait for the first GET to the redirect path (other paths get 404 and the wait goes on), at most
     `authorizationTimeout` (`timedOut`). `cancelAuthorization()`, or cancelling the send that started the sign-in:
     `cancelled`. The redirect gets a short HTML page, then the listener closes.
  6. The redirect's `state` must equal the one sent, checked first (also when it carries an error): `stateMismatch`.
     Then `error` (with `error_description`): `authorizationFailed` with `oauthError` / `oauthErrorDescription`. No
     `code`: `authorizationFailed`.
  7. Exchange (a `token` exchange): `POST tokenUrl`, fields `grant_type=authorization_code`, `code`, `redirect_uri`
     (the same text), `code_verifier` (with PKCE); no `scope` or `audience`. Client authentication as below, except a
     public client: no `clientSecret` (or an empty one) sends `client_id` as a form field and no `Authorization`
     header; the same for the refreshes of this flow.
  Concurrent sends share one sign-in. A non-2xx token response is `loginFailed` carrying `oauthError`.
- **Apply**: `header` adds `name: value` unless the request has that header; `query` appends `name=value` unless the
  query has that name; `cookie` adds `name=value` to the request's `Cookie` header (appended with `; `) unless it has
  that cookie; `none` adds nothing. The jar's cookies are merged by the transport after the request's own.
- **Cache.** After each new token, the token state is stored as JSON in the secret store under
  `SecretKey(source, environment or "", "@identity.<identity>.auth.<flowKey>")`, or `@auth.<flowKey>` without an identity.
  It is read once per flow before the first send, and its cookies go back into the jar. Dates are unix seconds.
  `logout` (and `invalidate`) remove it. A read-only store keeps tokens in memory only.
- **flowKey**: 16 lower-case hex digits, FNV-1a 64 over the UTF-8 of the flow's model JSON (the `Auth` JSON shape used
  in `fixtures/collection/*/expected.json`, defaults filled in) with keys sorted, no whitespace and `/` not escaped.

## Case schema (`*.yaml`)

```yaml
description: <text>
collection: <folder>        # optional, relative to fixtures/collection/: for `send` steps
collectionEnvironment: <name>   # the collection environment `send` steps use
source: <text>              # session key source, default "fixture" (with `collection`: its id, for the secret keys)
environment:                # Environment JSON shape; `secret` and `variables` may be omitted
  name: dev
  variables: [{name, value} | {name, secret: true}]
identities: [{name, variables: [...]}]   # the first is used when a step has no `as`
secrets: {<name>: <value>}  # store contents under SecretKey(source, environment name, <name>)
now: <unix seconds>         # the clock at the start
expirySkew: <seconds>       # default 5
random: [<hex>]             # byte strings randomBytes returns in order (PKCE verifier, then state); then system random
authorizationTimeoutMs: <ms>  # default 5000 in the runner
browser:                    # one entry per browser sign-in, in order; absent: no openURL (no browser)
  - expectAuthorizeUrl: <url>   # the authorize URL; {{port}} stands for the listener's port
    stray: [<path>]         # requested on the listener first (each must get 404)
    redirectQuery: <query>  # then GET <redirect_uri>?<query> on 127.0.0.1; {{state}} = the authorize URL's state
    cancel: true            # instead: call cancelAuthorization()
    fail: true              # instead: openURL throws
                            # none of these: the browser does nothing (a timeout)
cacheTokens: <bool>         # default true
flow: <Auth JSON>           # the session flow (login or oauth2)
flowKey: <hex>              # optional: expected AuthFlowKey of `flow`
cache: <TokenState JSON>    # optional: stored under the flow's cache key (first identity) before the first step
routes:                     # replies per "METHOD /path", used in order; a request with no reply left fails
  "POST /auth/login":
    - status: 200
      headers: [{name, value}]
      json: <any>           # JSON body (Content-Type: application/json is added), or
      body: <text>
      delayMs: <ms>         # wait before answering
steps:
  - advance: <seconds>      # move the clock first
    as: <identity>
    concurrent: <n>         # send n copies at once, default 1
    request: <ResolvedRequest JSON>   # the request before auth: {method, url, headers?, body?}, sent with `flow`
    send: <request path>    # or: a request of `collection`, resolved with the identity and its effective auth
                            # (identity `as`, else the environment's defaultIdentity)
    action: login | invalidate | logout   # instead of a request
    expect:
      status: <int>
      resent: <bool>
      unauthorizedAfterResend: <bool>   # checked on every successful send, default false
      authExchanges: [login | refresh | token]   # kinds of calls made for this send (only checked when concurrent is 1)
      events: [<event>]     # the session's events for this send, in order (concurrent 1 only): loginStarted:<kind>,
                            # loginFinished:<kind>, unauthorizedResend, awaitingBrowser, upload:<sent>/<total>;
                            # other transport events left out
      error: <code>         # AuthError code, `resolution:<kind>` or `transport:<code>`
      errorStatus: <int>    # status of the response the error carries
      oauthError: <text>    # the AuthError's oauthError
expectRequests:             # every request the transport received, in order
  - {method, url, headers: [{name, value}], body?}   # body only when not none; form fields as {name, value}
expectState:                # per identity name ("-" for none), the session's state for `flow`; fields optional
  admin: {accessToken, refreshToken, tokenType, scope, expiresAt, cookies: ["name=value"]}   # expiresAt -1: none
expectCache:
  - key: {collection, environment, name}
    state: {...}            # as in expectState
    absent: true            # or: the key must not be in the store
```

The scripted transport reports upload progress for a request with a body as the real one does for a small body:
`upload:0/<length>` then `upload:<length>/<length>`. Only the user's request reports progress: login, refresh and token
calls do not, and a resend after a 401 starts again at 0 after `unauthorizedResend`.

The browser of `browser:` is a scripted stand-in: it checks the URL, then calls the real loopback listener over HTTP
like a browser would after the user signed in. In `expectRequests` (and `expectAuthorizeUrl`) the listener ports of
`127.0.0.1:<port>` (also `127.0.0.1%3A<port>`) read `{{port}}`. The runner checks that every `browser` entry was used.

Request headers in `expectRequests` are what the session hands the transport plus the jar's `Cookie`, not the
transport's defaults (Host, User-Agent, Content-Length).
