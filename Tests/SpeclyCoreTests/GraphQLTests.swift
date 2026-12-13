import Foundation
import Testing
import Yams
@testable import SpeclyCore

@Suite("GraphQL core: model, resolution, parser, introspection")
struct GraphQLTests {

    // MARK: - Codable & Collection YAML Round-Trip

    @Test("Body.graphql JSON round-trip with all fields and minimal fields")
    func bodyJSONRoundTrip() throws {
        let full = Body.graphql(
            query: "query GetUser($id: ID!) { user(id: $id) { id name } }",
            variables: "{\"id\": \"42\"}",
            operationName: "GetUser"
        )
        let minimal = Body.graphql(query: "{ health }", variables: nil, operationName: nil)

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()

        for body in [full, minimal] {
            let data = try encoder.encode(body)
            let decoded = try decoder.decode(Body.self, from: data)
            #expect(decoded == body)
            #expect(decoded.typeName == "graphql")
        }

        let minimalNode = try JSONNode.parseJSON(try encoder.encode(minimal))
        #expect(minimalNode["type"]?.stringValue == "graphql")
        #expect(minimalNode["query"]?.stringValue == "{ health }")
        #expect(minimalNode["variables"] == nil)
        #expect(minimalNode["operationName"] == nil)
    }

    @Test("Body.graphql YAML collection write and read round-trip")
    func bodyCollectionYAMLRoundTrip() throws {
        let fullReq = Request(
            name: "GetUser",
            method: "POST",
            url: "{{baseUrl}}/graphql",
            body: .graphql(
                query: "query GetUser($id: ID!) {\n  user(id: $id) {\n    id\n    name\n  }\n}",
                variables: "{\"id\": \"{{userId}}\"}",
                operationName: "GetUser"
            )
        )
        let minimalReq = Request(
            name: "Ping",
            method: "POST",
            url: "{{baseUrl}}/graphql",
            body: .graphql(query: "{ ping }", variables: nil, operationName: nil)
        )
        let collection = SpeclyCollection(
            name: "GraphQL Demo",
            items: [.request(fullReq), .request(minimalReq)]
        )

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("specly-graphql-yaml-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try CollectionWriter().write(collection, to: dir)
        let readBack = try CollectionReader().read(at: dir)
        #expect(readBack == collection)
    }

    @Test("Body.graphql YAML Codable round-trip via Yams")
    func bodyYamsRoundTrip() throws {
        let original = Body.graphql(
            query: "mutation CreateOrder($input: OrderInput!) { createOrder(input: $input) { id } }",
            variables: "{\"input\": {\"qty\": 2}}",
            operationName: "CreateOrder"
        )
        let yaml = try YAMLEncoder().encode(original)
        let decoded = try YAMLDecoder().decode(Body.self, from: yaml)
        #expect(decoded == original)
    }

    // MARK: - Template Resolution

    @Test("VariableResolver resolves {{var}} inside query, variables, and operationName")
    func templateResolutionInGraphQLBody() throws {
        let request = Request(
            name: "Search",
            method: "POST",
            url: "{{baseUrl}}/graphql",
            body: .graphql(
                query: "query {{opName}}($q: String) { search(q: $q, tenant: \"{{tenant}}\") { id } }",
                variables: "{\"q\": \"{{term}}\"}",
                operationName: "{{opName}}"
            )
        )
        let collection = SpeclyCollection(
            name: "GQL",
            variables: [
                Variable(name: "baseUrl", value: "https://api.example.test"),
                Variable(name: "opName", value: "SearchOrders"),
                Variable(name: "tenant", value: "acme"),
                Variable(name: "term", value: "widget"),
            ],
            items: [.request(request)]
        )

        let resolver = VariableResolver(
            scopes: [.init(label: "collection", values: Dictionary(uniqueKeysWithValues: collection.variables.map { ($0.name, .plain($0.value)) }))],
            secrets: InMemorySecretStore()
        )
        let resolved = try resolver.resolveRequest(request, folders: [], collection: collection)

        #expect(resolved.url == "https://api.example.test/graphql")
        #expect(resolved.body == .graphql(
            query: "query SearchOrders($q: String) { search(q: $q, tenant: \"acme\") { id } }",
            variables: "{\"q\": \"widget\"}",
            operationName: "SearchOrders"
        ))
    }

    // MARK: - GraphQLOperationParser

    @Test("GraphQLOperationParser extracts multi-operations, variables, and ignores comments/strings/fragments")
    func operationParserMultiOperation() {
        let doc = """
        # Comment with query FakeOp { id } and $fakeVar: String
        fragment UserFields on User {
          id
          name
          note(text: "mutation FakeInsideString($x: Int) { ok }")
        }

        query GetUser($id: ID!, $withPosts: Boolean = false) {
          user(id: $id) {
            ...UserFields
          }
        }

        mutation CreateOrder(
          $items: [OrderItemInput!]!,
          $coupon: String = "WELCOME"
        ) {
          createOrder(items: $items, coupon: $coupon) {
            id
          }
        }

        subscription OnOrderUpdated($orderId: ID!) {
          orderUpdated(id: $orderId) {
            status
          }
        }
        """

        let ops = GraphQLOperationParser.parse(doc)
        #expect(ops.count == 3)
        #expect(GraphQLOperationParser.operationNames(in: doc) == ["GetUser", "CreateOrder", "OnOrderUpdated"])

        #expect(ops[0].kind == .query)
        #expect(ops[0].name == "GetUser")
        #expect(ops[0].variables == [
            GraphQLVariableDeclaration(name: "id", typeName: "ID!", defaultValue: nil),
            GraphQLVariableDeclaration(name: "withPosts", typeName: "Boolean", defaultValue: "false"),
        ])

        #expect(ops[1].kind == .mutation)
        #expect(ops[1].name == "CreateOrder")
        #expect(ops[1].variables == [
            GraphQLVariableDeclaration(name: "items", typeName: "[OrderItemInput!]!", defaultValue: nil),
            GraphQLVariableDeclaration(name: "coupon", typeName: "String", defaultValue: "\"WELCOME\""),
        ])

        #expect(ops[2].kind == .subscription)
        #expect(ops[2].name == "OnOrderUpdated")
        #expect(ops[2].variables == [
            GraphQLVariableDeclaration(name: "orderId", typeName: "ID!", defaultValue: nil),
        ])

        #expect(GraphQLOperationParser.variableNames(in: doc, operationName: "CreateOrder") == ["items", "coupon"])
    }

    @Test("GraphQLOperationParser handles shorthand anonymous query")
    func operationParserShorthand() {
        let ops = GraphQLOperationParser.parse("{ viewer { id email } }")
        #expect(ops == [GraphQLOperation(kind: .query, name: nil, variables: [])])
        #expect(GraphQLOperationParser.operationNames(in: "{ viewer { id } }").isEmpty)
    }

    // MARK: - GraphQLIntrospection

    @Test("GraphQLIntrospection decodes realistic __schema JSON and generates starter operations")
    func introspectionDecodeAndStarterGeneration() throws {
        let fixture = """
        {
          "data": {
            "__schema": {
              "queryType": { "name": "Query" },
              "mutationType": { "name": "Mutation" },
              "subscriptionType": null,
              "types": [
                {
                  "kind": "OBJECT",
                  "name": "Query",
                  "description": "Root queries",
                  "fields": [
                    {
                      "name": "user",
                      "description": "Fetch a user by ID",
                      "args": [
                        {
                          "name": "id",
                          "description": "User identifier",
                          "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "SCALAR", "name": "ID", "ofType": null } },
                          "defaultValue": null
                        }
                      ],
                      "type": { "kind": "OBJECT", "name": "User", "ofType": null },
                      "isDeprecated": false,
                      "deprecationReason": null
                    },
                    {
                      "name": "legacyUsers",
                      "description": "Old user list",
                      "args": [],
                      "type": {
                        "kind": "NON_NULL",
                        "name": null,
                        "ofType": {
                          "kind": "LIST",
                          "name": null,
                          "ofType": {
                            "kind": "NON_NULL",
                            "name": null,
                            "ofType": { "kind": "OBJECT", "name": "User", "ofType": null }
                          }
                        }
                      },
                      "isDeprecated": true,
                      "deprecationReason": "Use users instead"
                    }
                  ]
                },
                {
                  "kind": "OBJECT",
                  "name": "Mutation",
                  "fields": [
                    {
                      "name": "createOrder",
                      "description": "Create a new order",
                      "args": [
                        {
                          "name": "input",
                          "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "INPUT_OBJECT", "name": "CreateOrderInput", "ofType": null } },
                          "defaultValue": null
                        }
                      ],
                      "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "OBJECT", "name": "Order", "ofType": null } },
                      "isDeprecated": false
                    }
                  ]
                },
                {
                  "kind": "OBJECT",
                  "name": "User",
                  "fields": [
                    { "name": "id", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "ID" } }, "isDeprecated": false },
                    { "name": "name", "args": [], "type": { "kind": "SCALAR", "name": "String" }, "isDeprecated": false },
                    { "name": "bestFriend", "args": [], "type": { "kind": "OBJECT", "name": "User" }, "isDeprecated": false }
                  ]
                },
                {
                  "kind": "OBJECT",
                  "name": "Order",
                  "fields": [
                    { "name": "id", "args": [], "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "ID" } }, "isDeprecated": false },
                    { "name": "status", "args": [], "type": { "kind": "ENUM", "name": "OrderStatus" }, "isDeprecated": false }
                  ]
                },
                {
                  "kind": "INPUT_OBJECT",
                  "name": "CreateOrderInput",
                  "inputFields": [
                    { "name": "quantity", "type": { "kind": "NON_NULL", "ofType": { "kind": "SCALAR", "name": "Int" } } },
                    { "name": "status", "type": { "kind": "ENUM", "name": "OrderStatus" } }
                  ]
                },
                {
                  "kind": "ENUM",
                  "name": "OrderStatus",
                  "enumValues": [
                    { "name": "PENDING", "isDeprecated": false },
                    { "name": "SHIPPED", "isDeprecated": false }
                  ]
                },
                { "kind": "SCALAR", "name": "ID" },
                { "kind": "SCALAR", "name": "String" },
                { "kind": "SCALAR", "name": "Int" },
                { "kind": "OBJECT", "name": "__Schema", "fields": [] }
              ]
            }
          }
        }
        """

        let schema = try GraphQLIntrospection.decode(from: Data(fixture.utf8))
        #expect(schema.queryTypeName == "Query")
        #expect(schema.mutationTypeName == "Mutation")
        #expect(schema.subscriptionTypeName == nil)
        #expect(schema.queries.count == 2)
        #expect(schema.mutations.count == 1)
        #expect(schema.userTypes.contains { $0.name == "__Schema" } == false)
        #expect(schema.queries[1].type.displayName == "[User!]!")
        #expect(schema.queries[1].isDeprecated == true)
        #expect(schema.queries[1].deprecationReason == "Use users instead")

        // Starter query for `user(id: ID!): User` (including cycle guard on `bestFriend: User`)
        let userField = try #require(schema.queries.first { $0.name == "user" })
        let userStarter = GraphQLIntrospection.starterOperation(for: userField, rootKind: .query, in: schema)
        #expect(userStarter.query.contains("query User($id: ID!)"))
        #expect(userStarter.query.contains("user(id: $id)"))
        #expect(userStarter.query.contains("id"))
        #expect(userStarter.query.contains("name"))
        #expect(!userStarter.query.contains("bestFriend"))
        let userVars = try #require(userStarter.variablesJSON)
        let parsedUserVars = try JSONNode.parseJSON(userVars)
        #expect(parsedUserVars["id"]?.stringValue == "")

        // Starter mutation for `createOrder(input: CreateOrderInput!): Order!`
        let mutationField = try #require(schema.mutations.first)
        let mutationStarter = GraphQLIntrospection.starterOperation(for: mutationField, rootKind: .mutation, in: schema)
        #expect(mutationStarter.query.contains("mutation CreateOrder($input: CreateOrderInput!)"))
        #expect(mutationStarter.query.contains("createOrder(input: $input)"))
        #expect(mutationStarter.query.contains("status"))
        let mutationVars = try #require(mutationStarter.variablesJSON)
        let parsedMutVars = try JSONNode.parseJSON(mutationVars)
        #expect(parsedMutVars["input"]?["quantity"]?.intValue == 0)
        #expect(parsedMutVars["input"]?["status"]?.stringValue == "PENDING")

        // Standard introspection query constant is non-empty and queries __schema.
        #expect(GraphQLIntrospection.query.contains("__schema"))
        #expect(GraphQLIntrospection.query.contains("queryType"))
    }

    @Test("GraphQLIntrospection reports GraphQL errors and invalid JSON cleanly")
    func introspectionErrorHandling() {
        let errorBody = Data(#"{"errors":[{"message":"Introspection is disabled"}]}"#.utf8)
        #expect(throws: GraphQLIntrospectionError.graphqlErrors(["Introspection is disabled"])) {
            _ = try GraphQLIntrospection.decode(from: errorBody)
        }

        let missingSchema = Data(#"{"data":{}}"#.utf8)
        #expect(throws: GraphQLIntrospectionError.missingSchema) {
            _ = try GraphQLIntrospection.decode(from: missingSchema)
        }

        let badJSON = Data("{not json".utf8)
        #expect {
            _ = try GraphQLIntrospection.decode(from: badJSON)
        } throws: { error in
            if case GraphQLIntrospectionError.invalidJSON = error { return true }
            return false
        }
    }
}
