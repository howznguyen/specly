// Written for Specly's discovery cases: a NestJS swagger-ui-init.js set up with a swaggerUrl instead of an inline
// spec, so the script names no spec (`spec: spec1` is a variable, not a spec).
window.onload = function() {
  let url = window.location.origin;
  let options = {
  "customOptions": {}
};
  url = options.swaggerUrl || url
  let spec1 = options.swaggerDoc
  let ui = SwaggerUIBundle({ spec: spec1, url: url, dom_id: '#swagger-ui' })
  window.ui = ui
}
