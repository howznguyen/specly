// Written for Specly's discovery cases: the shape of a NestJS swagger-ui-init.js, which carries the spec inline
// as `swaggerDoc` (pretty-printed JSON) inside `let options = {...}` (note the trailing comma) and names no URL.
window.onload = function() {
  let url = window.location.search.match(/url=([^&]+)/);
  if (url && url.length > 1) {
    url = decodeURIComponent(url[1]);
  } else {
    url = window.location.origin;
  }
  let options = {
  "swaggerDoc": {
    "openapi": "3.0.0",
    "paths": {
      "/artworks/{id}": {
        "get": {
          "operationId": "ArtworksController_findOne",
          "parameters": [{"name": "id", "required": true, "in": "path", "schema": {"type": "string"}}],
          "responses": {"200": {"description": "One artwork, see {id} and \"quotes\" in text"}}
        }
      }
    },
    "info": {"title": "Gallery API", "description": "Braces in text: { [ } ]", "version": "1.0", "contact": {}},
    "tags": [],
    "servers": [],
    "components": {"securitySchemes": {"bearer": {"scheme": "bearer", "bearerFormat": "JWT", "type": "http"}}}
  },
  "customOptions": {}
};
  url = options.swaggerUrl || url
  let urls = options.swaggerUrls
  let customOptions = options.customOptions
  let spec1 = options.swaggerDoc
  let swaggerOptions = {
    spec: spec1,
    url: url,
    urls: urls,
    dom_id: '#swagger-ui',
    layout: "StandaloneLayout"
  }
  let ui = SwaggerUIBundle(swaggerOptions)
  window.ui = ui
}
