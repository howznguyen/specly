# Rebase cases

A saved request moved onto a changed spec ("Update requests"). The runner generates what the old spec makes for
the operation (the base), what the new spec makes (theirs), and merges the saved request (yours) three ways with
`RequestRebaser`. It then rebases the result onto the new spec a second time and checks that nothing changes.

```yaml
name: what the file shows
before: specs/acme-3.1.yaml   # or inline (see ../README.md, "Spec references")
after: specs/acme-3.1.yaml
cases:
  - name: what this case shows
    operation: {method: get, path: "/users/{id}"}   # in the before spec; found in the after spec through the diff
    saved: generated            # the base as is, or a full request:
    # saved:
    #   method: get
    #   path: "/users/{id}"
    #   params:                  # table order
    #     - {name: id, location: path, value: "42", enabled: true, fromSpec: true}
    #   body: {type: json, content: "{}"}   # a collection body (none, json, raw, form, multipart, file)
    expect:                      # subset match (../README.md, "Matching")
      base: {...}                # optional: what the old spec generates
      new: {...}                 # optional: what the new spec generates
      request: {method, path, params, body}
      changes: [{kind, name?, location?, before?, after?}]
      conflicts: [{kind, name?, location?, yours?, spec?, specBody?}]
      isClean: true              # no conflicts
```

In `saved`, a param's `value` defaults to `""`, `enabled` to `true` and `fromSpec` to `true`.

## What is generated

Parameters in path, query, header, cookie order (spec order inside each), on when required or in the path. A value
comes only from the spec: `example`, `examples`, `x-example`, `default`, `const`, `enum` (first), in that order;
booleans and numbers without one get the example generator's value; arrays are comma lists, objects compact JSON.
The body is the first upload template's body (the first JSON media type, else the first one).

## Rules

| Situation | Result | Reported |
|---|---|---|
| Value still equal to the base | the new spec's value | `valueUpdated` (when it differs) |
| Value edited, spec value unchanged | yours | nothing |
| Value edited, spec value changed too | yours | conflict `valueBothChanged` (`yours`, `spec`) |
| On/off still equal to the base | the new spec's | `enabledUpdated` (when it differs) |
| On/off edited | yours, except a parameter that became required is turned on | `enabledUpdated` when turned on |
| Parameter new in the spec | added after the last row of its location | `parameterAdded` |
| Spec row the user deleted | stays deleted, unless it became required | `parameterAdded` when re-added |
| Parameter renamed, the diff names it (path parameters) | the row moves to the new name with its value, then the rules above | `parameterMoved` (`before` old name, `after` new name) |
| Parameter gone from the spec | kept as a user row (`fromSpec: false`) | conflict `parameterRemoved` |
| Gone, and exactly one parameter of that location removed and one added | kept as a user row; the new one is added | conflict `parameterRenamed` (`spec` = the probable new name) |
| User row (`fromSpec: false`) | kept as is | nothing |
| Spec row the old spec did not make | kept as a user row | nothing |
| Body still equal to the base (JSON compared by value) | the new spec's body | `bodyUpdated` (`before` / `after` = body type) |
| Body edited, template changed | yours | conflict `bodyEdited` (`specBody` = new template) |
| Body edited, the spec has no body now | yours | conflict `bodyRemoved` |
| Method, path template | the new spec's | `methodChanged`, `pathChanged` (first in `changes`) |

Rows match by location, name and occurrence: the n-th spec row of a name in the saved request is the n-th row of
that name the old spec made. Names may repeat in the tables (since round 6).

Order of `changes`: path, method, then per saved row (moved, value, on/off), then added parameters in the new
spec's order, then the body. `conflicts` follow saved row order, then the body.
