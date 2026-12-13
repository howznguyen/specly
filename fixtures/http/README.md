# HTTP fixtures

Cases for the HTTP transport, the cookie jar, body encoding and uploads. Swift runner: `Tests/SpeclyHTTPTests/`.
No case uses the network: each wire case starts its own in-process server on `127.0.0.1`.

## Wire cases: `*.yaml`

```yaml
description: <text>
requires: [dualStackLocalhost]   # optional: skip unless localhost resolves to 127.0.0.1 and ::1 and `bind` can listen
server:
  bind: 127.0.0.1       # listen address; "::1" for an IPv6-only server (URLs then use http://localhost:{{port}})
  tls: false            # HTTPS with a self-signed certificate the runner generates (never stored in the repo)
  http2: false          # with tls: also offer h2 through ALPN
  stallReads: false     # never read from connections (uploads stall once the socket buffers are full)
  routes:               # first match on path (query ignored) and method (if given); otherwise 404
    - method: GET
      path: /search
      status: 200
      reason: OK        # default: the standard phrase
      headers: [{name, value}]   # written exactly, in order; HTTP/1.1 adds nothing (list Content-Length yourself)
      body: <text>      # or bodyBase64
      chunks: [<text>]  # HTTP/1.1 chunked framing, one write per chunk (list Transfer-Encoding yourself)
      chunkDelayMs: 0
      delayMs: 0        # wait before the response head
      closeAfterBody: false   # close the connection after the body (EOF-delimited if no Content-Length or chunking)
      closeOnReuse: false     # HTTP/1.1: close without answering when not the first request on its connection (not recorded)
      goAwayAfter: false      # HTTP/2: send GOAWAY on the connection after answering
      respondOnHead: false    # HTTP/1.1: answer when the head arrives, before the body (then read and dropped); stays open
options:                # transport options for every step; a step may override with its own `options`
  timeoutMs: 5000       # runner default 5000
  connectTimeoutMs: <ms>
  followRedirects: false
  maxRedirects: 10
  allowInsecureTLS: false
  http: automatic       # or http1Only
  decompress: true
  addDefaultHeaders: true
  userAgent: specly-fixtures   # runner default, so the real default can change without touching fixtures
  multipartBoundary: <text>    # fixed boundary; random when absent
  reuseConnections: true       # false: fresh connection, closed afterwards
  identity: <name>             # runs as this identity: own cookie jar, own connections
  idleTimeoutMs: <ms>          # case level only: the pool's idle timeout (default 60000)
  maxIdlePerKey: <n>           # case level only: idle HTTP/1.1 connections kept per key (default 6)
  maxConnectionsPerKey: <n>    # case level only: HTTP/1.1 connections open at once per key (default 6)
  sentBodyCaptureLimit: <n>    # body bytes the record keeps (default 1048576); the rest is sent, not recorded
generateFiles:          # made in a temp dir before the case, deleted after: {{generated}}/<name>; byte i is i % 251
  - {name: big.bin, size: 3000000}
steps:                  # run in order; steps share a cookie jar per identity and one connection pool per case
  - request:            # a resolved request: {method, url, headers?: [{name, value}], body?: <body>}
      method: GET
      url: "{{server}}/search?q=1"
    cancelAfterMs: <ms> # cancel the calling task after this long
    sleepBeforeMs: <ms> # wait before sending
    closeAllBefore: true  # close every pooled connection first
    concurrent: <n>     # send n copies at once; each result is checked against expect; {{index}} in the URL is the copy number
    staggerMs: <ms>     # start copy i after i * staggerMs
    cancelIndices: [i]  # with cancelAfterMs: cancel only these copies (they must fail with cancelled)
    copyTimeoutsMs: [ms]  # per-copy request timeout
    expectByIndex: {"1": <expect>}   # per-copy expectations replacing expect
    expect:
      error: <code>     # the step must fail with this TransportError code; only errorPath, uploadProgress and
                        # serverConnections are checked as well
      errorPath: <path> # with error: the error's path (the path as written in the request)
      headerIssue: {row, kind, character?}   # with error invalidHeader: the header issue
      maxElapsedMs: <ms>
      sentHead: [<line>]          # HTTP/1.1: exact head lines; the wire bytes are lines joined by CRLF, then CRLF CRLF
      sentHeaders: [{name, value}]  # the header list as sent (HTTP/2: HEADERS frame, pseudo-headers first)
      sentBody: <text>  # or sentBodyBase64 (the recorded body: at most sentBodyCaptureLimit bytes)
      sentBodySize: <n>     # body bytes sent
      sentBodyRecorded: <n> # body bytes the record kept
      serverBodySize: <n>   # body bytes the server received
      serverBodySha256: <hex>   # lower-case SHA-256 of what the server received
      uploadProgress:       # the send's uploadProgress events
        none: true          # there were none (no body), or:
        total: <n>          # every event's total
        first: 0            # first and last `sent`
        last: <n>
        minEvents: <n>
        maxEvents: <n>
        restarts: <n>       # events at sent 0 (one per hop; default: at most 1)
      progressStoppedBelow: <n>   # (cancelled or failed sends too) the last event's `sent` is below this
      bodyCutShort: true    # the server answered before the body was complete; server-side head/body checks skipped
      url: <final URL>
      status: 200
      reason: OK        # "" for HTTP/2
      httpVersion: HTTP/1.1      # HTTP/1.0, HTTP/1.1, HTTP/2
      alpn: none        # none, http/1.1, h2
      remoteIP: 127.0.0.1   # the IP the response came from (remoteAddress without port)
      headers: [{name, value}]   # exact response headers, in order received
      body: <text>      # or bodyBase64; the body after content decoding
      decodedContentEncoding: none   # none, gzip, deflate (brotli is not decoded: the body stays as received)
      wireBodySize: <bytes before decoding>
      redirects: [{status, url}]     # hops followed, oldest first
      timings: [dnsResolved, connected, tlsHandshakeDone, requestSent, firstByte, completed]   # marks that must be present and >= 0
      reused: true      # the hop ran on a pooled connection (single sends)
      reusedCount: <n>  # with concurrent: how many sends were reused
      serverConnections: <n>   # TCP connections the server accepted so far, after this step
      poolIdle: <n>     # idle HTTP/1.1 connections in the pool after this step
      poolHTTP2: <n>    # shared HTTP/2 connections in the pool after this step
      poolWaiting: <n>  # sends still waiting for a connection after this step
      dequeuedCount: <n>  # successful sends that waited for a connection (have a dequeued mark)
      minQueueMs: <ms>  # the longest queue wait among the successful sends is at least this
      serverOrder: [<target>]   # request targets in the order the server received them during the step
      minWaitMs: <ms>   # firstByte - requestSent must be at least this (the route's delayMs)
```

Placeholders substituted before parsing: `{{server}}` (`http://127.0.0.1:<port>` or `https://...`),
`{{authority}}` (`127.0.0.1:<port>`), `{{port}}`, `{{generated}}` (the temp dir of `generateFiles`).
File paths in bodies are relative to `fixtures/http/files/` (the transport's `fileRoot`); absolute paths are used as is.

Timings are phase marks in ms from the start of each hop (see `fixtures/core-api/README.md` for the durations).
On every successful step the runner checks that the present marks never decrease in the order
`dequeued, dnsResolved, connected, tlsHandshakeDone, requestSent, firstByte, completed`. `delayMs` delays only the response,
after the server has read the request; with HTTP/2 the connection's SETTINGS frame still goes out at once.

Besides the expectations, for HTTP/1.1 the runner checks that the raw head the server read for each hop is
byte-identical to the head the client recorded as sent; for a single send it also checks that the server received
as many body bytes as the client says it sent, and the same bytes when the record holds the whole body.

Transport rules pinned here:

- Header order on the wire: `Host` (unless the request sets it), the request's headers as given (case kept,
  duplicates kept), then defaults the request does not set, compared case-insensitively: `User-Agent`, `Accept: */*`,
  `Accept-Encoding: gzip, deflate` (only when decoding is on), `Cookie` from the jar, `Content-Type` from the body,
  `Content-Length` (when the body is not empty, or always for POST, PUT and PATCH).
- With `addDefaultHeaders: false` only `Host`, `Cookie`, `Content-Type` and `Content-Length` are added.
- A request `Cookie` header is kept and jar cookies with other names are appended to it.
- HTTP/2: the same list lower-cased after `:method, :scheme, :authority, :path`, without `connection, keep-alive,
  proxy-connection, transfer-encoding, upgrade, host` and without `te` unless it is `trailers`.
- Headers are checked before connecting with the same rule as the headers table (`fixtures/keyvalue/headers.yaml`,
  on the resolved text). A name must be an RFC 9110 token (letters, digits and ``!#$%&'*+-.^_`|~``). A value
  may not hold CR, LF, NUL or another control character (tab is allowed). A failure is `invalidHeader` with
  `headerIssue` `{row, kind, character}`, where `row` is the header's index in the request. No connection is opened.
- Connection reuse: requests share a connection only with the same scheme, host, port, TLS settings, HTTP
  version preference, identity and cookie jar. HTTP/1.1 carries one exchange at a time and goes back to the
  pool after a complete response unless the request or response says `Connection: close`, the response is not
  HTTP/1.1, the status is 101, or the request set `Content-Length`/`Transfer-Encoding` by hand. HTTP/2 shares one
  connection per key for concurrent streams and stops taking new ones after GOAWAY. A reused hop has
  `reused: true` and no dnsResolved, connected or tlsHandshakeDone marks. When a reused connection fails before any
  response byte, GET, HEAD, OPTIONS, TRACE, PUT and DELETE are sent once more on a fresh connection; other methods fail.
- Connection limits: at most `maxConnectionsPerKey` HTTP/1.1 connections per key (in use, idle or being opened).
  A send over the limit waits in a first-come-first-served queue and gets the first connection returned, or a
  slot when a connection closes; cancelling or timing out a queued send removes only that send. HTTPS sends with
  automatic version to a key with no connection share one connect: if ALPN picks h2 they all become streams on it,
  if it picks HTTP/1.1 they follow the limit and queue, and if the connect fails they all get its error (if the
  connecting send was cancelled instead, the others try again). A send that waited has a `dequeued` mark.
  `reuseConnections: false` sends are outside the pool and its limit.
- Redirects are not followed by default. When followed: 303 (except HEAD), and 301/302 after POST, become GET
  without a body; `Authorization`, `Cookie` and `Proxy-Authorization` set by hand are dropped when the origin changes.
- Error codes: `invalidURL, unsupportedScheme, invalidHeader, bodyFile, bodyFileMissing, bodyFileIsDirectory,
  bodyFileUnreadable, bodyFileChanged, dns, connect, tlsCertificate, tls, timeout, cancelled, connectionClosed,
  protocolError, tooManyRedirects, bodyTooLarge, decompression`.

## Uploads (file and multipart bodies)

- **Planned before sending.** Every file of a body (file body or enabled file part) is checked and measured before
  anything is sent: an empty path on a file body or a path that does not exist is `bodyFileMissing`, a folder is
  `bodyFileIsDirectory`, a file that cannot be opened is `bodyFileUnreadable`, a relative path with no file root is
  `bodyFile`. The error carries `path`, the path as written. No connection is opened. Disabled parts are not checked.
- **Exact length.** `Content-Length` is the planned length (never chunked encoding). HTTP/2 sends it as
  `content-length` too. Files are read from disk in chunks while sending, each chunk written after the previous one
  left, so memory does not grow with the file (`large-upload/`). A file that got shorter since it was measured stops
  the upload with `bodyFileChanged`; a file that grew is sent at its measured length.
- **Content type.** A file body or file part with no content type gets one from the extension of its path (not the
  announced filename), case-insensitively, from the table in `content-types/table.yaml`; else
  `application/octet-stream`. Text parts get no `Content-Type` line.
- **Empty files and slots.** An empty file is sent with zero content bytes. A multipart file part with `file: ""` is an
  empty slot (no file chosen yet) and is sent as a browser sends an empty file input: `filename=""` (or its own
  `filename`), `Content-Type: application/octet-stream` (or its own), no content.
- **Names.** Part names and filenames escape `"` as `%22`, CR as `%0D` and LF as `%0A` (WHATWG); nothing else changes.
- **Progress.** `uploadProgress(sent, total)` per hop: first `sent: 0`, then whenever 1% of the total or 50 ms passed
  since the last event, and always a last one at `sent == total` when the body was sent completely. `sent` counts
  bytes handed to the connection. No events without a body. A redirect that keeps the body (307, 308), a retry on a
  fresh connection, and a resend after a 401 (`fixtures/auth/unauthorized-resend-upload-progress.yaml`) start again at 0.
- **Record.** `SentRequest.body` keeps the first `sentBodyCaptureLimit` bytes; `bodySize` counts every byte sent
  (in JSON only when it differs from the recorded length).
- **Stopping.** Cancelling or a timeout stops the upload and closes the connection (HTTP/2: resets only the stream).
  A response that arrives before the body was sent completely stops the upload, is returned as the response, and
  the connection is closed instead of reused.

## Cookie jar cases: `cookies/*.yaml`

```yaml
description: <text>
steps:
  - at: <unix seconds>   # the jar's clock for this step
    identity: <name>     # optional, default "default": each identity has its own jar
    url: <request URL>
    setCookie: [<Set-Cookie value>]   # stored as if received from `url`
    expectCookie: <Cookie header value for a request to `url`>
    expectNoCookie: true
    expectJar:            # every stored, unexpired cookie of this identity, in storage order
      - {name, value, domain, hostOnly, path, secure, httpOnly, expires}   # expires: unix seconds, absent for session cookies
```

Rules (RFC 6265 basics): `Max-Age` wins over `Expires`; `Max-Age <= 0` or a past date deletes; a cookie with the
same name, domain and path replaces the old one and keeps its creation time; `Domain` must domain-match the host
(IP hosts never match a suffix) or the cookie is ignored; no `Path` (or one not starting with `/`) means the default
path; `Secure` cookies only go to `https`; header order is longer path first, then older first. Not implemented:
the public suffix list and SameSite enforcement.

## Body encoding cases: `bodies/*.yaml`

A list of `{description, body, boundary?, contentType, bytes | bytesBase64}` or `{description, body, error, errorPath?}`.
Encoding `body` (files relative to `fixtures/http/files/`) gives exactly `bytes` (as text, or `bytesBase64`) and the
default `contentType`, and the planned length equals the byte count. Runner switches:

- `unreadable: true`: `{{unreadable}}` is a file the runner makes with mode 000 (the case is skipped as root, where
  permissions are not enforced).
- `noFileRoot: true`: encode without a file root.
- `shrinkAfterPlan: <n>`: `{{shrinking}}` is a copy of `users.csv`; the runner plans the body, cuts the copy to `n`
  bytes, then reads it.
- `{{files}}`: the absolute path of `fixtures/http/files/`.

## Content types: `content-types/table.yaml`

`{cases: [{path, contentType}]}`: the guess for each path. Every extension in the table is listed.

## Large upload: `large-upload/large-upload.yaml`

A 200 MB file generated at test time is uploaded per run (`{name, server, allowInsecureTLS?, body: file | multipart,
expectHTTPVersion}`); resident memory may grow by at most `maxResidentGrowthMB` while it runs.

## `files/`

Files used by `file` bodies and multipart file parts (each a few bytes): `note.txt`, `users.csv`, `pixel.png`
(a 1x1 PNG), `Photo.JPG` (upper-case extension), `plain` (no extension), `empty.txt` (zero bytes) and `folder.d/`
(a folder, for `bodyFileIsDirectory`).

## Connecting to every address (Happy Eyeballs)

A name is resolved once (the `dnsResolved` mark) to every IPv4 and IPv6 address. The connect then races them as in
RFC 8305: IPv6 first, the next address 250 ms later or as soon as an attempt fails, the first connection wins and the
others are closed. `connected` is when the winning attempt connected; `connectTimeout` covers the whole race. A losing
attempt never reaches the exchange. Cases: `happy-eyeballs-ipv4-only` and `happy-eyeballs-ipv6-only`, where only one
family listens and the URL says `localhost`. They carry `requires: [dualStackLocalhost]`: a runner skips them (and
says so) where `localhost` does not resolve to both 127.0.0.1 and ::1, or the server cannot listen on its `bind` address (a
Docker container without IPv6).

## Stress runs (`stress/*.yaml`)

```yaml
description: <text>
cases: [<wire case file in this folder>]
iterations: 200        # with SPECLY_STRESS=1 (SPECLY_STRESS_ITERATIONS=<n> overrides)
quickIterations: 5     # in every test run
loadThreads: 0         # busy threads beside the run; 0 means one per core
```

The runner repeats each listed case with every check it makes, while busy threads keep every core loaded so event
loop and thread pool scheduling varies. `timing-order.yaml` pins the rule that marks never decrease. It is the fix
for an empty file body: its end of request used to be written by the upload task after the server, which sees a
complete request after the head, had already answered (`requestSent` after `firstByte`). A body of length 0 is now
written with the head. `requestSent` is also left unset when the response began before the whole request went out
(an early answer such as `upload-early-response.yaml`).

