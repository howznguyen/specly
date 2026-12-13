# Capture fixtures

What a request's `captures:` do with a response: take values (`Captures.apply`), then store them
(`CaptureStore.store`). Swift runner: `Tests/SpeclyCoreTests/CaptureFixtureTests.swift`. The YAML form of a rule,
and its invalid cases, are in `fixtures/collection/` (`read/captures/`, `invalid/capture-*`). How run values rank
against other variables is in `fixtures/collection/resolve-request/captures-precedence-*.yaml`.

A rule, as in YAML and in model JSON:

```yaml
- name: petId            # the variable
  body: $.id             # exactly one source: body (JSONPath), header (name), status (true), cookie (name)
  scope: environment     # run (default), environment, identity
  secret: true           # default false
  enabled: false         # default true
  when: always           # success (default, 2xx only) or always
```

## `apply.yaml`

```yaml
cases:
  - name: what the case shows
    response: {status: 201, headers: [{name, value}], bodyText: "..."}   # headers and bodyText optional
    rules: [<rule>, ...]
    expect:
      values: [{name, value, scope, secret}]               # in rule order, only rules that took a value
      outcomes: [{name, kind, value?, count?, message?, status?}]   # one per rule
```

Each key under `expect` must equal the result exactly. The runner also checks that the rules survive a JSON
round trip.

Rules:

- A rule that is off is `disabled`. With `when: success`, a status outside 200 to 299 is `skipped` with `status`,
  so an error response never overwrites a good value. Then the source is read:
  - `status`: the code as text.
  - `header`: by name, ignoring case.
  - `cookie`: the `Set-Cookie` headers (any case), the part before the first `;`, split at the first `=`, the name
    trimmed and compared exactly, the value trimmed.
  - `body`: the body parsed as JSON once. An empty body or one that is not JSON is `notJSON`. A JSONPath that does
    not parse is `invalidPath` with the parser's `message`.
- No match is `notFound`; one is `set`; more than one is `multipleMatches`, taking the first (in header order, or
  JSONPath result order) with `count`.
- Values are text: strings as they are; a number with no fractional part as an integer (`12`, and `1.0` gives
  `1`), any other number in its shortest form (`1.5`); `true` / `false`;
  `null` as `null`, objects and arrays as compact JSON with keys in document order.
- Nothing throws; every rule gets an outcome.

## `store.yaml`

```yaml
collectionID: c1             # the collection part of secret keys
cases:
  - name: what the case shows
    environment: {name, variables: [{name, value?, secret}], identities: [{name, variables}]}   # or null: none active
    identity: alice          # the active identity (optional)
    run: {name: {value, secret}}               # run values before (optional)
    secretStore: readOnly | [{key: {collection, environment, name}, value}]   # store before; readOnly = writes fail
    values: [{name, value, scope, secret}]     # what apply took
    expect:
      stored: [{name, kind, scope, secret, environmentChanged, message?}]   # one per value
      run: {name: {value, secret}}             # run values after
      secretNames: [name]                      # run names to mask, sorted
      environment: {...}                       # the environment model after (null when none)
      secrets: [{key, value}]                  # store contents after for the keys the values could use, sorted by key
```

Rules:

- `run`: kept in memory (`RunVariables`), secrets too (masked through `secretNames`). Never written to a file or
  to the secret store.
- `environment`: a plain value sets the variable in the environment model with `literal: true`, appending it when
  new (the app saves the file). `literal` means `{{...}}` in the value is never expanded, so a response cannot make
  a later request expand another variable or a secret. An existing plain variable becomes literal.
  `environmentChanged` is false only when the same literal value was already there.
- `identity`: the same, inside the active identity's variables.
- Secrets: a secret capture, or a capture into a variable that is already secret, goes to the secret store under the
  key a secret variable uses: `(collection, environment, name)`, or `@identity.<identity>.<name>` for an identity.
  The variable becomes `secret: true` with no value, so the value never reaches a file.
- No active environment (or no active, or unknown, identity): the value is stored in run and `kind` is
  `fellBackToRun`.
- A value stored in the environment or identity removes a run value of the same name, so the latest capture is the
  one used (run values rank first).
- A secret store that cannot be written: `kind: secretStoreFailed` with `message`, and nothing changes for that
  value (no plain copy anywhere).
