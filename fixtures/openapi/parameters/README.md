# Parameter cases

Checks of path, query, header and cookie values against the spec, and the values the spec suggests. Swift runner:
`Tests/SpeclyOpenAPITests/ParameterFixtureTests.swift` (`ParameterChecker`). Matching is the subset match of
`fixtures/openapi/README.md` ("Matching").

```yaml
name: what this file shows
spec: specs/real-world/x.json     # a path under fixtures/openapi/, or the spec inline
cases:
  - name: what this case shows
    parameter: {method: get, path: "/orders/{orderId}", name: orderId, in: path}
    value: "42"                   # the editor text after variable resolution; null = not given; a YAML number is its text
    expect: [...]                 # findings, in order
suggestions:
  - parameter: {...}
    expect: {enumValues: [...], defaultValue: ..., examples: [...]}
```

## Checks (`ParameterFinding`: `code`, `item`, `expected`, `actual`, `message`)

- **Not given** (null or empty): `required` "a value is required" when the parameter is required (path parameters
  always are), else nothing. Nothing else is checked.
- **Schema**: the parameter's `schema` (Swagger 2.0: the parameter itself), through `$ref`, with `allOf` parts merged
  (later keywords win). A parameter with `content` and no schema is not checked.
- **Arrays**: the value is split into items the way the request serializer splits it (`style`, `explode`, Swagger
  `collectionFormat`; see below), then `minItems`, `maxItems`, `uniqueItems` on the list, then each item against
  `items`; item findings have `item` (0-based) and a message starting `item <n>: ` (1-based).
- **Objects** (`type: object`, `deepObject`) are not checked.
- **One value**, in this order:
  - `anyOf` / `oneOf`: no findings when any branch fits, else the first branch's findings.
  - `type`: the value is read as the first listed type it fits (`null` ignored): `integer` `-?(0|[1-9][0-9]*)`,
    `number` the JSON number grammar, `boolean` `true` / `false`, `string` anything. None fits:
    `type` "expected an integer|a number|true or false|text, got "<value>"", and nothing more.
  - `enum`: by value (`5` fits `5.0`) or as text: "expected one of a, b, c, got "<value>"", and nothing more.
  - numbers: `minimum` / `maximum` ("expected at least|at most N, got V"), 3.0 / 2.0 boolean `exclusiveMinimum` /
    `exclusiveMaximum` next to them and 3.1 numeric ones ("expected more than|less than N, got V"), `multipleOf`
    ("expected a multiple of N, got V").
  - strings: `minLength` / `maxLength` in code points ("expected at least|at most N characters, got L"), `pattern`
    ("expected text matching P, got "<value>"").
  - `format`: `int32` and `int64` ranges, `date` (a real calendar date), `date-time` and `time` (RFC 3339, an offset
    or `Z` required), `uuid`, `email` / `idn-email` (text@text), `ipv4`, `uri` / `url` (absolute): "expected a date
    (YYYY-MM-DD), got "<value>"" and so on. Other formats are not checked.

Values in messages are quoted and cut to 60 characters.

**Splitting** (TEMP: `ParameterStyleStandIn.swift` until worker-0's `ParameterSerializer.items(fromEditorText:style:explode:)`
is merged; the checker then calls it, so both always agree): `form` and `simple` (and exploded values, which the
editor shows the same way) split on `,`, `spaceDelimited` on a space, `pipeDelimited` on `|`, Swagger `tsv` on a tab.
Defaults: `form` for query and cookie, `simple` for path and header; Swagger `collectionFormat` `csv`.

## Suggestions (`ParameterSuggestions`)

- `enumValues`: the schema's `enum` (for an array, its `items`' `enum`), as text.
- `defaultValue`: the schema's `default`, else the parameter's (Swagger 2.0), as text; null when none.
- `examples`: the parameter's `example`, its `examples` values (through `$ref`) in order, Swagger `x-example`, the
  schema's `example`, the schema's `examples` (3.1); as text, duplicates dropped.

Text: strings as they are, arrays as a comma list, other values as compact JSON.
