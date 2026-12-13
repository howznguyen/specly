# Security cases

Auth from a spec, OpenID Connect discovery, `WWW-Authenticate` parsing and fetching a spec that needs sign-in.
Swift runners: `Tests/SpeclyOpenAPITests/SecurityFixtureTests.swift` (and `discoveryCases` for `spec-fetch/`).
Matching is the subset match of `fixtures/openapi/README.md` ("Matching"): extra actual keys are fine, `null` means
absent or null, arrays must have the same length.

## `suggestions/*.yaml`

```yaml
name: what this case shows
spec: specs/real-world/x.json     # a path under fixtures/openapi/, or the spec inline
expect:
  schemes: [...]      # every declared scheme, document order
  operations: [...]   # one per operation, spec order (leave out for big specs, use byOperation)
  logins: [...]       # login guesses, best first
  proposals: [...]    # auth proposals, see below
byOperation:          # optional: subset checks of single operations
  - {method: get, path: /pet/{petId}, access: required, ...}
```

**Schemes** (`AuthSuggestion`): `schemeKey`, `kind` (`bearer`, `basic`, `http` for other http schemes with
`httpScheme`, `apiKey` with `apiKeyName` / `apiKeyLocation` `header|query|cookie`, `oauth2` with `flows`, `openIdConnect`
with `openIdConnectUrl`, `mutualTLS`, `unknown`), `bearerFormat`, `scopes`, `description`. Swagger 2.0 `basic` is
`basic`; its OAuth flow names are mapped (`application` to `clientCredentials`, `accessCode` to `authorizationCode`).
An http scheme name is compared lowercased (`Bearer` is `bearer`).

**Operations** (`OperationAuth`): the operation's `security`, else the top-level one (`inherited: true`). OR across
the array, AND inside one entry: `alternatives` is a list of lists of schemes, each with the `scopes` that entry asks
for. `access`: `none` (no requirement, or `security: []`), `required`, `optional` (an `{}` entry anywhere in the list;
the `{}` itself is not an alternative). An entry that names an undeclared scheme is left out and the key is listed in
`undeclaredSchemes` (first use order).

**Logins** (`LoginGuess`): an operation is a login when at least two of these hold, listed in `reasons` in this order:
- `path`: the last path segment is `login`, `signin`, `sign-in`, `sign_in`, `logon`, `authenticate`, `token`, `auth`,
  `session` or `sessions`, or any segment is `login`, `signin`, `sign-in`. A path with a segment `logout`, `signout`,
  `sign-out`, `register`, `signup`, `sign-up`, `refresh`, `revoke`, `verify`, `reset`, `forgot`, `password`, `me`,
  `introspect`, `callback`, `magic-link` or `otp` is never a login. Path parameters are ignored.
- `credentials`: a user field (`username`, `email`, `login`, `user`, `identifier`, `userName`, `phone`, first match in that
  order, case-insensitive) and a password field (`password`, `pass`, `passwd`, `secret`). For `POST`: the request body
  (JSON first, then form, then the first media type; Swagger 2.0 `formData` parameters), `credentialsIn: body`.
  For `GET`: query parameters, `credentialsIn: query`, and `credentials` is then required.
- `token`: a 2xx JSON response schema has a token field (`accessToken`, `access_token`, `token`, `jwt`, `idToken`,
  `id_token`, `authToken`, `auth_token`, `sessionToken`) at most two levels deep (`$.data.token`).

Only `POST` and `GET`. Schemas are read through local `$ref`, `allOf`, `anyOf` and `oneOf`. `tokenPaths`: the token
fields found, by name in the order above, then shallower first; when none, `$` if a 2xx response is a bare string, else
`$.accessToken`, `$.access_token`, `$.token`, `$.data.token`. `refreshTokenPaths` (`refreshToken`, `refresh_token`) and
`expiresInPaths` (`expiresIn`, `expires_in`) the same way, empty when not found. Sorted by number of reasons, then spec
order. `contentType` is the body media type picked (null for `GET`).

**Proposals** (`AuthProposal`), written in the on-disk shape of the auth contract (`auth.type` is `bearer`, `basic`,
`apiKey`, `oauth2` or `login`), each with `id`, `schemeKey`, `ready`, `openIdConnectUrl` and the `variables` an identity
needs (`{name, secret}`):

| Scheme | Proposal (`id`) | Variables |
|---|---|---|
| bearer | `scheme:<key>`: `bearer` `{{token}}` | `token` (secret) |
| basic | `scheme:<key>`: `basic` `{{username}}` / `{{password}}` | `username`, `password` (secret) |
| apiKey header / query | `scheme:<key>`: `apiKey` name, `{{<key>}}`, `in` | `<key>` (secret; characters other than letters, digits, `_` become `_`) |
| apiKey cookie | `scheme:<key>`: `apiKey` `Cookie` header, value `<name>={{<key>}}` | same |
| oauth2, one per flow | `scheme:<key>:<flow>`: `oauth2` with `grantType` `client_credentials`, `password`, `authorization_code` (other flow names as written), `tokenUrl`, `clientId` `{{clientId}}`, `clientSecret` `{{clientSecret}}`, `scope` (the scopes operations ask for with this scheme, first use order, space-separated; null when none), `clientAuthentication: basic`; for `authorization_code` also `authorizationUrl` (null for other grants). `ready` for client credentials with a token URL, and for authorization code with both URLs | `clientId`, `clientSecret` (secret); password flow also `username`, `password` |
| openIdConnect | `scheme:<key>`: `oauth2` client credentials, no `tokenUrl`, `scope` `openid` plus the scopes used; `ready: false` until filled from discovery (`oidc/`) | `clientId`, `clientSecret` (secret) |
| http other, mutualTLS, unknown | none | |

The best login guess becomes `login:<METHOD> <path>`, placed right before the first bearer scheme (with that
`schemeKey`) or last when there is none: `request` `POST {{baseUrl}}<path>` with a JSON body
`{"<user field>":"{{username}}","<password field>":"{{password}}"}` (a form body for form logins; `username` and
`password` when the body does not say), or for a query login `GET {{baseUrl}}<path>?<user>={{username}}&<password>={{password}}`
with no body. `extract` takes the first token, refresh token and lifetime paths (null when not found), `apply` is the
contract default (header `Authorization`, `Bearer {{accessToken}}`). `refresh` is set when a refresh token path was
found and the spec has a `POST` whose last segment is `refresh` (or ends in `token/refresh`): JSON body with its
`refreshToken` or `refresh_token` field (default `refreshToken`) set to `{{refreshToken}}`. URLs that are paths start
with `{{baseUrl}}`; absolute URLs stay as written.

A cookie API key scheme (`in: cookie`) also gets a cookie-session login `session:POST <path>`, placed right before that
scheme's own proposal, from the best login guess that has `credentials` but no `token` (Better Auth style): `request`
`POST {{baseUrl}}<path>` with header `Origin: {{baseUrl}}` and the same body as above, `extract` all null (nothing to
extract), `apply: {in: none}` (the identity's cookie jar carries the session), `refresh` null.

## `challenges/*.yaml`

`cases: [{header, expect}]`: a `WWW-Authenticate` value (null for no header) and its challenges, in order:
`{scheme, kind (basic|bearer|other), realm, parameters, token68}`. Parameter names are lowercased, quoted values
unquoted (`\"` escapes), challenges and parameters are both comma-separated (a bare token after a comma starts the next
challenge).

## `oidc/*.yaml`

```yaml
name: ...
input: https://id.example.com          # an issuer, or a URL with /.well-known/ in it
server: {...}                          # as in discovery/ (exact URL -> answer, others 404)
unreachable: [...]
expect: {outcome, documentURL, configuration, problems, attempts}
spec: {...}                            # optional, with `proposal`: the openIdConnect proposal of this spec,
proposal: {...}                        # filled with the configuration found
```

URLs tried: a URL containing `/.well-known/` is used as is and the issuer is the part before it; otherwise
`<issuer>/.well-known/openid-configuration`, then `<origin>/.well-known/oauth-authorization-server<issuer path>`
(RFC 8414). A 404/405/410 tries the next; 401/403 also goes on but the outcome is `needsAuth` if nothing is found;
a network error stops (`networkError`). Every request asks for `Accept: application/json`.

Reading: endpoints (`authorization_endpoint`, `token_endpoint`, `device_authorization_endpoint`, `userinfo_endpoint`,
`jwks_uri`, `revocation_endpoint`, `end_session_endpoint`) must be absolute `https` URLs, or `http` on a loopback host;
others are dropped with `invalidURL`. A field of the wrong JSON type is dropped with `wrongType` (string lists must be
all strings). Defaults: `grantTypesSupported` `[authorization_code, implicit]` with `grantTypesDeclared: false`,
`tokenEndpointAuthMethodsSupported` `[client_secret_basic]`, other lists empty. Then `issuerMismatch` when `issuer` is
not the expected issuer (one trailing `/` ignored), `missingIssuer`, `missingTokenEndpoint`,
`missingAuthorizationEndpoint`. Problems are listed in field order, then those checks. `outcome`: `found` (no
problems), `partial` (problems, but some endpoint is usable), `invalid` (not JSON `notJSON`, not an object
`notAnObject`, or no authorization, token, device or userinfo endpoint; `configuration` is null).

A filled openIdConnect proposal takes `tokenUrl` from `token_endpoint` (and `authorizationUrl` from
`authorization_endpoint` when it has none) and is `ready` when there is a token endpoint and
`grantTypesSupported` contains `client_credentials` (the default list does not).

## `spec-fetch/*.yaml`

Discovery cases (schema in `discovery/README.md`) about sign-in, run by the discovery runner, plus:

```yaml
credentials:                       # per origin: scheme://host[:port], default ports left out, lowercased
  http://localhost:18090: {type: basic, username: spec, password: spec-pass}   # or {type: bearer, token},
                                                                               # {type: apiKey, header, value}
server:
  http://localhost:18090/private/openapi.json:
    requires: {Authorization: "Basic c3BlYzpzcGVjLXBhc3M="}   # else 401
    challenge: 'Basic realm="specly"'                         # WWW-Authenticate on that 401
expect:
  challenges: [...]                # of the first candidate that asked for credentials
  credentialsRejected: false       # true when that request already carried credentials
  requestAuthorization: {url: value or null}   # the Authorization header each URL was requested with
```

`mode: fetchSpec` runs `SpecDiscovery.fetchSpec(base)` instead (auto-sync of a known spec URL): only `base`, with its
redirects, is fetched; `expect` has `outcome` (`found`, `authRequired`, `failed`), `specURL`, `title`, `authURL`,
`challenges`, `credentialsRejected`, `attempts` and `requestAuthorization`.

Credentials go on every request to their origin (specs, redirect hops, docs pages, scripts and configs), after
`Accept`, and never to another origin. Basic is `Authorization: Basic base64(username:password)`, bearer
`Authorization: Bearer <token>`, an API key a header of that name.
