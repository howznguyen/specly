# Diff cases

```yaml
name: what this case shows
before: specs/acme-3.1.yaml      # or inline
after: specs/acme-3.1-next.yaml  # or inline
expect:                          # subset of the SpecDiff (see ../README.md, "Matching")
  added: [{method, path, operationId?, summary?}]     # in the new spec's order
  removed: [{method, path, operationId?, summary?}]   # in the old spec's order
  changed:                                            # in the new spec's order
    - method: get
      path: "/users/{userId}"        # new template
      previousPath: "/users/{id}"    # only when the template text changed
      operationId: getUser
      changes: [ ... ]
```

A change: `{kind, area, name?, location?, status?, mediaType?, pointer?, keyword?, before?, after?}`.

| kind | area | fields | before / after |
|---|---|---|---|
| `operationIdChanged`, `deprecatedChanged` | operation | | old / new value |
| `parameterAdded`, `parameterRemoved` | parameter | name, location | `required` of the parameter (after / before) |
| `parameterRenamed` | parameter | name (new), location | old name / new name |
| `parameterRequiredChanged` | parameter | name, location | booleans |
| `requestBodyAdded`, `requestBodyRemoved` | requestBody | | list of media types |
| `requestBodyRequiredChanged` | requestBody | | booleans |
| `mediaTypeAdded`, `mediaTypeRemoved` | requestBody / response | mediaType, status | |
| `responseAdded`, `responseRemoved` | response | status | |
| `typeChanged` | any with a schema | pointer | type, or sorted list of types; absent if none |
| `formatChanged`, `enumChanged` | | pointer | keyword values |
| `constraintChanged` | | pointer, keyword | keyword values (`const`, `pattern`, `minimum`, `maximum`, `exclusiveMinimum`, `exclusiveMaximum`, `multipleOf`, `minLength`, `maxLength`, `minItems`, `maxItems`, `uniqueItems`, `minProperties`, `maxProperties`) |
| `propertyAdded`, `propertyRemoved` | | pointer (`/properties/name`) | the property's type, or its `$ref` |
| `requiredAdded`, `requiredRemoved` | | pointer of the property | booleans |
| `additionalPropertiesChanged` | | pointer (`.../additionalProperties`) | boolean or type; absent if not set |
| `compositionChanged` | | pointer (`.../oneOf`), keyword | number of branches |

Schema changes carry the area's fields (parameter name and location, or status and media type) and a
`pointer` inside that schema (`""` for its root).

Order of changes in an operation: operation fields; parameters in the new order (each with its schema changes),
then removed parameters; request body; responses in the new order, then removed responses. Inside a schema:
type, format, enum, constraints (in the table's order), properties (old order, then new ones) with their
required changes, `items`, `additionalProperties`, then `allOf`, `oneOf`, `anyOf`.

Matching rules:

- Operations match by method + path template with parameter names ignored (`/users/{id}` = `/users/{userId}`).
  A renamed path parameter is matched by position and reported as `parameterRenamed`, and the operation gets
  `previousPath`. If two paths in one version have the same shape (`/items/{id}`, `/items/{slug}`), those
  paths match only by exact text.
- Parameters match by location + name (after path renames). Moving a parameter to another location is a remove plus an add.
- Media types match ignoring parameters and case; responses by status key.
- Schemas are compared after following `$ref`s and after converting 3.0 / 2.0 schemas to 2020-12, so a 3.0 to 3.1 or
  2.0 to 3.0 move with the same meaning is no change. `enum` compares as a set. A `$ref` pair already being
  compared is not compared again (recursive schemas end), and comparison stops 24 levels deep.
- Not compared: servers, security, descriptions, summaries, tags, examples, headers.
