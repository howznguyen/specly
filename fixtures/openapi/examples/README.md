# Example body cases

```yaml
spec: specs/acme-3.1.yaml       # or inline
cases:
  - name: what this case shows
    schema: "#/components/schemas/User"   # an example for this schema ...
    purpose: request                      # request (default) | response
    # ... or the request body example for an operation:
    # operation: {method: post, path: /users}
    # mediaType: text/plain               # optional; default: first JSON media type, else the first
    expect: {"email": "user@example.com"} # EXACT, including key order. null = no example
```

Rules, first match wins (the same as `ExampleGenerator`'s doc comment):

1. For an operation: the media type's `example`, else the value of its first `examples` entry; else the schema.
2. The schema's `example`, else the first of `examples` (3.1), else `default`, else `const`, else the first non-null `enum` value.
3. `allOf`: the object examples of all parts merged in order (later parts add or replace keys), plus properties next to `allOf`.
   `oneOf` / `anyOf`: the first branch that is not `{type: null}`.
4. By type (the first non-null of a type list; with no `type`, `properties` or `additionalProperties` means object, `items` means array; nothing means `null`):
   - object: every property in schema order. A request leaves out `readOnly` properties, a response leaves out `writeOnly` ones.
   - array: the item example repeated `minItems` times (at least 1, at most 16).
   - string: by format: `date-time` `2026-01-01T00:00:00Z`, `date` `2026-01-01`, `time` `00:00:00Z`, `email` / `idn-email` `user@example.com`,
     `uri` / `url` / `iri` `https://example.com`, `uri-reference` `/example`, `hostname` `example.com`, `ipv4` `192.0.2.1`,
     `ipv6` `2001:db8::1`, `uuid` `00000000-0000-4000-8000-000000000000`, `byte` `U3BlY2x5`, `binary` empty, `password` `password`,
     `duration` `P1D`; otherwise `string`. Then padded with `x` up to `minLength` or cut to `maxLength`.
   - integer / number: `minimum`; else `exclusiveMinimum` + 1; else `maximum` if below zero; else `exclusiveMaximum` - 1 if at most zero; else `0`.
   - boolean: `true`. null: `null`.
5. 3.0 / 2.0 schemas are converted to 2020-12 first (so `nullable` and boolean `exclusiveMinimum` work as above).
6. A `$ref` loop stops: a looping property is left out, a looping array item gives `[]`, a looping root gives `null`.
   Nesting stops at 16 levels the same way.
