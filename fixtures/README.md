# Fixtures

Language-neutral test cases for the Specly core. Every file here is plain YAML or JSON.
The Swift tests in `Tests/` only *run* these cases; a core written in another language
(for example Rust, if Specly ever ships on Windows) must pass the same set unchanged.

Rules:

- A new behaviour in the core comes with a new fixture, not only an assertion in Swift.
- A case states its input and its expected output in data. No expected value lives only in test code.
- Names are stable and descriptive (`ref-nested-pattern.yaml`, not `case7.yaml`).
- No secrets, no personal data, no real customer specs. Third-party samples keep their license next to them.

Layout:

| Folder | What a case holds |
|---|---|
| `openapi/` | A spec, a response (status, headers, body), the pointer to validate against, and the expected findings with their messages |
| `openapi/parse/` | A spec and the expected parsed model, or the expected error |
| `openapi/discovery/` | A server's answers per probed path (including docs pages and their scripts), and the full expected attempt list and chosen spec URL |
| `openapi/diff/` | Two versions of a spec and the expected endpoint diff (added, removed, changed parameters, renamed path parameters) |
| `openapi/examples/` | A spec, a schema or operation, and the exact example body the generator must produce |
| `openapi/security/` | Auth suggestions and proposals, WWW-Authenticate challenges, OIDC discovery, spec fetch with credentials (README inside) |
| `openapi/rebase/` | A saved request moved onto a changed spec: the merged request, its changes and conflicts (README inside) |
| `openapi/refetch/` | Refetching a spec: conditional GET headers, 304 and hash checks, redirects, failures, file sources (README inside) |
| `openapi/upload/` | Request body templates (multipart parts, file slots, allowed content types) and upload checks from a spec (README inside) |
| `openapi/parameters/` | Parameter value checks against their schema, and value suggestions from a spec |
| `openapi/specs/` | Shared specs used by other cases; real-world samples keep their license in `specs/real-world/LICENSES.md` |
| `json/` | JSONPath queries (RFC 9535 subset), JSON format and minify, parse error positions |
| `http/` | A request, the server behaviour, and the expected bytes on the wire, response fields and timing marks; body encoding, content type guessing and uploads (streamed files, progress, file errors) |
| `collection/` | A collection folder on disk and the expected model, plus round-trip, normalize, update, invalid and variable resolution cases |
| `collection/reload/` | Reload diff when the collection folder changes on disk: added, removed, changed, conflicts, kept edits and the merged collection |
| `auth/` | Auth sessions: login flows, OAuth 2 client credentials, refresh token and authorization code with PKCE (loopback redirect, scripted browser), OIDC discovery, expiry, 401 resend, cache, identities and secrets, the expected requests on the wire, token state and token cache |
| `keyvalue/` | Request tables: URL query text and rows both ways, OpenAPI serialization styles, bulk-edit text and pasted query strings or header blocks, header validation, and the effective headers of a request compared with the wire |
| `import/` | Postman collections and environments with the expected collection folder, import report and secrets; Postman script lines and the captures, covered tests and kept script each gives; cURL commands and the request each imports to; requests and their exact "Copy as cURL" commands, each imported back (README inside) |
| `captures/` | Values saved from responses: capture sources, misses, `when`, and where values are stored (run, environment, identity, secret store) |
| `secrets/` | Secret names and the environment variables `EnvironmentSecretStore` reads them from (CI) |
| `core-api/` | Commands and events of the core API as JSON messages that must round-trip unchanged |

Each folder's own README states the exact case schema.
