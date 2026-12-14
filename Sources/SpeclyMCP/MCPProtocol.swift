import Foundation
import SpeclyCore

/// JSON-RPC 2.0 identifier: integer or string (or null for error responses without an id).
public enum MCPID: Equatable, Hashable, Sendable, Codable {
    case int(Int)
    case string(String)

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) {
            self = .int(i)
        } else if let s = try? c.decode(String.self) {
            self = .string(s)
        } else {
            throw DecodingError.dataCorruptedError(in: c, debugDescription: "JSON-RPC id must be an integer or string")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .int(let i): try c.encode(i)
        case .string(let s): try c.encode(s)
        }
    }
}

/// Incoming JSON-RPC 2.0 request or notification.
public struct MCPRequest: Equatable, Sendable, Codable {
    public var jsonrpc: String
    public var id: MCPID?
    public var method: String
    public var params: JSONNode?

    public init(jsonrpc: String = "2.0", id: MCPID? = nil, method: String, params: JSONNode? = nil) {
        self.jsonrpc = jsonrpc
        self.id = id
        self.method = method
        self.params = params
    }

    public var isNotification: Bool { id == nil }
}

/// JSON-RPC 2.0 error object.
public struct MCPErrorObject: Equatable, Sendable, Codable {
    public var code: Int
    public var message: String
    public var data: JSONNode?

    public init(code: Int, message: String, data: JSONNode? = nil) {
        self.code = code
        self.message = message
        self.data = data
    }

    public static let parseError = -32700
    public static let invalidRequest = -32600
    public static let methodNotFound = -32601
    public static let invalidParams = -32602
    public static let internalError = -32603
}

/// Outgoing JSON-RPC 2.0 response.
public struct MCPResponse: Equatable, Sendable, Codable {
    public var jsonrpc: String
    public var id: MCPID?
    public var result: JSONNode?
    public var error: MCPErrorObject?

    public init(id: MCPID?, result: JSONNode) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = result
        self.error = nil
    }

    public init(id: MCPID?, error: MCPErrorObject) {
        self.jsonrpc = "2.0"
        self.id = id
        self.result = nil
        self.error = error
    }

    enum CodingKeys: String, CodingKey { case jsonrpc, id, result, error }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(jsonrpc, forKey: .jsonrpc)
        if let id {
            try c.encode(id, forKey: .id)
        } else {
            try c.encodeNil(forKey: .id)
        }
        try c.encodeIfPresent(result, forKey: .result)
        try c.encodeIfPresent(error, forKey: .error)
    }
}

/// Metadata for one MCP tool exposed via `tools/list`.
public struct MCPToolDefinition: Equatable, Sendable {
    public var name: String
    public var description: String
    public var inputSchema: JSONNode

    public init(name: String, description: String, inputSchema: JSONNode) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }

    public func toJSONNode() -> JSONNode {
        .object(JSONObject([
            ("name", .string(name)),
            ("description", .string(description)),
            ("inputSchema", inputSchema),
        ]))
    }
}

/// Result returned from an MCP `tools/call` invocation.
public struct MCPToolCallResult: Equatable, Sendable {
    public var text: String
    public var isError: Bool
    public var structuredContent: JSONNode?

    public init(text: String, isError: Bool = false, structuredContent: JSONNode? = nil) {
        self.text = text
        self.isError = isError
        self.structuredContent = structuredContent
    }

    public func toJSONNode() -> JSONNode {
        var members: [(String, JSONNode)] = [
            ("content", .array([
                .object(JSONObject([
                    ("type", .string("text")),
                    ("text", .string(text)),
                ]))
            ])),
            ("isError", .bool(isError)),
        ]
        if let structuredContent {
            members.append(("structuredContent", structuredContent))
        }
        return .object(JSONObject(members))
    }
}
