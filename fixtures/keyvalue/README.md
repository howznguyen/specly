# Key/value fixtures

Cases for the request tables (query params, headers, form fields). They cover:
- query rows and URL text, converted both ways
- OpenAPI serialization styles
- the bulk-edit text
- header checks
- the headers a request really sends

Swift runners:
- `Tests/SpeclyCoreTests/KeyValueFixtureTests.swift` (the first four files)
- `Tests/SpeclyHTTPTests/EffectiveHeadersTests.swift` (`effective-headers/`)

## `url-query.yaml` (URLQuery)

```yaml
split:   # URL text -> rows; also join(split(url)) == url, byte for byte
  - {description, url, base, items: [{name, value, rawName?, rawValue?}], fragment?, emptyQueryMark?}
join:    # rows -> URL text
  - {description, base, items: [{name, value, enabled?, rawName?, rawValue?}], fragment?, url}
merge:   # after the user edits the URL text
  - {description, parsed: [item], previous: [item], expected: [item]}
edits:   # table operations against a URL; after each step the URL is checked
  - description: <text>
    url: <start>
    steps:
      - {set: {index, name?, value?, enabled?} | add: {name, value} | remove: <index> | typeURL: <text>, url, rows?}
```

`value: null` means the row has no `=` (`?flag`). In `edits`, `rows` lists `name=value`, with ` (off)` for disabled rows.

Rules:

- **Delimiters.** The query starts at the first `?` and ends at the first `#`. Rows are split at `&`, and the name ends at the first `=`.
- **Templates.** `{{templates}}` are opaque: a delimiter inside one does not count, and their text is never encoded or decoded.
- **Displayed text.** A row's `name` and `value` are decoded for display: valid `%XX` escapes become UTF-8 text, and `+` becomes a space. An escape that is not valid UTF-8 stays as written. The spelling from the URL is kept in `rawName` and `rawValue`.
- **Writing back.** `join` writes enabled rows in order. A row whose decoded text still equals its raw spelling is written raw. Otherwise its text is encoded: RFC 3986 unreserved characters and `! $ ' ( ) * , ; : @ / ?` stay, and everything else becomes `%XX` of its UTF-8 bytes, including space, `+`, `&`, `=`, `#`, `%` and non-ASCII. Text inside templates stays verbatim.
- **Edge cases.** Empty segments (`a=1&&b`) are kept as empty rows. A bare `?` is kept (`emptyQueryMark`).
- **Merge.** `merge` puts back each disabled row from `previous` after the same number of enabled rows it followed there, so a disabled row survives the user editing the URL text.

### Two spellings, one rule: the bar never lies

A request's query can come from two places, and each keeps its own spelling on the wire:

- **Text typed in the URL** (the URL bar, or `url` in a request file) is sent as the user spelled it. `a,b` stays
  `a,b`, and `New+York` stays `New+York`. Rows parsed from it keep that spelling (`rawName`, `rawValue`), and
  typed or edited text is encoded leniently, as described above.
- **The structured query list** (`Request.query`, rows from the spec or the table) is encoded strictly. Every byte
  outside RFC 3986 unreserved characters is `%XX`. A comma in a value becomes `%2C`, which OpenAPI requires
  without `allowReserved`.

The URL bar shows the URL as typed, followed by the structured rows in their strict spelling
(`URLQuery.barText(url:structured:)`, `URLQuery.structuredItems`). So the bar shows exactly what is sent: a comma in a
structured row shows as `%2C` in the bar too.

`url-query.yaml` `structured:` pins this. For each case the runner resolves the request with `variables` and checks
that the URL sent equals the bar text with its templates replaced:

```yaml
structured:
  - {description, url, variables?: {<name>: <value>}, query: [{name, value, enabled?}], bar: <text>}
```

## `styles.yaml` (ParameterSerializer, ParameterStyle)

```yaml
query:  [{description, name, value: <JSON>, style?: form, explode?: <style default>, allowReserved?: false, query: <text>, rows?: ["name=value"]}]
path:   [{description, name, value, style?: simple, explode?: false, path: <text>}]
header: [{description, value, explode?: false, header: <text>}]
editor: [{description, text, style, items: [<text>], back: <text>}]
swagger2: [{collectionFormat: <text or null>, location, style: <style or null>, explode?}]
```

The rows are the OpenAPI 3.1 style table:
- form, spaceDelimited (`%20`), pipeDelimited (`|`), deepObject (`id[key]=value`, nested `id[a][b]`, arrays repeat the key)
- simple, label (`.`), matrix (`;name=`)
- `tabDelimited` (`%09`), which stands for Swagger 2.0 `tsv`

Item text is percent-encoded outside the unreserved characters. A delimiter the style adds is not encoded. With `allowReserved` the reserved characters `:/?#[]@!$&'()*+,;=` are kept. Header values are not encoded.

Primitive values become text: strings as they are, numbers and booleans as JSON (`2.0` becomes `2`), and `null` as empty. Editor text splits at `,`, a run of spaces for spaceDelimited, `|`, or a tab. Items are trimmed and empty items are kept.

## `bulk-edit.yaml` (BulkEdit)

```yaml
roundTrip:   [{description, text, rows: [{name, value, enabled?}]}]   # print(rows) == text and parse(text) == rows
parse:       [{description, text, rows, printed}]                     # printed == print(parse(text)); parse(printed) == rows
queryString: [{description, text, rows}]
headerBlock: [{description, text, rows}]
```

Format:
- One `name: value` per line, and `// ` at the start disables a row.
- Blank lines are ignored.
- The name ends at the first `": "`, else at the first `:`. A line with no colon is a name with an empty value.
- `print` writes `name: value`, or `name:` for an empty value.

Pasted text:
- **Query strings:** `?` and `#fragment` are optional, and a whole URL is accepted. Empty segments are skipped.
- **Header blocks:**
  - In `Name: value` lines, a request line and `:pseudo` headers are skipped.
  - In a curl command line, the arguments of `-H`/`--header` become headers. `X;` is an empty header, and `X:` (which removes a header in curl) is skipped.
  - `-A`, `-e` and `-b name=value` become `User-Agent`, `Referer` and `Cookie`.
  - Shell quoting and backslash-newline continuations are understood.

## `headers.yaml` (HeaderValidation, HeaderRules)

```yaml
validate: [{description, name, value, issues: [{kind, character?}]}]
rows: {rows: [{name, value, enabled?}], issues: [{row, kind, character?}]}
transportControl: [{name, control: <host | contentLength | transferEncoding | connection | null>}]
```

The issue kinds are:
- `emptyName`
- `invalidNameCharacter`: outside the RFC 9110 token characters `!#$%&'*+-.^_\`|~`, digits and letters
- `valueLineBreak`: CR or LF
- `valueNUL`
- `valueControlCharacter`: another control character, or DEL. Tab is allowed.

Each issue names the first bad character. Disabled rows are not checked, and text inside `{{templates}}` is skipped.
The transport applies the same rule to the resolved headers before connecting (`fixtures/http/invalid-header.yaml`).
Every character counts there, so a name that still holds `{{` is refused. It fails with `invalidHeader`, and the
error's `headerIssue` is the same issue, with the header's index in the request as `row`.

## `effective-headers/*.yaml` (RequestPreview)

```yaml
description: <text>
server: <ServerSpec as in fixtures/http/README.md>   # also answers login calls
collectionAuth: <Auth JSON>          # the synthetic collection's auth
environment: <Environment JSON>      # variables, identities, defaultIdentity
identity: <name>
secrets: {<name>: <value>}           # under SecretKey(collection, environment, name)
request: {method?, url, headers?: [{name, value, enabled?}], query?, auth?, body?}
live: true                           # live mode: preview from the resolved request + its Auth (no collection)
specHeaders: [<name>]                # rows that came from the spec
options: {multipartBoundary?, addDefaultHeaders?, decompress?}
cookies: [{url, setCookie: [<Set-Cookie>]}]   # put in the session's jar first
preview:   {url?, urlPlaceholder?, bodyError?, headers: [{name, value, source, control, placeholder?, detail?}]}
send: true                           # default: send and compare with the wire
afterSend: {...}                     # the preview again after the send (new token state); must equal the wire too
```

How the runner works:
- It previews the request, then sends it to the in-process server through `AuthenticatedSender`. In live mode it sends through `AuthSession.send` with the static auth applied.
- It then checks that the preview's `Name: value` list equals the HTTP/1.1 head on the wire, in order, and that the URL matches.
- When a value is a `placeholder`, it checks only the names. Placeholders are a login token not yet obtained (`{{accessToken}}`, "signs in when sent") and a random multipart boundary (`<random>`).

`source` is one of:
- `user` or `spec`: table rows
- `auth`: bearer, basic, API key header, or session token
- `body`: Content-Type, Content-Length
- `cookie`: the jar
- `transport`: Host, User-Agent, Accept, Accept-Encoding

`control` is one of:
- `row`: edit or disable the row
- `override`: computed; a row with the same name is sent instead
- `fixed`: computed and always sent

The order and values come from `NIOHTTPTransport.plannedHeaders`, the same function the transport writes with.
