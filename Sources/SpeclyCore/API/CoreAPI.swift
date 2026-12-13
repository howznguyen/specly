import Foundation

// The core API: `Codable` commands in, events out. The app, the CLI and the MCP server use the same
// types, so a UI in another language can drive the core over a process boundary with JSON.
//
// Wire shape: one JSON object per message with a `type` discriminator and the payload's fields
// flattened beside it, for example `{"type":"sendRequest","id":"r1","collection":"...","request":"users/get"}`.
// Pinned by `fixtures/collection/core-api/`.

/// Send one request from a collection.
public struct SendRequest: Codable, Equatable, Sendable {
    /// Chosen by the caller; every event about this request carries it.
    public var id: String
    /// Path of the collection root folder.
    public var collection: String
    /// Request path inside the collection, for example `users/get-user`.
    public var request: String
    /// Environment name, or nil for none.
    public var environment: String?
    /// Identity whose cookie jar and credentials to use, or nil for the default.
    public var identity: String?

    public init(id: String, collection: String, request: String, environment: String? = nil, identity: String? = nil) {
        self.id = id
        self.collection = collection
        self.request = request
        self.environment = environment
        self.identity = identity
    }
}

/// Cancel a request started with ``SendRequest``.
public struct CancelRequest: Codable, Equatable, Sendable {
    public var id: String
    public init(id: String) { self.id = id }
}

/// A command sent to the core.
public enum CoreCommand: Equatable, Sendable {
    case sendRequest(SendRequest)
    case cancelRequest(CancelRequest)
}

/// The phases a request goes through, in order. Not every request goes through every phase.
public enum RequestPhase: String, Codable, Sendable, CaseIterable {
    case resolving
    case dnsResolved
    case connected
    case tlsHandshakeDone
    case requestSent
    case firstByte
    case receivingBody
}

/// Progress of a request.
public struct RequestProgress: Codable, Equatable, Sendable {
    public var id: String
    public var phase: RequestPhase
    /// Milliseconds since the request started.
    public var elapsed: Double

    public init(id: String, phase: RequestPhase, elapsed: Double) {
        self.id = id
        self.phase = phase
        self.elapsed = elapsed
    }
}

/// A request finished with a response (any status).
public struct ResponseReceived: Codable, Equatable, Sendable {
    public var id: String
    public var response: ResponseRecord

    public init(id: String, response: ResponseRecord) {
        self.id = id
        self.response = response
    }
}

/// A request failed before a response arrived.
public struct RequestFailed: Codable, Equatable, Sendable {
    public var id: String
    public var error: CoreErrorInfo

    public init(id: String, error: CoreErrorInfo) {
        self.id = id
        self.error = error
    }
}

/// A failure in a stable, language-neutral shape.
public struct CoreErrorInfo: Codable, Equatable, Sendable {
    /// Stable machine code, for example `timeout`, `cancelled`, `unresolvedVariables`, `tlsCertificate`.
    public var code: String
    /// Human-readable message.
    public var message: String

    public init(code: String, message: String) {
        self.code = code
        self.message = message
    }
}

/// An event emitted by the core.
public enum CoreEvent: Equatable, Sendable {
    case requestProgress(RequestProgress)
    case responseReceived(ResponseReceived)
    case requestFailed(RequestFailed)
}

private enum TypeKey: String, CodingKey { case type }

extension CoreCommand: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: TypeKey.self)
        switch try c.decode(String.self, forKey: .type) {
        case "sendRequest": self = .sendRequest(try SendRequest(from: decoder))
        case "cancelRequest": self = .cancelRequest(try CancelRequest(from: decoder))
        case let t: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown command '\(t)'")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: TypeKey.self)
        switch self {
        case .sendRequest(let p):
            try c.encode("sendRequest", forKey: .type)
            try p.encode(to: encoder)
        case .cancelRequest(let p):
            try c.encode("cancelRequest", forKey: .type)
            try p.encode(to: encoder)
        }
    }
}

extension CoreEvent: Codable {
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: TypeKey.self)
        switch try c.decode(String.self, forKey: .type) {
        case "requestProgress": self = .requestProgress(try RequestProgress(from: decoder))
        case "responseReceived": self = .responseReceived(try ResponseReceived(from: decoder))
        case "requestFailed": self = .requestFailed(try RequestFailed(from: decoder))
        case let t: throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown event '\(t)'")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: TypeKey.self)
        switch self {
        case .requestProgress(let p):
            try c.encode("requestProgress", forKey: .type)
            try p.encode(to: encoder)
        case .responseReceived(let p):
            try c.encode("responseReceived", forKey: .type)
            try p.encode(to: encoder)
        case .requestFailed(let p):
            try c.encode("requestFailed", forKey: .type)
            try p.encode(to: encoder)
        }
    }
}
