# Discovery cases

Discovery takes a pasted URL and builds candidates, in order:

1. the pasted URL itself (query and fragment dropped, empty path read as `/`);
2. the standard paths under the pasted path (or the folder of a pasted file such as `/spec/openapi.yaml`), then under
   each parent path up to the origin, nearest first (`/api/reference/...`, `/api/...`, `/...`). The standard paths are
   `/openapi.json`, `/openapi.yaml`, `/swagger.json`, `/v3/api-docs` (Spring), `/docs/openapi.json`, `/api-json` (NestJS),
   `/api-docs`, plus `/rest/v1/` when the port is 54321 (Supabase);
3. under the pasted path, then under the origin: each of `/v1`, `/v2`, `/v3`, `/api`, `/api/v1` with `/swagger.json`
   then `/openapi.json`;
4. under the origin: the NestJS spec siblings `/docs-json` and `/api/docs-json`, then the common docs pages `/docs`,
   `/api/docs`, `/swagger` and `/api` (read like any docs page, below);
5. when the host is loopback (`localhost`, `*.localhost`, `127.0.0.1`, `::1`, `0.0.0.0`) and `includeLocalDevPorts` is on:
   the standard paths on port 8787 (`wrangler dev`), then `/rest/v1/` on port 54321 (Supabase local),
   unless the pasted port is already that one.

A URL appears once, at its first place.

**Docs pages.** A 2xx HTML answer that is a docs viewer is read for the spec URL it loads:

| Viewer | Recognised by | Spec URL from |
|---|---|---|
| Swagger UI | `swagger-ui` or `SwaggerUIBundle` in the page | `url: "..."` literals (also inside `urls: [...]`) and any spec-looking URL (ends in `.json`, `.yaml`, `.yml`, `/api-docs`, `/openapi`) in inline script text; then the page's scripts (below); then `configUrl` documents, read as JSON for `url` / `urls[].url` (springdoc) |
| ReDoc | `<redoc`, `Redoc.init(` | `spec-url` attribute, `Redoc.init("...")` |
| Scalar | `id="api-reference"`, `@scalar/api-reference` | `data-url` attribute |
| RapiDoc | `<rapi-doc` | `spec-url` attribute |

**Inline specs.** A docs page, or one of its scripts, may carry the spec itself: the JSON object after a
`swaggerDoc:` property (NestJS `swagger-ui-init.js`, inside `let options = {...}`) or a `spec:` property
(`SwaggerUIBundle({spec: {...}})`), quoted or not. The object is cut out by matching braces (strings and comments
skipped); a value that is not an object (`spec: spec1`) is not one. The first that parses as a spec wins at once:
the page itself (`found`, detail `<viewer>, inline spec`) or the script (`found`, detail `inline spec`, reported
right after the page), and its URL is the spec URL. No further request is made. Scripts up to 20,000,000 bytes are
searched for an inline spec, also over the 200,000-byte scan limit below. A 2xx answer that is not a spec but holds an
inline spec (a known init script URL, as auto-sync fetches it) is found the same way.

**Siblings.** NestJS serves the spec next to its docs page: for a docs page at path `<p>` (not `/`, not a file name
with a dot), `<p>-json` and then `<p>-yaml` (a trailing `/` dropped first) are tried right after the page's own spec
URLs, outside the 5-URL cap.

**Scripts.** A Swagger UI page's `<script src>` files are fetched and scanned like inline script (`url`, `urls`,
`configUrl`, `Redoc.init`, spec-looking URLs); for the other viewers only when the page itself names no spec URL.
Only same-origin scripts (scheme, host and port of the page), not bundles (names ending in `bundle.js` or `.min.js`,
`standalone-preset`, `redoc.standalone.js`, Google Tag Manager). Set-up names first (containing `init`, `config`,
`setup`, `start`, `main`, `index` or `app`), then page order, at most 5. A script over 200,000 bytes is not scanned
(`docsConfig` with detail `too large`). Then at most 2 `configUrl` documents (from the page or its scripts).

URLs resolve against the page (or script) URL; `&amp;`, `&quot;`, `&#39;` are decoded. Same-host URLs come first,
then others, at most 5 per page, and they are tried **right after the page** (after its script and config fetches).
A URL that was already a later candidate moves up to that place. Pages and scripts are only read, never run.

**Report.** `attempts` lists every candidate in candidate order: each request made (with `status`, `detail` and
`elapsedMs`), redirect hops and docs scripts right after the request that led to them, and after the winner every
remaining candidate as `notNeeded`. Timing (`elapsedMs`) is reported but never part of a fixture.

**Concurrency.** Up to `maxConcurrentProbes` (default 4) requests are in flight. Answers are taken in candidate
order: the first candidate in order that is a spec wins, even when a later one answers first, and the reported
attempts are the same whatever the timing. Requests still in flight when the winner is known are cancelled; like
every candidate after the winner they are reported as `notNeeded`, so the report does not depend on timing.

Every spec request asks for `Accept: application/openapi+json, application/json;q=0.9, application/yaml;q=0.8, ...`;
docs scripts and configs ask for `text/html, application/javascript;q=0.9, application/json;q=0.9, */*;q=0.5`.

```yaml
name: what this case shows
base: http://localhost:3000
options: {includeLocalDevPorts: false, maxConcurrentProbes: 4}   # defaults: true, 4
unreachable: ["http://localhost:8787"]   # URL prefixes whose fetch throws (connection refused)
server:                                  # exact URL -> answer; other URLs answer 404
  http://localhost:3000/openapi.json:
    status: 200                          # default 200
    headers: {Content-Type: application/json}
    body: {...}                          # JSON value, or
    bodyText: "..."                      # verbatim text, or
    bodyFile: specs/acme-3.1.yaml        # a file relative to fixtures/openapi/
    delayMs: 50                          # hold the answer back (to make concurrent answers arrive out of order)
    padTo: 250000                        # pad the body with spaces to this many bytes
expect:                                  # subset match (see ../README.md)
  outcome: found                         # found | needsAuth | notFound
  specURL: http://localhost:3000/openapi.json   # after redirects; null unless found
  pageURL: http://localhost:3000/docs   # the docs page that led to the spec (named it, or held it inline), for
                                        # display; null when the spec URL itself was a candidate
  authURL: ...                           # first URL that answered 401/403
  authScheme: Basic                      # first word of its WWW-Authenticate, if any
  title: Acme API                        # the found spec's title
  peakConcurrency: 4                     # most requests the fixture server saw in flight at once
  attempts:                              # every reported request, in candidate order
    - {url, result, status?, detail?, via?}   # via: the docs page that named this URL
```

`result` per attempt and its `detail`:

| result | when | detail |
|---|---|---|
| `found` | 2xx that parses as a spec, or a page or script with an inline spec | `<viewer>, inline spec` or `inline spec` for inline ones |
| `notASpec` | 2xx that is HTML but not a docs page (`text/html`, `application/xhtml+xml`, or a body starting with `<!doctype html` / `<html`), empty, or not a spec | `HTML page`, `empty body`, or `<parse error code>: <message>` |
| `docsPage` | 2xx HTML page of a docs viewer | `Swagger UI`, `ReDoc`, `Scalar` or `RapiDoc` |
| `docsConfig` | a script or config document fetched for a docs page (reported right after the page) | how many spec URLs it named, or `too large` |
| `needsAuth` | 401 or 403 | auth scheme from `WWW-Authenticate` |
| `notFound` | 404, 405, 410 | |
| `httpError` | any other status | |
| `redirected` | 3xx with `Location` (followed, up to 5 hops) | the absolute target URL |
| `tooManyRedirects` | hop limit reached, or a redirect back to a URL already in the same chain | `redirect loop` or the Location |
| `networkError` | the fetcher threw | the error text |
| `skipped` | an earlier candidate (in order) on the same origin had a network error | `origin unreachable` |
| `notNeeded` | a candidate after the winner (no request reported, even if one was in flight) | |

Outcome: `found` if any attempt was found; else `needsAuth` if any attempt answered 401/403; else `notFound`.
A 401 never ends discovery early: a later path may still have an open spec.
