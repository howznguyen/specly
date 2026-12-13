# Docs viewer pages

Small HTML and script files written for Specly's discovery cases. They imitate only the shape the viewers'
pages have (where the spec URL is written); no viewer code is copied.

| File | Shape |
|---|---|
| `swagger-ui-index.html` + `swagger-initializer-petstore.js` | A Swagger UI install whose initializer picks a spec per host (like petstore.swagger.io) |
| `swagger-ui-inline-urls.html` | Swagger UI started inline with a `urls` list |
| `springdoc-index.html` + `springdoc-initializer.js` | springdoc: the initializer names a `configUrl` |
| `redoc.html` | `<redoc spec-url>` |
| `scalar.html` | `<script id="api-reference" data-url>` |
| `rapidoc.html` | `<rapi-doc spec-url>` |
| `plain-landing.html` | Ordinary HTML that is not a docs page |
| `team-api-reference.html` + `team-api-init.js` | A project's Swagger UI page whose own `init.js` (not `swagger-initializer.js`) sets `url`, next to a bundle, a minified vendor file and a cross-origin script |
| `many-scripts.html` | A Swagger UI page loading seven same-origin scripts (only five are read) |
| `nestjs-swagger-ui.html` + `nestjs-swagger-ui-init.js` | A NestJS docs page at `/docs` whose `./docs/swagger-ui-init.js` holds the spec inline as `swaggerDoc` (no URL anywhere) |
| `nestjs-swagger-ui-init-no-spec.js` | The same init script set up without an inline spec (`spec: spec1` is only a variable) |
| `swagger-ui-inline-spec.html` | Swagger UI started inline with `spec: {...}` |
