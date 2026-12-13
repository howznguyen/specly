import Foundation
import Testing
import SpeclyCore
@testable import SpeclyHTTP

@Suite("GraphQL HTTP body encoding")
struct GraphQLEncoderTests {

    @Test("Encodes query, variables object, and operationName as canonical JSON with application/json")
    func encodesFullGraphQLBody() throws {
        let body = Body.graphql(
            query: "query GetUser($id: ID!) { user(id: $id) { id } }",
            variables: "{ \"id\": \"42\", \"active\": true }",
            operationName: "GetUser"
        )
        let encoded = try RequestBodyEncoder.encode(body, fileRoot: nil)
        #expect(encoded.contentType == "application/json")
        #expect(RequestBodyEncoder.defaultContentType(body, boundary: "b") == "application/json")

        let node = try JSONNode.parseJSON(encoded.data)
        #expect(node["query"]?.stringValue == "query GetUser($id: ID!) { user(id: $id) { id } }")
        #expect(node["operationName"]?.stringValue == "GetUser")
        #expect(node["variables"]?["id"]?.stringValue == "42")
        #expect(node["variables"]?["active"]?.boolValue == true)
    }

    @Test("Omits empty or whitespace-only variables and operationName")
    func omitsEmptyVariablesAndOperationName() throws {
        let bodies: [Body] = [
            .graphql(query: "{ health }", variables: nil, operationName: nil),
            .graphql(query: "{ health }", variables: "   \n\t  ", operationName: "  "),
        ]

        for body in bodies {
            let encoded = try RequestBodyEncoder.encode(body, fileRoot: nil)
            #expect(encoded.contentType == "application/json")
            let text = String(decoding: encoded.data, as: UTF8.self)
            #expect(text == #"{"query":"{ health }"}"#)
        }
    }

    @Test("Throws clear TransportError when variables is invalid JSON or non-object JSON")
    func throwsOnInvalidVariablesJSON() {
        let malformed = Body.graphql(query: "{ ok }", variables: "{bad json", operationName: nil)
        #expect {
            _ = try RequestBodyEncoder.encode(malformed, fileRoot: nil)
        } throws: { error in
            guard let err = error as? TransportError else { return false }
            return err.code == .invalidGraphQLVariables && err.message.contains("valid JSON")
        }

        let arrayVars = Body.graphql(query: "{ ok }", variables: "[1, 2, 3]", operationName: nil)
        #expect {
            _ = try RequestBodyEncoder.encode(arrayVars, fileRoot: nil)
        } throws: { error in
            guard let err = error as? TransportError else { return false }
            return err.code == .invalidGraphQLVariables && err.message.contains("JSON object")
        }

        let scalarVars = Body.graphql(query: "{ ok }", variables: "\"hello\"", operationName: nil)
        #expect {
            _ = try RequestBodyEncoder.encode(scalarVars, fileRoot: nil)
        } throws: { error in
            guard let err = error as? TransportError else { return false }
            return err.code == .invalidGraphQLVariables
        }
    }

    @Test("Preserves custom Content-Type header over live NIOHTTPTransport")
    func preservesCustomContentTypeHeader() async throws {
        let responseBody = #"{"data":{"ping":"pong"}}"#
        let route = RouteSpec(
            method: "POST",
            path: "/graphql",
            status: 200,
            headers: [
                HeaderSpec(name: "Content-Type", value: "application/json"),
                HeaderSpec(name: "Content-Length", value: "\(responseBody.utf8.count)"),
            ],
            body: responseBody
        )
        let server = try await TestServer.start(ServerSpec())
        server.routes = [route]
        defer { Task { await server.stop() } }

        let transport = NIOHTTPTransport()
        let customCT = "application/graphql+json; charset=utf-8"
        let request = ResolvedRequest(
            method: "POST",
            url: "http://127.0.0.1:\(server.port)/graphql",
            headers: [HTTPHeader("Content-Type", customCT)],
            body: .graphql(
                query: "query Ping { ping }",
                variables: "{\"n\": 1}",
                operationName: "Ping"
            )
        )

        let record = try await transport.send(request)
        #expect(record.status == 200)
        let received = try #require(server.received.first)
        #expect(received.headers.first(named: "Content-Type") == customCT)
        let sentBody = try JSONNode.parseJSON(received.body)
        #expect(sentBody["query"]?.stringValue == "query Ping { ping }")
        #expect(sentBody["operationName"]?.stringValue == "Ping")
        #expect(sentBody["variables"]?["n"]?.intValue == 1)
    }

    @Test("Sends default application/json Content-Type when user sets none")
    func sendsDefaultApplicationJSONHeader() async throws {
        let responseBody = #"{"data":{"ping":"pong"}}"#
        let route = RouteSpec(
            method: "POST",
            path: "/graphql",
            status: 200,
            headers: [
                HeaderSpec(name: "Content-Type", value: "application/json"),
                HeaderSpec(name: "Content-Length", value: "\(responseBody.utf8.count)"),
            ],
            body: responseBody
        )
        let server = try await TestServer.start(ServerSpec())
        server.routes = [route]
        defer { Task { await server.stop() } }

        let transport = NIOHTTPTransport()
        let request = ResolvedRequest(
            method: "POST",
            url: "http://127.0.0.1:\(server.port)/graphql",
            headers: [],
            body: .graphql(query: "{ ping }", variables: nil, operationName: nil)
        )

        let record = try await transport.send(request)
        #expect(record.status == 200)
        let received = try #require(server.received.first)
        #expect(received.headers.first(named: "Content-Type") == "application/json")
        #expect(String(decoding: received.body, as: UTF8.self) == #"{"query":"{ ping }"}"#)
    }
}
