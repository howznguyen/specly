# Secret store fixtures

Cases for `EnvironmentSecretStore`, the read-only secret store CI uses (the Mac app uses the Keychain). Swift runner:
`Tests/SpeclyCoreTests/SecretsFixtureTests.swift`.

## Rules

- Collection and environment are ignored: one CI job runs one collection and environment.
- A plain secret name (a variable marked `secret`) is read from the environment variable `prefix + name`, unchanged.
- Reserved names (starting with `@`, see `fixtures/auth/README.md`) cannot be environment variable names, so they map:
  - `@identity.<id>.<var>` reads `SPECLY_IDENTITY_<ID>__<VAR>`, without the prefix. `<ID>` and `<VAR>` are
    upper-cased and every character other than `A-Z` and `0-9` becomes `_`. The identity ends at the first dot
    (identity names have none); the variable name may contain dots. Two underscores separate them, so `a_b`+`c`
    and `a`+`b_c` differ. Names that differ only in replaced characters (`api-key`, `api_key`, `api.key`) share
    one environment variable.
  - Cached token state (`@identity.<id>.auth.<flowKey>` with a 16 hex digit flow key, and `@auth.<...>`) and any
    other `@` name are never read: CI logs in afresh each run. Writes throw `readOnly`, so tokens stay in memory.

## Case schema (`environment-names.yaml`)

```yaml
names:
  - {name: <secret name>, prefix: <text, default "">, env: <environment variable name or null>, note: <text>}
store:
  prefix: <text>
  environment: {<variable>: <value>}
  reads:
    - {key: {collection, environment, name}, value: <value or null>}
```
