import Foundation
import Testing
import SpeclyCore
@testable import SpeclyImport

@Suite("Postman GraphQL import")
struct PostmanGraphQLTests {

    @Test("Imports Postman body.mode == graphql directly into Body.graphql")
    func importsPostmanGraphQLBody() throws {
        let json = """
        {
          "info": {
            "name": "GraphQL API",
            "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"
          },
          "item": [
            {
              "name": "Get User",
              "request": {
                "method": "POST",
                "url": "{{baseUrl}}/graphql",
                "body": {
                  "mode": "graphql",
                  "graphql": {
                    "query": "query GetUser($id: ID!) {\\n  user(id: $id) { id name }\\n}",
                    "variables": "{\\"id\\": \\"{{userId}}\\"}"
                  }
                }
              }
            },
            {
              "name": "Health Check",
              "request": {
                "method": "POST",
                "url": "{{baseUrl}}/graphql",
                "body": {
                  "mode": "graphql",
                  "graphql": {
                    "query": "{ health }",
                    "variables": ""
                  }
                }
              }
            }
          ]
        }
        """

        let result = try PostmanImport.collection(Data(json.utf8))
        let requests: [Request] = result.collection.orderedItems.compactMap {
            if case .request(let req) = $0 { return req }
            return nil
        }
        #expect(requests.count == 2)

        let getUser = requests[0]
        #expect(getUser.body == .graphql(
            query: "query GetUser($id: ID!) {\n  user(id: $id) { id name }\n}",
            variables: "{\"id\": \"{{userId}}\"}",
            operationName: nil
        ))

        let health = requests[1]
        #expect(health.body == .graphql(
            query: "{ health }",
            variables: nil,
            operationName: nil
        ))

        // Native GraphQL import should not produce any degraded/changed body warnings.
        #expect(result.report.items.filter { $0.outcome == .changed && $0.what == "body" }.isEmpty)
    }
}
