// Written for Specly's fixtures: picks a spec per host, then starts the viewer.
window.onload = function () {
  const fallbackSpec = "https://petstore.swagger.io/v2/swagger.json";
  const perHost = `petstore3.swagger.io=https://petstore3.swagger.io/api/v3/openapi.json,petstore.swagger.io=https://petstore.swagger.io/v2/swagger.json`;
  const match = perHost.split(",").map(pair => pair.split("=")).find(([host]) => location.host.includes(host));
  window.ui = SwaggerUIBundle({
    url: match ? match[1] : fallbackSpec,
    dom_id: "#swagger-ui",
    validatorUrl: "https://validator.swagger.io/validator",
  });
};
