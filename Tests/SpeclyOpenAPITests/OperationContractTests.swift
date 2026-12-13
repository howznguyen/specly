import Foundation
import SpeclyCore
import SpeclyOpenAPI
import Testing

/// Unit tests for ``OperationContract`` and ``OperationContractExtractor`` (SPC-8).
@Suite("OpenAPI operation contract extraction")
struct OperationContractTests {
    @Test("Resolves nested $ref, sibling reuse of shared $ref, and generates request/response examples")
    func resolvesNestedAndSiblingRefs() throws {
        let json = """
        {
          "openapi": "3.0.3",
          "info": { "title": "Commerce API", "version": "1.0.0" },
          "components": {
            "schemas": {
              "Address": {
                "type": "object",
                "required": ["city"],
                "properties": {
                  "city": { "type": "string", "description": "City name" },
                  "zip": { "type": "string" }
                }
              },
              "CreateOrderDto": {
                "type": "object",
                "required": ["shippingAddress", "items"],
                "properties": {
                  "shippingAddress": { "$ref": "#/components/schemas/Address" },
                  "billingAddress": { "$ref": "#/components/schemas/Address" },
                  "items": {
                    "type": "array",
                    "items": {
                      "type": "object",
                      "required": ["sku", "qty"],
                      "properties": {
                        "sku": { "type": "string" },
                        "qty": { "type": "integer", "minimum": 1 }
                      }
                    }
                  }
                }
              }
            }
          },
          "paths": {
            "/orders": {
              "post": {
                "operationId": "createOrder",
                "summary": "Create an order",
                "description": "Places a new customer order.",
                "requestBody": {
                  "required": true,
                  "content": {
                    "application/json": {
                      "schema": { "$ref": "#/components/schemas/CreateOrderDto" }
                    }
                  }
                },
                "responses": {
                  "201": {
                    "description": "Created order",
                    "content": {
                      "application/json": {
                        "schema": { "$ref": "#/components/schemas/CreateOrderDto" }
                      }
                    }
                  }
                }
              }
            }
          }
        }
        """

        let parsed = try SpecParser.parse(Data(json.utf8))
        let op = try #require(parsed.spec.operation(method: .post, path: "/orders"))
        let contract = OperationContract.extract(from: parsed, operation: op)

        #expect(contract.summary == "Create an order")
        #expect(contract.description == "Places a new customer order.")

        let body = try #require(contract.requestBody)
        #expect(body.required == true)
        let media = try #require(body.mediaTypes.first)
        #expect(media.mediaType == "application/json")
        #expect(media.schemaTitle == "CreateOrderDto")
        #expect(media.fields.map(\.name) == ["shippingAddress", "billingAddress", "items"])

        // Sibling properties referencing the same Address schema must BOTH expand cleanly.
        let shipping = try #require(media.fields.first { $0.name == "shippingAddress" })
        #expect(shipping.required == true)
        #expect(shipping.typeLabel == "Address")
        #expect(shipping.isCycle == false)
        #expect(shipping.children.map(\.name) == ["city", "zip"])
        #expect(shipping.children.first?.required == true)

        let billing = try #require(media.fields.first { $0.name == "billingAddress" })
        #expect(billing.required == false)
        #expect(billing.typeLabel == "Address")
        #expect(billing.isCycle == false)
        #expect(billing.children.map(\.name) == ["city", "zip"])

        let items = try #require(media.fields.first { $0.name == "items" })
        #expect(items.typeLabel == "[object]")
        #expect(items.children.map(\.name) == ["sku", "qty"])

        let exampleText = try #require(media.exampleJSON)
        let exampleNode = try JSONNode.parseJSON(exampleText)
        #expect(exampleNode["shippingAddress"]?["city"]?.stringValue == "string")
        #expect(exampleNode["items"]?.arrayValue?.first?["qty"]?.intValue == 1)
    }

    @Test("Stops infinite $ref cycles on self-recursive and mutually recursive schemas")
    func preventsRefCycles() throws {
        let json = """
        {
          "openapi": "3.0.3",
          "info": { "title": "Tree API", "version": "1.0.0" },
          "components": {
            "schemas": {
              "Node": {
                "type": "object",
                "required": ["id"],
                "properties": {
                  "id": { "type": "string" },
                  "parent": { "$ref": "#/components/schemas/Node" },
                  "children": {
                    "type": "array",
                    "items": { "$ref": "#/components/schemas/Node" }
                  }
                }
              },
              "Alpha": {
                "type": "object",
                "properties": {
                  "name": { "type": "string" },
                  "beta": { "$ref": "#/components/schemas/Beta" }
                }
              },
              "Beta": {
                "type": "object",
                "properties": {
                  "count": { "type": "integer" },
                  "alpha": { "$ref": "#/components/schemas/Alpha" }
                }
              }
            }
          },
          "paths": {
            "/tree": {
              "get": {
                "responses": {
                  "200": {
                    "description": "Tree root",
                    "content": {
                      "application/json": {
                        "schema": { "$ref": "#/components/schemas/Node" }
                      }
                    }
                  }
                }
              }
            },
            "/mutual": {
              "get": {
                "responses": {
                  "200": {
                    "description": "Mutual cycle",
                    "content": {
                      "application/json": {
                        "schema": { "$ref": "#/components/schemas/Alpha" }
                      }
                    }
                  }
                }
              }
            }
          }
        }
        """

        let parsed = try SpecParser.parse(Data(json.utf8))

        let treeOp = try #require(parsed.spec.operation(method: .get, path: "/tree"))
        let treeContract = OperationContract.extract(from: parsed, operation: treeOp)
        let treeMedia = try #require(treeContract.responses.first?.mediaTypes.first)
        #expect(treeMedia.fields.map(\.name) == ["id", "parent", "children"])

        let parentField = try #require(treeMedia.fields.first { $0.name == "parent" })
        #expect(parentField.isCycle == true)
        #expect(parentField.typeLabel == "Node")
        #expect(parentField.children.isEmpty)

        let childrenField = try #require(treeMedia.fields.first { $0.name == "children" })
        #expect(childrenField.isCycle == true)
        #expect(childrenField.typeLabel == "[Node]")
        #expect(childrenField.children.isEmpty)

        // Example generation must also terminate cleanly.
        let exampleJSON = try #require(treeMedia.exampleJSON)
        let exampleNode = try JSONNode.parseJSON(exampleJSON)
        #expect(exampleNode["id"]?.stringValue == "string")

        let mutualOp = try #require(parsed.spec.operation(method: .get, path: "/mutual"))
        let mutualContract = OperationContract.extract(from: parsed, operation: mutualOp)
        let mutualMedia = try #require(mutualContract.responses.first?.mediaTypes.first)
        let betaField = try #require(mutualMedia.fields.first { $0.name == "beta" })
        #expect(betaField.isCycle == false)
        #expect(betaField.children.map(\.name) == ["count", "alpha"])

        let backToAlpha = try #require(betaField.children.first { $0.name == "alpha" })
        #expect(backToAlpha.isCycle == true)
        #expect(backToAlpha.typeLabel == "Alpha")
        #expect(backToAlpha.children.isEmpty)
    }

    @Test("Respects maxDepth limit on deeply nested inline objects")
    func capsDeepNesting() throws {
        let json = """
        {
          "openapi": "3.1.0",
          "info": { "title": "Deep API", "version": "1.0.0" },
          "paths": {
            "/deep": {
              "get": {
                "responses": {
                  "200": {
                    "description": "OK",
                    "content": {
                      "application/json": {
                        "schema": {
                          "type": "object",
                          "properties": {
                            "level1": {
                              "type": "object",
                              "properties": {
                                "level2": {
                                  "type": "object",
                                  "properties": {
                                    "level3": { "type": "string" }
                                  }
                                }
                              }
                            }
                          }
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
        """

        let parsed = try SpecParser.parse(Data(json.utf8))
        let op = try #require(parsed.spec.operation(method: .get, path: "/deep"))
        let contract = OperationContract.extract(from: parsed, operation: op, maxDepth: 2)
        let level1 = try #require(contract.responses.first?.mediaTypes.first?.fields.first)
        #expect(level1.name == "level1")
        let level2 = try #require(level1.children.first)
        #expect(level2.name == "level2")
        // Depth cap reached at level2: level3 is not expanded.
        #expect(level2.children.isEmpty)
    }

    @Test("Merges allOf properties and required fields and unwraps nullable anyOf/oneOf")
    func mergesAllOfAndUnwrapsUnions() throws {
        let json = """
        {
          "openapi": "3.1.0",
          "info": { "title": "Composition API", "version": "1.0.0" },
          "components": {
            "schemas": {
              "Timestamped": {
                "type": "object",
                "required": ["createdAt"],
                "properties": {
                  "createdAt": { "type": "string", "format": "date-time" }
                }
              },
              "Profile": {
                "type": "object",
                "properties": {
                  "bio": { "type": "string" }
                }
              },
              "User": {
                "allOf": [
                  { "$ref": "#/components/schemas/Timestamped" },
                  {
                    "type": "object",
                    "required": ["id", "email"],
                    "properties": {
                      "id": { "type": "string", "format": "uuid" },
                      "email": { "type": "string", "format": "email" },
                      "profile": {
                        "anyOf": [
                          { "$ref": "#/components/schemas/Profile" },
                          { "type": "null" }
                        ]
                      }
                    }
                  }
                ],
                "properties": {
                  "role": { "type": "string", "enum": ["user", "admin"] }
                }
              }
            }
          },
          "paths": {
            "/me": {
              "get": {
                "responses": {
                  "200": {
                    "description": "Current user",
                    "content": {
                      "application/json": {
                        "schema": { "$ref": "#/components/schemas/User" }
                      }
                    }
                  }
                }
              }
            }
          }
        }
        """

        let parsed = try SpecParser.parse(Data(json.utf8))
        let op = try #require(parsed.spec.operation(method: .get, path: "/me"))
        let contract = OperationContract.extract(from: parsed, operation: op)
        let fields = try #require(contract.responses.first?.mediaTypes.first?.fields)

        #expect(fields.map(\.name) == ["createdAt", "id", "email", "profile", "role"])
        #expect(fields.first { $0.name == "createdAt" }?.required == true)
        #expect(fields.first { $0.name == "createdAt" }?.typeLabel == "string (date-time)")
        #expect(fields.first { $0.name == "id" }?.required == true)
        #expect(fields.first { $0.name == "id" }?.typeLabel == "string (uuid)")
        #expect(fields.first { $0.name == "email" }?.required == true)

        let profile = try #require(fields.first { $0.name == "profile" })
        #expect(profile.nullable == true)
        #expect(profile.typeLabel == "Profile | null")
        #expect(profile.children.map(\.name) == ["bio"])

        let role = try #require(fields.first { $0.name == "role" })
        #expect(role.enumValues == ["user", "admin"])
    }

    @Test("Classifies NestJS public vs protected vs optional auth, sorts responses, extracts params and raw operation JSON")
    func nestJSAuthParamsResponsesAndRawJSON() throws {
        let json = """
        {
          "openapi": "3.0.0",
          "info": { "title": "PaintYours API", "version": "1.0.0" },
          "components": {
            "securitySchemes": {
              "bearer": { "type": "http", "scheme": "bearer", "bearerFormat": "JWT" }
            },
            "schemas": {
              "ErrorResponse": {
                "type": "object",
                "required": ["statusCode", "message"],
                "properties": {
                  "statusCode": { "type": "integer" },
                  "message": { "type": "string" }
                }
              },
              "UserDto": {
                "type": "object",
                "required": ["id"],
                "properties": {
                  "id": { "type": "string" },
                  "name": { "type": "string" }
                }
              }
            }
          },
          "paths": {
            "/health": {
              "get": {
                "operationId": "HealthController_check",
                "summary": "Health check",
                "responses": {
                  "200": { "description": "Service is healthy" }
                }
              }
            },
            "/api/users/{id}": {
              "get": {
                "operationId": "UsersController_findOne",
                "summary": "Get user by ID",
                "security": [{ "bearer": [] }],
                "parameters": [
                  {
                    "name": "X-Trace-Id",
                    "in": "header",
                    "required": false,
                    "schema": { "type": "string" }
                  },
                  {
                    "name": "fields",
                    "in": "query",
                    "required": false,
                    "description": "Projection preset",
                    "schema": { "type": "string", "enum": ["basic", "full"], "default": "basic" }
                  },
                  {
                    "name": "id",
                    "in": "path",
                    "required": true,
                    "description": "User identifier",
                    "schema": { "type": "string", "format": "uuid" }
                  }
                ],
                "responses": {
                  "default": { "description": "Unexpected error" },
                  "401": {
                    "description": "Unauthorized",
                    "content": {
                      "application/json": {
                        "schema": { "$ref": "#/components/schemas/ErrorResponse" }
                      }
                    }
                  },
                  "400": {
                    "description": "Invalid user ID",
                    "content": {
                      "application/json": {
                        "schema": { "$ref": "#/components/schemas/ErrorResponse" }
                      }
                    }
                  },
                  "200": {
                    "description": "User found",
                    "content": {
                      "application/json": {
                        "schema": { "$ref": "#/components/schemas/UserDto" }
                      }
                    }
                  }
                }
              }
            },
            "/api/catalog": {
              "get": {
                "operationId": "CatalogController_list",
                "security": [{}, { "bearer": [] }],
                "responses": {
                  "200": { "description": "Catalog list" }
                }
              }
            }
          }
        }
        """

        let parsed = try SpecParser.parse(Data(json.utf8))

        // 1. Simple public endpoint: GET /health
        let healthOp = try #require(parsed.spec.operation(method: .get, path: "/health"))
        let health = OperationContract.extract(from: parsed, operation: healthOp)
        #expect(health.auth.requirement == .nonePublic)
        #expect(health.auth.schemeNames.isEmpty)
        #expect(health.parameters.isEmpty)
        #expect(health.requestBody == nil)
        #expect(health.responses.count == 1)
        #expect(health.responses[0].status == "200")
        #expect(health.responses[0].description == "Service is healthy")
        #expect(health.responses[0].mediaTypes.isEmpty)

        // 2. Protected endpoint with params & multiple statuses: GET /api/users/{id}
        let userOp = try #require(parsed.spec.operation(method: .get, path: "/api/users/{id}"))
        let user = OperationContract.extract(from: parsed, operation: userOp)
        #expect(user.auth.requirement == .required)
        #expect(user.auth.schemeNames == ["bearer"])
        #expect(user.auth.schemes.first?.scheme == "bearer")

        // Parameters sorted by location: path -> query -> header
        #expect(user.parameters.map(\.location) == [.path, .query, .header])
        #expect(user.parameters[0].name == "id")
        #expect(user.parameters[0].required == true)
        #expect(user.parameters[0].typeLabel == "string (uuid)")
        #expect(user.parameters[1].name == "fields")
        #expect(user.parameters[1].enumValues == ["basic", "full"])
        #expect(user.parameters[1].defaultValue == "basic")

        // Responses sorted: 200 first, then 400, 401, then default
        #expect(user.responses.map(\.status) == ["200", "400", "401", "default"])
        #expect(user.responses[0].mediaTypes.first?.schemaTitle == "UserDto")
        #expect(user.responses[0].mediaTypes.first?.fields.map(\.name) == ["id", "name"])
        #expect(user.responses[1].mediaTypes.first?.schemaTitle == "ErrorResponse")
        #expect(user.responses[2].mediaTypes.first?.fields.map(\.name) == ["statusCode", "message"])

        // Raw JSON is valid JSON containing just this operation.
        let rawNode = try JSONNode.parseJSON(user.rawJSON)
        #expect(rawNode["operationId"]?.stringValue == "UsersController_findOne")
        #expect(rawNode["summary"]?.stringValue == "Get user by ID")
        #expect(rawNode["responses"]?["401"]?["description"]?.stringValue == "Unauthorized")
        // Must NOT leak sibling operations.
        #expect(rawNode["paths"] == nil)

        // 3. Optional anonymous endpoint
        let catalogOp = try #require(parsed.spec.operation(method: .get, path: "/api/catalog"))
        let catalog = OperationContract.extract(from: parsed, operation: catalogOp)
        #expect(catalog.auth.requirement == .optionalAnonymous)
        #expect(catalog.auth.schemeNames == ["bearer"])
    }

    @Test("Handles missing raw operation pointer gracefully without crashing")
    func missingPointerFallsBackSafely() {
        let emptySpec = APISpec(format: .openapi31, declaredVersion: "3.1.0", title: "Empty", version: "1.0")
        let parsed = ParsedSpec(spec: emptySpec, document: SpecDocument(format: .openapi31, root: .object(JSONObject())))
        let syntheticOp = APIOperation(method: .get, path: "/ghost", pointer: "#/paths/~1ghost/get")

        let contract = OperationContract.extract(from: parsed, operation: syntheticOp)
        #expect(contract.rawJSON == "{}")
        #expect(contract.parameters.isEmpty)
        #expect(contract.requestBody == nil)
        #expect(contract.responses.isEmpty)
    }
}
