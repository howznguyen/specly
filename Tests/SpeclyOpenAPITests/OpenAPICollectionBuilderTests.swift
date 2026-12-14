import Foundation
import SpeclyCore
import SpeclyOpenAPI
import Testing

@Suite("OpenAPI Collection Builder")
struct OpenAPICollectionBuilderTests {
    @Test("Builds collection with {{baseUrl}} on every request, environments per server, and linked spec")
    func buildsCollectionWithBaseURLAndEnvironments() throws {
        let specYAML = """
        openapi: 3.1.0
        info:
          title: Acme Store API
          version: 1.0.0
        servers:
          - url: https://api.acme.example.com/v1
            description: Production
          - url: https://staging.acme.example.com/v1
            description: Staging
          - url: http://localhost:3000/v1
            description: Local dev
        paths:
          /users/{userId}:
            get:
              operationId: getUser
              tags: [Users]
              parameters:
                - name: userId
                  in: path
                  required: true
                  schema:
                    type: integer
                    example: 42
                - name: include
                  in: query
                  required: false
                  schema:
                    type: string
              responses:
                "200":
                  description: OK
          /orders:
            post:
              operationId: createOrder
              tags: [Orders]
              requestBody:
                required: true
                content:
                  application/json:
                    schema:
                      type: object
                      properties:
                        sku:
                          type: string
                          example: sku_09
                        qty:
                          type: integer
                          example: 2
              responses:
                "201":
                  description: Created
        """

        let parsed = try SpecParser.parse(Data(specYAML.utf8))
        let built = OpenAPICollectionBuilder.build(
            from: parsed,
            openAPISource: "files/openapi.yaml",
            extraBaseURLs: ["https://dev.acme.example.com/v1"]
        )

        #expect(built.requestCount == 2)
        #expect(built.folderCount == 2)
        #expect(built.defaultBaseURL == "https://api.acme.example.com/v1")
        #expect(built.collection.openAPI?.source == "files/openapi.yaml")
        #expect(built.collection.variables.first(where: { $0.name == "baseUrl" })?.value == "https://api.acme.example.com/v1")

        // All 4 environments generated (production, staging, local, dev)
        #expect(built.collection.environment(named: "production")?.variables.first(where: { $0.name == "baseUrl" })?.value == "https://api.acme.example.com/v1")
        #expect(built.collection.environment(named: "staging")?.variables.first(where: { $0.name == "baseUrl" })?.value == "https://staging.acme.example.com/v1")
        #expect(built.collection.environment(named: "local")?.variables.first(where: { $0.name == "baseUrl" })?.value == "http://localhost:3000/v1")
        #expect(built.collection.environment(named: "dev")?.variables.first(where: { $0.name == "baseUrl" })?.value == "https://dev.acme.example.com/v1")

        // Path parameter rewritten to {{userId}} and prefilled in request variables
        let getUser = built.collection.request(at: "users/getuser")?.request
        #expect(getUser?.url == "{{baseUrl}}/users/{{userId}}")
        #expect(getUser?.variables.first(where: { $0.name == "userId" })?.value == "42")
        #expect(getUser?.query.first(where: { $0.name == "include" })?.enabled == false)

        // JSON sample body generated on POST
        let createOrder = built.collection.request(at: "orders/createorder")?.request
        #expect(createOrder?.url == "{{baseUrl}}/orders")
        if case .json(let bodyText) = createOrder?.body {
            #expect(bodyText.contains("sku_09"))
        } else {
            Issue.record("Expected JSON body for createOrder")
        }

        // Round-trips cleanly to disk via CollectionWriter + CollectionReader
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("specly-openapi-builder-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try CollectionWriter().write(built.collection, to: tmp)
        let loaded = try CollectionReader().read(at: tmp)
        #expect(loaded.environments.count == 4)
        #expect(loaded.openAPI?.source == "files/openapi.yaml")
    }
}
