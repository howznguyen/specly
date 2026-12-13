# Parse cases

One case per file.

```yaml
name: what this case shows
spec: specs/acme-3.1.yaml      # or inline (see ../README.md)
expect: { ... }                # subset of the parsed APISpec (see ../README.md, "Matching")
# or, for documents that must be refused:
expectError: notASpec          # unreadable | notASpec | unsupportedVersion
```

The `APISpec` shape (`Codable` output of `Sources/SpeclyOpenAPI/Model.swift`):

```yaml
format: openapi-3.1             # openapi-3.1 | openapi-3.0 | swagger-2.0 (3.2+ reads as openapi-3.1)
declaredVersion: 3.1.0          # as written
title: ...
version: ...                    # info.version, as text (YAML `1.10` reads as the number 1.1)
servers: [{url, description?, variables: [{name, defaultValue, enumValues?, description?}]}]
tags: [{name, description?}]
schemas: [{name, pointer}]      # components/schemas, or Swagger definitions
securitySchemes: [{key, type, scheme?, bearerFormat?, name?, location?, flows: [{type, authorizationUrl?, tokenUrl?, refreshUrl?, scopes: [names]}], openIdConnectUrl?, description?}]
security: [{schemes: [{key, scopes}]}]   # each entry is one alternative
issues: [{code, pointer, ref?, message}] # externalRef | unresolvedRef | refCycle | invalidValue
operations:                     # document order: paths, then methods in the order written
  - method: get                 # lowercase
    path: "/users/{id}"
    operationId, summary, description, tags, deprecated
    pointer: "#/paths/~1users~1{id}/get"
    security: [...]             # absent = inherit the top level
    parameters:                 # path-level + operation-level, operation wins by (name, in)
      - {name, location: path|query|header|cookie, required, description?, deprecated, pointer, schema?}
    requestBody: {required, description?, content: [{mediaType, schema?}]}
    responses: [{status, description?, content: [{mediaType, schema?}], headers: [names]}]
```

A `schema` (SchemaInfo) is `{pointer, ref?, types, format?, enumValues?}`: where the schema is written, the
target of its own top-level `$ref`, and the type, format and enum after following `$ref`s (3.0 `nullable`
adds `"null"` to `types`). Pointers are fragments (`#/a/b`) with `~0` / `~1` escaping and no percent-encoding.

Rules pinned here:

- Path parameters are always `required: true`.
- `$ref`s are followed for path items, parameters, request bodies, responses and security schemes, through
  chains and escaped or percent-encoded pointers. Every `$ref` in the document is checked once: external ones
  give `externalRef`, missing targets `unresolvedRef`, loops `refCycle`. The referring item is skipped; parsing goes on.
- Swagger 2.0: `schemes` x `host` + `basePath` give servers (no `schemes`: `https`; no `host`: `basePath` or `/`).
  A `body` parameter becomes `requestBody` with one entry per `consumes` type (default `application/json`).
  `formData` parameters become a request body of `multipart/form-data` (if any is a file or `consumes` says so)
  or `application/x-www-form-urlencoded`, with `schema: {pointer: null, types: [object]}`.
  A response `schema` is listed once per `produces` type. A non-body parameter is its own schema (`schema.pointer` = the parameter).
  `basic` becomes `{type: http, scheme: basic}`; OAuth flow names become 3.x names (`accessCode` -> `authorizationCode`, `application` -> `clientCredentials`).
- YAML uses the 1.2 core rules: only `true`/`false` are booleans, dates stay text, keys are always text.

`real-world-*.json` were generated once from the specs in `../specs/real-world/` by an independent reader
(Python), listing each operation's method, path, operationId and response keys and the schema names.
