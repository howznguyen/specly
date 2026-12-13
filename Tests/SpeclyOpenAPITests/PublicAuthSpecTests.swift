import Foundation
import SpeclyCore
import SpeclyOpenAPI
import Testing

/// Unit tests verifying OpenAPI `security` inheritance and public/optional/required classification
/// (SPC-7: respect public endpoints and anonymous alternatives instead of forcing API-level auth).
@Suite("OpenAPI public and protected auth requirements")
struct PublicAuthSpecTests {
    // MARK: - Case A: NestJS style (empty top-level security, per-operation bearer)

    @Test("NestJS spec: empty global security leaves /health public and /api/auth/me required")
    func nestJSPerOperationSecurity() throws {
        let json = """
        {
          "openapi": "3.0.0",
          "info": { "title": "PaintYours API", "version": "1.0.0" },
          "components": {
            "securitySchemes": {
              "bearer": { "type": "http", "scheme": "bearer", "bearerFormat": "JWT" }
            }
          },
          "paths": {
            "/health": {
              "get": {
                "operationId": "HealthController_check",
                "responses": { "200": { "description": "OK" } }
              }
            },
            "/api/auth/me": {
              "get": {
                "operationId": "AuthController_me",
                "security": [{ "bearer": [] }],
                "responses": { "200": { "description": "Current user" } }
              }
            }
          }
        }
        """
        let parsed = try SpecParser.parse(Data(json.utf8))
        let spec = parsed.spec

        #expect(spec.security.isEmpty)

        let health = try #require(spec.operation(method: .get, path: "/health"))
        #expect(health.security == nil)
        #expect(spec.effectiveSecurity(for: health).isEmpty)
        #expect(spec.authRequirement(for: health) == .nonePublic)
        #expect(spec.requiresAuth(for: health) == false)

        let me = try #require(spec.operation(method: .get, path: "/api/auth/me"))
        #expect(me.security?.count == 1)
        #expect(spec.authRequirement(for: me) == .required)
        #expect(spec.requiresAuth(for: me) == true)
    }

    // MARK: - Case B: Global security + explicit empty array `security: []` public override

    @Test("Global security applies by default, while security: [] marks an operation public")
    func globalSecurityWithPublicOverride() throws {
        let json = """
        {
          "openapi": "3.1.0",
          "info": { "title": "Protected API", "version": "1.0.0" },
          "security": [{ "bearer": [] }],
          "components": {
            "securitySchemes": {
              "bearer": { "type": "http", "scheme": "bearer" }
            }
          },
          "paths": {
            "/health": {
              "get": {
                "operationId": "health",
                "security": [],
                "responses": { "200": { "description": "OK" } }
              }
            },
            "/users": {
              "get": {
                "operationId": "listUsers",
                "responses": { "200": { "description": "Users" } }
              }
            }
          }
        }
        """
        let parsed = try SpecParser.parse(Data(json.utf8))
        let spec = parsed.spec

        let health = try #require(spec.operation(method: .get, path: "/health"))
        #expect(health.security == [])
        #expect(spec.effectiveSecurity(for: health).isEmpty)
        #expect(spec.authRequirement(for: health) == .nonePublic)
        #expect(spec.requiresAuth(for: health) == false)

        let users = try #require(spec.operation(method: .get, path: "/users"))
        #expect(users.security == nil)
        #expect(spec.effectiveSecurity(for: users) == spec.security)
        #expect(spec.authRequirement(for: users) == .required)
        #expect(spec.requiresAuth(for: users) == true)
    }

    // MARK: - Case C: Anonymous alternative `{}`

    @Test("Operation-level anonymous alternative [ {}, { bearer: [] } ] is optional and does not require auth")
    func operationLevelOptionalAnonymous() throws {
        let json = """
        {
          "openapi": "3.0.3",
          "info": { "title": "Store API", "version": "1.0.0" },
          "security": [{ "bearer": [] }],
          "components": {
            "securitySchemes": {
              "bearer": { "type": "http", "scheme": "bearer" }
            }
          },
          "paths": {
            "/catalog": {
              "get": {
                "operationId": "getCatalog",
                "security": [{}, { "bearer": [] }],
                "responses": { "200": { "description": "Catalog" } }
              }
            },
            "/anonymous-only": {
              "get": {
                "operationId": "getPublicInfo",
                "security": [{}],
                "responses": { "200": { "description": "Info" } }
              }
            }
          }
        }
        """
        let parsed = try SpecParser.parse(Data(json.utf8))
        let spec = parsed.spec

        let catalog = try #require(spec.operation(method: .get, path: "/catalog"))
        #expect(spec.authRequirement(for: catalog) == .optionalAnonymous)
        #expect(spec.requiresAuth(for: catalog) == false)

        let anonOnly = try #require(spec.operation(method: .get, path: "/anonymous-only"))
        #expect(spec.authRequirement(for: anonOnly) == .optionalAnonymous)
        #expect(spec.requiresAuth(for: anonOnly) == false)
    }

    @Test("Top-level anonymous alternative is inherited unless overridden by a required operation")
    func topLevelOptionalAnonymousInheritedAndOverridden() throws {
        let json = """
        {
          "openapi": "3.0.3",
          "info": { "title": "Hybrid API", "version": "1.0.0" },
          "security": [{}, { "apiKey": [] }],
          "components": {
            "securitySchemes": {
              "apiKey": { "type": "apiKey", "name": "X-API-Key", "in": "header" }
            }
          },
          "paths": {
            "/posts": {
              "get": {
                "responses": { "200": { "description": "Posts" } }
              }
            },
            "/admin": {
              "get": {
                "security": [{ "apiKey": [] }],
                "responses": { "200": { "description": "Admin" } }
              }
            }
          }
        }
        """
        let parsed = try SpecParser.parse(Data(json.utf8))
        let spec = parsed.spec

        let posts = try #require(spec.operation(method: .get, path: "/posts"))
        #expect(spec.authRequirement(for: posts) == .optionalAnonymous)
        #expect(spec.requiresAuth(for: posts) == false)

        let admin = try #require(spec.operation(method: .get, path: "/admin"))
        #expect(spec.authRequirement(for: admin) == .required)
        #expect(spec.requiresAuth(for: admin) == true)
    }

    // MARK: - Swagger 2.0 and multi-scheme requirements

    @Test("Swagger 2.0 global security with operation-level [] override and multi-scheme requirement")
    func swagger20SecuritySemantics() throws {
        let json = """
        {
          "swagger": "2.0",
          "info": { "title": "Legacy API", "version": "1.0" },
          "securityDefinitions": {
            "basicAuth": { "type": "basic" },
            "apiKey": { "type": "apiKey", "name": "X-Key", "in": "header" }
          },
          "security": [{ "basicAuth": [] }],
          "paths": {
            "/ping": {
              "get": {
                "security": [],
                "responses": { "200": { "description": "pong" } }
              }
            },
            "/secure": {
              "post": {
                "security": [{ "basicAuth": [], "apiKey": [] }],
                "responses": { "200": { "description": "ok" } }
              }
            }
          }
        }
        """
        let parsed = try SpecParser.parse(Data(json.utf8))
        let spec = parsed.spec

        let ping = try #require(spec.operation(method: .get, path: "/ping"))
        #expect(spec.authRequirement(for: ping) == .nonePublic)
        #expect(spec.requiresAuth(for: ping) == false)

        let secure = try #require(spec.operation(method: .post, path: "/secure"))
        #expect(spec.authRequirement(for: secure) == .required)
        #expect(spec.requiresAuth(for: secure) == true)
    }

    @Test("AuthAdvisor OperationAuth.Access stays aligned with APISpec.authRequirement")
    func alignmentWithAuthAdvisor() throws {
        let json = """
        {
          "openapi": "3.0.3",
          "info": { "title": "Parity API", "version": "1.0.0" },
          "security": [{ "bearer": [] }],
          "components": {
            "securitySchemes": {
              "bearer": { "type": "http", "scheme": "bearer" }
            }
          },
          "paths": {
            "/public": { "get": { "security": [], "responses": { "200": { "description": "ok" } } } },
            "/optional": { "get": { "security": [{}, { "bearer": [] }], "responses": { "200": { "description": "ok" } } } },
            "/private": { "get": { "responses": { "200": { "description": "ok" } } } }
          }
        }
        """
        let parsed = try SpecParser.parse(Data(json.utf8))
        let suggestions = AuthAdvisor.suggestions(for: parsed)

        for op in parsed.spec.operations {
            let advised = try #require(suggestions.operation(method: op.method, path: op.path))
            let req = parsed.spec.authRequirement(for: op)
            switch advised.access {
            case .none:
                #expect(req == .nonePublic)
                #expect(parsed.spec.requiresAuth(for: op) == false)
            case .optional:
                #expect(req == .optionalAnonymous)
                #expect(parsed.spec.requiresAuth(for: op) == false)
            case .required:
                #expect(req == .required)
                #expect(parsed.spec.requiresAuth(for: op) == true)
            }
        }
    }
}
