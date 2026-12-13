# Refetch cases

`SpecRefetcher` asks a spec's source whether it changed. URL sources go through a scripted fetcher that answers
each request with the next reply and records what was sent; file sources are written to a temp folder. The clock
is fixed, and every result's `checkedAt` must be its time.

```yaml
name: what the file shows
previous: {...}                 # the copy in use: a spec path under fixtures/openapi/ or inline
cases:
  - name: what this case shows
    url: "http://127.0.0.1:18200/openapi.json"   # default http://127.0.0.1:1/openapi.json
    headers: [{name, value}]    # what the first open sent (an API key, Authorization)
    validators:                 # omitted = none stored
      etag: "\"v1\""
      lastModified: "Tue, 01 Dec 2026 10:00:00 GMT"
      contentHash: previous     # SHA-256 hex, or `previous` for the previous copy's hash
    replies:                    # in order
      - {status: 200, headers: [{name, value}], body: ...}
      - {fail: true}            # the fetcher throws (refused, DNS, timeout)
    file: ...                   # instead of url: the file's bytes; `null` = no such file
    fileName: gone.yaml         # the file's name (default spec.yaml)
    expect:                     # subset match (../README.md, "Matching")
      result: unchanged | changed | failed
      validators: {etag, lastModified, contentHash}   # unchanged and changed; a hash equal to the previous one reads `previous`
      diff: {added, removed, changed}                 # changed (see ../diff/README.md)
      diffIsEmpty: true
      title: Shop 2                                   # changed: the new spec's title
      failure: {kind, reason}                         # failed
      sent: [{url, headers: [{name, value}]}]          # every request, in order
```

Bytes (`previous`, `body`, `file`): `previous` is the previous copy's bytes, a string is a spec path, `{text: ...}`
is verbatim text, and any other value is a document written as JSON.

## Rules

- Only GET. Headers sent, in order: the caller's headers (minus `If-None-Match` and `If-Modified-Since`), `Accept`
  when the caller gave none (discovery's spec `Accept`), `If-None-Match` from `etag`, `If-Modified-Since` from
  `lastModified`. The caller's headers go only to the source's origin (scheme, host, port; default ports filled
  in). A hop to another origin gets only `Accept` (the caller's, else ours) and the conditional headers, since any
  caller header may be a credential. Coming back to the source's origin sends them again.
- A redirect from `https` to anything else is refused (`insecureRedirect`) and not requested.
- `200`: the bytes' SHA-256 equal to `contentHash` is `unchanged`. Otherwise the bytes are parsed: not a spec is
  `failed` (`parse`); with no stored validators the same document is `unchanged`; else `changed` with the
  `SpecDiff` from the previous copy. `changed` with an empty diff means only ignored text changed (descriptions,
  examples, servers): the app stores the new copy and validators quietly and shows "In sync".
- `304` after a conditional request is `unchanged`; a newer `ETag` or `Last-Modified` on it is kept. `304` to a
  plain request is `failed` (`notModifiedWithoutCopy`).
- `301`, `302`, `303`, `307`, `308` follow `Location` (relative to the request URL), at most 5 times.
- Validators of a new copy are its `ETag`, `Last-Modified` and hash. Files have no `ETag` or `Last-Modified`.

| Failure kind | Reason |
|---|---|
| `network` | `Could not reach <host>` |
| `httpStatus` | `Server answered <status>`, `Server answered <status> without a Location`, `Too many redirects` |
| `insecureRedirect` | `Refused a redirect from https to <scheme>` |
| `notModifiedWithoutCopy` | `Server answered 304 to a plain request` |
| `fileUnreadable` | `Could not read <file name>` |
| `parse` | `Not a spec: <parser message>` |
| `cancelled` | `Cancelled` |
