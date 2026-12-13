# OpenAPI fixtures

Cases for `SpeclyOpenAPI`: parsing, discovery, diff, response validation and example bodies.
Every file is YAML or JSON. The Swift runners in `Tests/SpeclyOpenAPITests/` only load and compare.

| Path | What a case holds | Schema |
|---|---|---|
| `*.yaml` (this folder) | A spec, responses or bodies, and the expected findings | below |
| `parse/` | A spec and the expected model, or the expected error | [parse/README.md](parse/README.md) |
| `discovery/` | A server's answers per URL and what discovery must report | [discovery/README.md](discovery/README.md) |
| `diff/` | Two versions of a spec and the expected endpoint diff | [diff/README.md](diff/README.md) |
| `rebase/` | Two versions of a spec, a saved request, and the merged request with changes and conflicts | [rebase/README.md](rebase/README.md) |
| `refetch/` | A previous copy, scripted server replies or a file, and the refetch result | [refetch/README.md](refetch/README.md) |
| `examples/` | A spec, a schema or operation, and the exact example body | [examples/README.md](examples/README.md) |
| `specs/` | Specs shared by the cases; `specs/docs-pages/` are small docs-viewer pages written for discovery cases. `specs/real-world/` are public samples, licenses in [specs/real-world/LICENSES.md](specs/real-world/LICENSES.md) | |

## Spec references

Wherever a case has a spec (`spec`, `before`, `after`), the value is either a path relative to this folder
(`specs/acme-3.1.yaml`) or the spec itself, inline.

## Matching

Unless a README says "exact", expected values are matched as a **subset**:

- An expected object matches when each of its keys matches the actual value. Extra actual keys are fine.
- An expected `null` means the actual value is absent or `null`.
- An expected array must have the **same length** and match item by item, in order.
- Scalars must be equal. Numbers compare by value (`1` equals `1.0`).

The actual value is the JSON shape of the model (`Codable` output: absent optionals are left out, enums are their raw string).

## Response validation cases (`*.yaml` here)

```yaml
spec: specs/acme-3.1.yaml          # or inline
cases:
  - name: the mock's three drifts
    # Either check a whole response of an operation ...
    operation: {method: get, path: "/users/{id}"}   # method lowercase, path template as in the spec
    response: {status: 200, contentType: application/json}   # contentType optional
    # ... or check a body against a schema pointer (then `response` and `operation` are not used):
    # schema: "#/components/schemas/User"
    body: {"id": "42"}               # the body as a JSON value, written as JSON
    # bodyText: "raw text"           # or the body bytes verbatim (for broken JSON, HTML, ...)
    expect:                          # with `operation`: a ValidationReport; with `schema`: {findings: [...]}
      matchedStatus: "200"           # response key that matched: "200", "4XX", "default"; null if undeclared
      matchedMediaType: application/json
      schemaPointer: "#/paths/~1users~1{id}/get/responses/200/content/application~1json/schema"
      findings:                      # sorted by pointer, then rule
        - {pointer: /id, rule: type, expected: integer, actual: string, schemaPointer: "#/components/schemas/User/properties/id/type"}
```

A finding:

| Field | Meaning |
|---|---|
| `pointer` | JSON pointer into the body (`/address/city`, `/roles/0`). `""` is the whole body and is used for status and content-type findings. For `required` it points at the missing member. |
| `rule` | The JSON Schema keyword that failed (`type`, `required`, `enum`, `const`, `format`, `pattern`, `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum`, `minLength`, `maxLength`, `minItems`, `maxItems`, `uniqueItems`, `multipleOf`, `additionalProperties`, `oneOf`, `anyOf`, `not`, ...), or one of `undeclaredStatus`, `undeclaredContentType`, `invalidJSON`, `unresolvedRef`, `schemaError`, `false` (a `false` schema). |
| `expected` | The keyword's value in the spec (after 3.0 conversion). `type`: the declared type(s). `oneOf`/`anyOf`: the number of branches. `unresolvedRef`: the `$ref` text, when known. `undeclaredStatus` / `undeclaredContentType`: the declared keys. Absent for `required` and `additionalProperties`. |
| `actual` | The body value at `pointer`; for `type` its JSON type name (`string`, `integer`, ...); for `oneOf`/`anyOf` how many branches matched; for `undeclaredStatus` the status; for `undeclaredContentType` the header (absent if none). Absent when the value is missing. |
| `schemaPointer` | The broken keyword's location in the spec (`#/components/schemas/User/required`), not percent-encoded. |
| `message` | Specly's own English line, built only from `rule`, `expected`, `actual` and the body value (never the validator library's text). Pinned in the cases; see "Messages" below. |

Behaviour pinned here:

- Status lookup: exact code, then `2XX`-style range (case-insensitive), then `default`. No match: one `undeclaredStatus` finding, nothing else checked.
- Content type: parameters and case are ignored; exact, then `type/*`, then `*/*`. A declared response with no `content` accepts anything. No match: one `undeclaredContentType` finding.
- The body is checked only for JSON media types (`application/json`, `*/*+json`, `*/json`). Other types (XML, CSV, forms) are matched but not checked.
- OpenAPI 3.0 and Swagger 2.0 schemas are converted to JSON Schema 2020-12 first: `nullable` / `x-nullable` add `null` to `type` and `enum` (a nullable `$ref` becomes `anyOf: [ref, {type: null}]`); boolean `exclusiveMinimum/Maximum` become numbers; siblings of `$ref` are ignored; Swagger `type: file` is dropped.
- Every format validator is on: `date-time`, `date`, `time`, `email`, `hostname`, `ipv4`, `ipv6`, `uuid`, `uri`, `uri-reference`. Other formats (`int64`, `password`, ...) are not checked.
- `oneOf` / `anyOf` that fail report the branch the body was meant for: branches that fail only on their root `type` are dropped; then the branch the `discriminator` property agrees with; then the branch with strictly fewest findings. If none stands out, one `oneOf` / `anyOf` finding at the composition.
- An external or dangling `$ref` reached during validation gives an `unresolvedRef` finding at that place in the body.

Files: `spike5-user-3.1.yaml` and `spike5-user-3.0.yaml` are spike 5's 13 cases (`spikes/5-rust-core/fixtures/cases.json`) with findings added.

### Messages

`V` is a value as compact JSON text, cut to 60 characters (57 plus `...`). `N` and `M` are numbers.

| rule | message |
|---|---|
| `type` | `expected T, got A V` (T joined with ` or `; V only for scalars that are not null), e.g. `expected integer, got string "42"` |
| `required` | `missing required property "name"` |
| `additionalProperties` | `property "name" is not declared in the schema` |
| `enum` | `expected one of V1, V2, got V` |
| `const` | `expected V1, got V` |
| `format` | `expected a valid F, got V` |
| `pattern` | `expected a string matching P, got V` |
| `minimum` / `maximum` | `expected at least N, got V` / `expected at most N, got V` |
| `exclusiveMinimum` / `exclusiveMaximum` | `expected more than N, got V` / `expected less than N, got V` |
| `multipleOf` | `expected a multiple of N, got V` |
| `minLength` / `maxLength` | `expected at least N characters, got M` / `at most` (singular for 1) |
| `minItems` / `maxItems` | `expected at least N items, got M` / `at most` |
| `minProperties` / `maxProperties` | `expected at least N properties, got M` / `at most` |
| `uniqueItems` | `expected unique items, got duplicates` |
| `oneOf` / `anyOf` | `matches none of the N schemas in oneOf`, or `matches M of the N schemas in oneOf, expected exactly one` |
| `not` | `must not match the schema in not` |
| `false` | `no value is allowed here, got V` |
| `undeclaredStatus` | `status 422 is not declared (declared: 200, 404)` |
| `undeclaredContentType` | `content type text/html is not declared (declared: application/json)`, or `no Content-Type header (declared: ...)` |
| `invalidJSON` | `body is not valid JSON at line L, column C: reason` (C counts bytes) |
| `unresolvedRef` | `cannot check this value: the schema refers to "R", which is not available` |
| anything else | `does not satisfy RULE V1, got V` |
