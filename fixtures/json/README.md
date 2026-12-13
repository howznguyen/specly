# JSON cases

JSONPath queries, formatting and parse error positions for `SpeclyCore/JSON`. Swift runners:
`Tests/SpeclyCoreTests/JSONFixtureTests.swift` (and `JSONBudgetTests.swift` for the 5 MB budget, which generates its
body at test time).

## `query-*.yaml` (`JSONQuery`)

```yaml
name: what this file shows
document: {...}            # the document for every case (a case may give its own `document`)
cases:
  - name: what this case shows
    query: $..book[?@.price < 10]
    expect:                # every match in order (same length); each item a subset of {path, pointer, value}
      - {path: "$['store']['book'][0]", pointer: /store/book/0, value: {...}}
    # or, for a query that does not parse:
    error: {code: badIndex, offset: 2}
```

The queries follow RFC 9535; the cases are written for this repo from the RFC's described behaviour, using the
documents of its examples.

**Syntax.** `$`, then segments (blanks are allowed before a segment and inside brackets, not after `.`):
- `.name` (first character a letter, `_` or non-ASCII; then also digits), `.*`, `[...]`;
- `..name`, `..*`, `..[...]` (descendants);
- inside brackets, comma-separated selectors: `'name'` or `"name"` (escapes `\b \f \n \r \t \/ \\ \uXXXX` with
  surrogate pairs, plus the own quote), `*`, an index (`-1`; no leading zeros, no `-0`, within ±(2^53 - 1)), a slice
  `start:end:step` (each part optional), a filter `?expr`.
- Filters: `||`, `&&`, `!`, parentheses; comparisons `== != < <= > >=` between literals (strings, numbers, `true`,
  `false`, `null`) and singular queries (`@` or `$` followed by names and indexes only); a query on its own is an
  existence test (any query). Function extensions (`length()` ...) are not supported.

**Results**, in order: selectors in one bracket left to right (duplicates kept); a name gives the member, an index
the item (negative from the end), `*` every member value or item in document order, a slice the RFC 9535 slice
(`step` 0 gives nothing, a negative step walks back); a filter keeps the children for which the expression is true,
with `@` the child. `..` applies its selectors to the node and then every descendant, visited in document order
(node first, then each child's subtree). Anything that does not apply (an index on an object, a name on an array) gives
nothing.

**Comparisons**: an empty singular query is Nothing; Nothing equals only Nothing. Numbers equal by value (`1 == 1.0`),
strings, booleans and null by value, arrays and objects deeply. `<` holds only between two numbers or two strings
(by Unicode code points); `<=` is `<` or `==`; `>` and `>=` the other way round.

**Paths**: `path` is the normalized path (`$['a'][0]`; in names `'` and `\` are escaped, `\b \f \n \r \t`, other
control characters `\u00xx`). `pointer` is RFC 6901 (`/a/0`, `~` as `~0`, `/` as `~1`, `""` for the root).

**Errors** (`JSONQueryError`): `code` and `offset` (characters from 0) of the first problem:

| Code | When |
|---|---|
| `emptyQuery` | no text |
| `unexpectedCharacter` | a character that cannot be there (also a missing `$` at offset 0, and trailing text: the offset is where the unread part starts) |
| `unexpectedEnd` | the text ends where something is required (`$.`) |
| `unclosedBracket` | a `[` (offset of the `[`) or `(` with no closer before the end |
| `unclosedString` | a quoted name or literal with no closing quote (offset of the quote) |
| `badEscape` | an unknown escape, or a bad `\u` escape or surrogate |
| `badIndex` | leading zero, `-0`, or out of range |
| `badSlice` | other text in a slice |
| `badFilter` | a literal used as a test, a non-singular query in a comparison, an unknown word |
| `unsupportedFunction` | `name(` in a filter |

## `format.yaml` (`JSONText`)

`cases: [{name, input, format, minify, valid, indent?, bom?}]`: `format` is `JSONText.format(input, indent:)` (indent
2 by default), `minify` is `JSONText.minify(input)`, `valid` is `JSONText.isValidJSON(input)`, `bom: true` puts a UTF-8
byte order mark before `input`. The runner also checks that both are idempotent and that each gives the same text
from the other's output.

Formatting works on tokens, not values: strings (from `"` to the closing unescaped `"`, or the end), `{ } [ ] , :`,
templates (`{{`, text with no `{ } "` or line break, `}}`, plus any value text that touches them, as one value) and
any other run of non-blank characters as one value (numbers, `true`, ...), copied exactly. Pretty: after `{` or `[`
a line break and one more level; before `}` or `]` a line break and one level less (never below 0); after `,` a line
break; `": "` after a key; `{}` and `[]` for empty containers; no trailing newline. Minified: no whitespace. In both,
two touching values (or a closer and an opener) get one space between them. A leading BOM is dropped.

## `errors.yaml` (`DocumentReadError`)

`cases: [{name, kind, text, bom?, expect}]` with `kind` `json` (`JSONNode.parseJSON`), `yaml` (`parseYAML`) or
`document` (`parseDocument`), and `expect` a subset of `{line, column, offset, message}`: `line` 1-based, `column`
1-based in characters (grapheme clusters), `offset` in UTF-8 bytes from 0 (a BOM counts in the offset, not in the
column). Lines end at `\n`. JSON messages are `Invalid JSON at line L, column C: <what>`. YAML positions come from
libYAML (which counts columns in Unicode scalars) and are converted to characters.
