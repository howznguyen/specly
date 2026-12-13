# Upload cases

Request body templates from a spec (what the Body tab prefills, with file slots for uploads) and checks of a body
against them. Swift runner: `Tests/SpeclyOpenAPITests/UploadFixtureTests.swift` (`UploadAdvisor`, `UploadChecker`).
Matching is the subset match of `fixtures/openapi/README.md` ("Matching"): extra actual keys are fine, `null` means
absent or null, arrays must have the same length.

`dev-auth-server-upload.yaml` uses `specs/dev-auth-server-3.1.json`, the spec `specly dev-auth-server` serves
(saved from a live run on port 18095). `files/` holds a few tiny files (a few bytes each). Checks only read file names, never file contents.

```yaml
name: what this file shows
spec: specs/real-world/x.json      # a path under fixtures/openapi/, or the spec inline
operations:
  - method: post
    path: /pet/{petId}/uploadImage
    templates: [...]               # every template, in choice order (below)
    body: {...}                    # the body built from the first template, in the on-disk Body shape
    checks:
      - name: what this check shows
        mediaType: image/jpeg      # optional: the template to check against (default: the first)
        body: {type: multipart, parts: [...]}   # a body in the on-disk Body shape
        expect: [...]              # findings, in order
```

## Templates (`BodyTemplate`)

One per media type of the request body. Order: the first JSON media type first, then the others as written (the
same choice the request editor makes today: JSON, else the first). The first is the default; the rest are the
alternatives. No request body, no templates.

Fields: `mediaType` (as written), `kind`, `required` (the request body's), `parts`, `additionalParts`,
`allowedContentTypes`, `example`.

`kind`, first match wins:
- `multipart`: a `multipart/*` media type. `form`: `application/x-www-form-urlencoded`.
- `json`: `application/json`, `*/*+json`, `*/json`. `example` is the example generator's request body example
  (`examples/README.md`), pretty printed.
- `file`: the schema says file (below), or the media type is `application/octet-stream`, `application/pdf`, `zip`,
  `gzip`, `x-gzip`, `x-tar`, `x-7z-compressed`, `x-bzip2`, `wasm`, `msword`, `vnd.ms-excel`, `vnd.ms-powerpoint`,
  `vnd.openxmlformats*`, or any `image/`, `audio/`, `video/`, `font/`, `model/` type (not `*+xml`).
  `allowedContentTypes`: the schema's `contentMediaType` (3.1, comma list) if any, else the media type itself.
  A list that names `application/octet-stream` or `*/*` means any bytes and becomes empty (any file).
- `text`: anything else; `example` is the generated example as text (strings as they are, else compact JSON).

**Parts** of `multipart` and `form`: for 3.x, the schema's properties in order, through `$ref` and `allOf` (parts
first, then the schema's own properties; a name is listed once), `readOnly` ones left out; `required` from the
`required` lists. `additionalParts` is `false` when the top schema says `additionalProperties: false`. For Swagger
2.0 (`formData` parameters, which the parser turns into a body without a schema): the path item's and the operation's
`formData` parameters in order (the operation's replace the path item's by name), `required` from each,
`additionalParts: true`.

Each part (`PartTemplate`): `name`, `kind` (`text` or `file`), `required`, `repeatable`, `value`, `contentType`,
`allowedContentTypes`, `transferEncoding`, `description`.
- An `array` schema (or one with `items`) is `repeatable`; the rest is read from its `items`.
- A **file** part: Swagger `type: file`, `format: binary` or `format: base64`, `contentMediaType` or `contentEncoding`
  (3.1), or a string (or untyped) schema whose `encoding.<name>.contentType` lists no text type (`text/*`, JSON,
  `*xml`). `allowedContentTypes`: `encoding.<name>.contentType` split on commas, else `contentMediaType`, else empty
  (any); a list naming `application/octet-stream` or `*/*` is empty too. `contentType`: the single allowed type when there is exactly one and it has no `*`, else null.
  `transferEncoding`: `base64` for `format: base64`, else `contentEncoding` lowercased, else null.
- A **text** part: `value` is the example generator's value for its schema as text (strings as they are, else
  compact JSON). `contentType`: a single concrete `encoding.<name>.contentType`, else `application/json` for an
  object, else null (`text/plain`).
- In a `form` template every part is `text` (a form has no files); a file field gets `value: ""`.

**Body** from a template (`BodyTemplate.body()`): `multipart` parts with text values and empty file slots
(`file: ""`, the upload contract's "no file chosen"), `form` fields, `file` with `path: ""` and the single concrete
allowed type (else null), `json` / `raw` with the example. Required parts are on; optional parts are there but off.
A repeatable part appears once.

## Checks (`UploadFinding`)

Only parts that are on count. Findings, in this order:

1. The body kind. No body: `wrongBodyType` "the spec requires <kind>, got no body" when the body is required, else
   nothing. Another kind: `wrongBodyType` "the spec expects <kind>, got <kind>" (JSON and text bodies fit each
   other). Kinds read: `a JSON body`, `a form body`, `a multipart body`, `a file`, `a text body`. `expected` is
   `[<template kind>]`, `actual` the body kind (`json`, `form`, `multipart`, `file`, `text`, `none`).
2. Each template part in order, then each matching body part in order:
   - none: `missingPart` "missing required part `<name>`" when required (`field` instead of `part` for forms).
   - a file for a text part: `fileInTextPart` "part `<name>` expects text, got a file".
   - text for a file part: `textInFilePart` "part `<name>` expects a file, got text".
   - an empty file slot: `missingFile` "choose a file for required part `<name>`" when required, else nothing.
   - a file whose type is not allowed: `contentTypeNotAllowed` "`<file>` is <type>, the spec accepts <a>, <b> or <c>"
     with `expected` the allowed list and `actual` the type. The type is the part's own `contentType` (parameters
     dropped), else guessed from the real file path as the transport does (`ContentTypes.guess(path:)`: the
     extension, case-insensitive; the announced `filename` does not change it); an unknown extension
     (`application/octet-stream`) with no declared type is not checked. `<file>` is the path's last component.
     `image/*` and `*/*` cover their types.
3. With `additionalParts: false`, each body part the template does not name, once per name in body order:
   `unknownPart` "part `<name>` is not in the spec".

A `file` body: `missingFile` "choose a file to send" for an empty path, else the content type check (from the body's
`contentType`, else the path). `json` and `text` templates check only the body kind.
