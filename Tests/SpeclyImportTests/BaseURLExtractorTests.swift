import Foundation
import SpeclyCore
import SpeclyImport
import Testing

@Suite("BaseURL Extractor & Postman Import")
struct BaseURLExtractorTests {
    @Test("Extracts dominant literal origin into {{baseUrl}}, collection variable, and environment")
    func extractsCommonOriginIntoBaseURLAndEnvironment() {
        var collection = SpeclyCollection(
            name: "Prod API",
            items: [
                .folder(Folder(name: "users", items: [
                    .request(Request(name: "list", method: "GET", url: "https://api.prod.example.com/v1/users?limit=20")),
                    .request(Request(name: "get", method: "GET", url: "https://api.prod.example.com/v1/users/{{id}}")),
                ])),
                .request(Request(name: "health", method: "GET", url: "https://api.prod.example.com/health")),
                .request(Request(name: "webhook", method: "POST", url: "https://hooks.other.example.com/notify")),
            ]
        )

        let summary = BaseURLExtractor.extract(into: &collection)
        #expect(summary != nil)
        #expect(summary?.baseURL == "https://api.prod.example.com")
        #expect(summary?.rewrittenCount == 3)
        #expect(summary?.environmentName == "production")

        // Collection variable default set (Postman style)
        #expect(collection.variables.first(where: { $0.name == "baseUrl" })?.value == "https://api.prod.example.com")

        // Environment created with baseUrl
        let env = collection.environment(named: "production")
        #expect(env != nil)
        #expect(env?.variables.first(where: { $0.name == "baseUrl" })?.value == "https://api.prod.example.com")

        // Matching requests rewritten; other host untouched
        #expect(collection.request(at: "users/list")?.request.url == "{{baseUrl}}/v1/users?limit=20")
        #expect(collection.request(at: "users/get")?.request.url == "{{baseUrl}}/v1/users/{{id}}")
        #expect(collection.request(at: "health")?.request.url == "{{baseUrl}}/health")
        #expect(collection.request(at: "webhook")?.request.url == "https://hooks.other.example.com/notify")
    }

    @Test("Skips URLs already starting with template variables")
    func skipsExistingTemplateURLs() {
        var collection = SpeclyCollection(
            name: "Already Templated",
            items: [
                .request(Request(name: "list", method: "GET", url: "{{baseUrl}}/items")),
            ]
        )
        let summary = BaseURLExtractor.extract(into: &collection)
        #expect(summary == nil)
        #expect(collection.environments.isEmpty)
    }

    @Test("PostmanImport with extractBaseURL enabled rewrites URLs and records environment")
    func postmanImportExtractsBaseURLWhenEnabled() throws {
        let json = """
        {
          "info": {
            "_postman_id": "11111111-2222-3333-4444-555555555555",
            "name": "Demo",
            "schema": "https://schema.getpostman.com/json/collection/v2.1.0/collection.json"
          },
          "item": [
            {
              "name": "List Users",
              "request": {
                "method": "GET",
                "url": "http://localhost:8080/api/users"
              }
            },
            {
              "name": "Create User",
              "request": {
                "method": "POST",
                "url": "http://localhost:8080/api/users"
              }
            }
          ]
        }
        """
        let imported = try PostmanImport.collection(
            Data(json.utf8),
            options: .init(extractBaseURL: true)
        )
        #expect(imported.collection.variables.first(where: { $0.name == "baseUrl" })?.value == "http://localhost:8080")
        let localEnv = imported.collection.environment(named: "local")
        #expect(localEnv?.variables.first(where: { $0.name == "baseUrl" })?.value == "http://localhost:8080")
        for item in imported.collection.items {
            if case .request(let req) = item {
                #expect(req.url == "{{baseUrl}}/api/users")
            }
        }
    }
}
