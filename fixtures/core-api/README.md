# Core API fixtures

The JSON shape of the commands and events that the app, the CLI and the MCP server exchange with the core
(`Sources/SpeclyCore/API/CoreAPI.swift`). Swift runner: `Tests/SpeclyCoreTests/ResolutionFixtureTests.swift`.

One message per file. `command-*.json` decode as a command, `event-*.json` as an event. Decoding and encoding
again must give the same JSON value (key order and whitespace do not matter).

Shape: an object with `type` and the payload's fields beside it. Binary fields (`body`) are base64. Optional fields
are left out when absent.

`sent.body` holds at most the first `sentBodyCaptureLimit` bytes of the request body (1 MiB by default).
`sent.bodySize` is the number of body bytes sent. It is present only when the body was cut short (larger than
`body`); when it is absent, `body` is the whole body and its length is the size.

| `type` | Kind | Fields |
|---|---|---|
| `sendRequest` | command | `id`, `collection` (folder path), `request` (path inside it), `environment`?, `identity`? |
| `cancelRequest` | command | `id` |
| `requestProgress` | event | `id`, `phase` (`resolving, dnsResolved, connected, tlsHandshakeDone, requestSent, firstByte, receivingBody`), `elapsed` (ms) |
| `responseReceived` | event | `id`, `response` (status, reason, httpVersion, alpn?, remoteAddress?, sent {method, url, httpVersion, headers, head?, body, bodySize?}, headers, body, decodedContentEncoding?, wireBodySize, timings {dequeued?, dnsResolved?, connected?, tlsHandshakeDone?, requestSent?, firstByte?, completed?}, redirects, reused, connectionID?) |
| `requestFailed` | event | `id`, `error` {`code`, `message`} |

`reused` is true when the hop ran on a connection kept open from an earlier exchange; such a hop has no
`dnsResolved`, `connected` or `tlsHandshakeDone` marks (`event-response-received-reused.json`). Readers treat a
missing `reused` as false. `connectionID` numbers connections within one process (same number, same connection).

`dequeued` is present only when the send had to wait for a connection (queued behind the per-host HTTP/1.1
limit, or waiting for another send's connect); readers treat it as absent in older JSON
(`event-response-received-queued.json`). queue = `dequeued`.

`timings` holds phase marks: milliseconds from the start of the hop to the end of each phase, never decreasing in
the order above, absent when a phase did not happen. Durations are differences of marks: dns = `dnsResolved - (dequeued or 0)`,
connect = `connected - dnsResolved`, tls = `tlsHandshakeDone - connected`, send = `requestSent - (tlsHandshakeDone
or connected or dequeued or 0)`, wait = `firstByte - requestSent`, download = `completed - firstByte`, total = `completed`.
`firstByte` is the first byte of the response itself (HTTP/1.1: the first byte read after the request; HTTP/2: this
stream's first frame), never connection traffic such as the HTTP/2 SETTINGS frame.
