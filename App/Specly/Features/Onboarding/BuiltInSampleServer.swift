import CryptoKit
import Foundation
import Network

/// Offline loopback HTTP + WebSocket + SSE + GraphQL server on `127.0.0.1` with an ephemeral port
/// (`0`) for the interactive onboarding tour and "Try sample API" playground.
///
/// Serves a clean OpenAPI 3.1 specification (`GET /openapi.json`) for "Acme Store Sample API" and
/// six endpoints covering Specly's core workflows completely offline:
/// - `GET /items`: 200 JSON matching the spec 100%.
/// - `GET /items/featured`: 200 JSON with two intentional mismatches (`price` is a string instead
///   of a number, and required `inStock` is missing).
/// - `POST /graphql`: GraphQL endpoint with full `__schema` introspection and live queries/mutations.
/// - `POST /ai/stream`: Chunked `text/event-stream` (OpenAI SSE delta format + `[DONE]`).
/// - `GET /ws`: RFC 6455 WebSocket bidirectional echo + welcome push (`ws://127.0.0.1:<port>/ws`).
/// - `POST /auth/token`: 200 JSON returning a demo token for trying Scripts & "Save as variable".
final class BuiltInSampleServer: @unchecked Sendable {
    static let shared = BuiltInSampleServer()

    enum ServerError: LocalizedError, Sendable {
        case listenerFailed(String)
        case cancelledBeforeReady
        case invalidPort

        var errorDescription: String? {
            switch self {
            case .listenerFailed(let message):
                String(localized: "Could not start the local sample server: \(message)")
            case .cancelledBeforeReady:
                String(localized: "The local sample server stopped before it became ready.")
            case .invalidPort:
                String(localized: "The local sample server did not receive a valid port.")
            }
        }
    }

    private let queue = DispatchQueue(label: "dev.specly.sample-server")
    private let lock = NSLock()
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var boundPort: UInt16?
    private var startContinuations: [CheckedContinuation<URL, Error>] = []
    private var starting = false

    init() {}

    deinit {
        stop()
    }

    /// Current base URL (`http://127.0.0.1:<port>`) if the server is running.
    var baseURL: URL? {
        lock.withLock {
            guard let port = boundPort else { return nil }
            return URL(string: "http://127.0.0.1:\(port)")
        }
    }

    /// Starts the loopback server if not already running and returns its `http://127.0.0.1:<port>` base URL.
    func start() async throws -> URL {
        if let existing = baseURL {
            return existing
        }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: ServerError.cancelledBeforeReady)
                    return
                }
                let action: (URL?, Bool) = self.lock.withLock {
                    if let port = self.boundPort, let url = URL(string: "http://127.0.0.1:\(port)") {
                        return (url, false)
                    }
                    self.startContinuations.append(continuation)
                    if self.starting {
                        return (nil, false)
                    }
                    self.starting = true
                    return (nil, true)
                }
                if let url = action.0 {
                    continuation.resume(returning: url)
                    return
                }
                if action.1 {
                    self.startListenerOnQueue()
                }
            }
        }
    }

    /// Stops the listener and closes any active connections so no loopback socket remains open.
    func stop() {
        let state: (NWListener?, [NWConnection], [CheckedContinuation<URL, Error>]) = lock.withLock {
            let oldListener = listener
            let oldConnections = Array(connections.values)
            let pending = startContinuations
            listener = nil
            connections.removeAll()
            boundPort = nil
            startContinuations.removeAll()
            starting = false
            return (oldListener, oldConnections, pending)
        }
        state.0?.stateUpdateHandler = nil
        state.0?.newConnectionHandler = nil
        state.0?.cancel()
        for connection in state.1 {
            connection.stateUpdateHandler = nil
            connection.cancel()
        }
        for continuation in state.2 {
            continuation.resume(throwing: ServerError.cancelledBeforeReady)
        }
    }

    // MARK: Listener lifecycle (queue-confined)

    private func startListenerOnQueue() {
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
            let newListener = try NWListener(using: parameters)
            lock.withLock { listener = newListener }

            newListener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    guard let rawPort = newListener.port?.rawValue, rawPort > 0,
                          let url = URL(string: "http://127.0.0.1:\(rawPort)") else {
                        self.failStartupOnQueue(ServerError.invalidPort)
                        return
                    }
                    self.finishStartupOnQueue(port: rawPort, url: url)
                case .failed(let error):
                    self.failStartupOnQueue(ServerError.listenerFailed(error.localizedDescription))
                case .cancelled:
                    self.failStartupOnQueue(ServerError.cancelledBeforeReady)
                default:
                    break
                }
            }

            newListener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }

            newListener.start(queue: queue)
        } catch {
            failStartupOnQueue(ServerError.listenerFailed(error.localizedDescription))
        }
    }

    private func finishStartupOnQueue(port: UInt16, url: URL) {
        let waiters: [CheckedContinuation<URL, Error>] = lock.withLock {
            boundPort = port
            starting = false
            let list = startContinuations
            startContinuations.removeAll()
            return list
        }
        for continuation in waiters {
            continuation.resume(returning: url)
        }
    }

    private func failStartupOnQueue(_ error: Error) {
        let state: (NWListener?, [CheckedContinuation<URL, Error>]) = lock.withLock {
            let old = listener
            listener = nil
            boundPort = nil
            starting = false
            let list = startContinuations
            startContinuations.removeAll()
            return (old, list)
        }
        state.0?.stateUpdateHandler = nil
        state.0?.newConnectionHandler = nil
        state.0?.cancel()
        for continuation in state.1 {
            continuation.resume(throwing: error)
        }
    }

    // MARK: Connection handling

    private func accept(_ connection: NWConnection) {
        let id = ObjectIdentifier(connection)
        lock.withLock { connections[id] = connection }
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                self?.removeConnection(id)
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveRequest(on: connection, id: id, buffer: Data())
    }

    private func removeConnection(_ id: ObjectIdentifier) {
        _ = lock.withLock { connections.removeValue(forKey: id) }
    }

    private func receiveRequest(on connection: NWConnection, id: ObjectIdentifier, buffer: Data) {
        let maxRequestBytes = 262_144
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                self.close(connection, id: id)
                return
            }
            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }
            if accumulated.count > maxRequestBytes {
                self.sendResponse(Self.jsonResponse(status: 413, reason: "Payload Too Large", body: Data("{\"error\":\"payload_too_large\"}".utf8)), on: connection, id: id)
                return
            }
            if let request = Self.parseHTTPRequest(from: accumulated) {
                let port = self.lock.withLock { self.boundPort } ?? 0
                if request.headers["upgrade"]?.lowercased() == "websocket",
                   let wsKey = request.headers["sec-websocket-key"] {
                    self.startWebSocket(on: connection, id: id, key: wsKey, leftover: request.trailing)
                    return
                }
                if request.path == "/ai/stream", request.method == "POST" || request.method == "GET" {
                    self.streamAISSE(on: connection, id: id)
                    return
                }
                let response = Self.route(request: request, port: port)
                self.sendResponse(response, on: connection, id: id)
                return
            }
            if isComplete {
                self.close(connection, id: id)
                return
            }
            self.receiveRequest(on: connection, id: id, buffer: accumulated)
        }
    }

    private func sendResponse(_ data: Data, on connection: NWConnection, id: ObjectIdentifier) {
        connection.send(content: data, isComplete: true, completion: .contentProcessed { [weak self] _ in
            self?.close(connection, id: id)
        })
    }

    private func close(_ connection: NWConnection, id: ObjectIdentifier) {
        removeConnection(id)
        connection.stateUpdateHandler = nil
        connection.cancel()
    }

    // MARK: Live SSE Streaming (`POST /ai/stream`)

    private func streamAISSE(on connection: NWConnection, id: ObjectIdentifier) {
        let header = [
            "HTTP/1.1 200 OK",
            "Content-Type: text/event-stream; charset=utf-8",
            "Cache-Control: no-cache",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")

        let tokens = [
            "Specly ", "streams ", "SSE ", "tokens ", "live ", "over ",
            "SwiftNIO — ", "zero ", "buffering, ", "native ", "macOS ",
            "speed, ", "and ", "built-in ", "OpenAPI ", "checks!",
        ]

        connection.send(content: Data(header.utf8), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else {
                self?.close(connection, id: id)
                return
            }
            self.sendSSEToken(index: 0, tokens: tokens, on: connection, id: id)
        })
    }

    private func sendSSEToken(index: Int, tokens: [String], on connection: NWConnection, id: ObjectIdentifier) {
        let stillAlive = lock.withLock { connections[id] != nil }
        guard stillAlive else { return }

        if index >= tokens.count {
            let done = Data("data: [DONE]\n\n".utf8)
            connection.send(content: done, isComplete: true, completion: .contentProcessed { [weak self] _ in
                self?.close(connection, id: id)
            })
            return
        }

        let payload = Self.compactJSON([
            "id": "chatcmpl-\(index + 1)",
            "object": "chat.completion.chunk",
            "choices": [
                ["index": 0, "delta": ["content": tokens[index]]],
            ],
        ])
        let frame = "id: \(index + 1)\nevent: message\ndata: \(payload)\n\n"
        connection.send(content: Data(frame.utf8), completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else {
                self?.close(connection, id: id)
                return
            }
            self.queue.asyncAfter(deadline: .now() + .milliseconds(85)) { [weak self] in
                self?.sendSSEToken(index: index + 1, tokens: tokens, on: connection, id: id)
            }
        })
    }

    // MARK: Live RFC 6455 WebSocket (`GET /ws`)

    private func startWebSocket(on connection: NWConnection, id: ObjectIdentifier, key: String, leftover: Data) {
        let guid = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data((key + guid).utf8))
        let accept = Data(digest).base64EncodedString()
        let handshake = [
            "HTTP/1.1 101 Switching Protocols",
            "Upgrade: websocket",
            "Connection: Upgrade",
            "Sec-WebSocket-Accept: \(accept)",
            "",
            "",
        ].joined(separator: "\r\n")

        let welcome = Self.compactJSON([
            "event": "connected",
            "server": "Acme Store Built-in WebSocket",
            "hint": "Send any JSON or text frame to see a live echo",
        ])
        var initial = Data(handshake.utf8)
        initial.append(Self.wsFrame(opcode: 0x1, payload: Data(welcome.utf8)))

        connection.send(content: initial, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil else {
                self?.close(connection, id: id)
                return
            }
            self.readWebSocketFrames(on: connection, id: id, buffer: leftover)
        })
    }

    private func readWebSocketFrames(on connection: NWConnection, id: ObjectIdentifier, buffer: Data) {
        var working = buffer
        while let frame = Self.popWebSocketFrame(from: &working) {
            switch frame.opcode {
            case 0x8: // Close
                let closeFrame = Self.wsFrame(opcode: 0x8, payload: Data())
                connection.send(content: closeFrame, isComplete: true, completion: .contentProcessed { [weak self] _ in
                    self?.close(connection, id: id)
                })
                return
            case 0x9: // Ping -> Pong
                connection.send(content: Self.wsFrame(opcode: 0xA, payload: frame.payload), completion: .contentProcessed { _ in })
            case 0x1: // Text -> JSON echo
                let text = String(data: frame.payload, encoding: .utf8) ?? ""
                let reply = Self.compactJSON([
                    "echo": text,
                    "bytes": frame.payload.count,
                    "server": "Specly Playground",
                ])
                connection.send(content: Self.wsFrame(opcode: 0x1, payload: Data(reply.utf8)), completion: .contentProcessed { _ in })
            case 0x2: // Binary echo
                connection.send(content: Self.wsFrame(opcode: 0x2, payload: frame.payload), completion: .contentProcessed { _ in })
            default:
                break
            }
        }

        let remaining = working
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                self.close(connection, id: id)
                return
            }
            var next = remaining
            if let data, !data.isEmpty {
                next.append(data)
            }
            if isComplete && next.isEmpty {
                self.close(connection, id: id)
                return
            }
            self.readWebSocketFrames(on: connection, id: id, buffer: next)
        }
    }

    private struct WSFrame {
        let opcode: UInt8
        let payload: Data
    }

    private static func popWebSocketFrame(from buffer: inout Data) -> WSFrame? {
        guard buffer.count >= 2 else { return nil }
        let b0 = buffer[buffer.startIndex]
        let b1 = buffer[buffer.startIndex + 1]
        let opcode = b0 & 0x0F
        let masked = (b1 & 0x80) != 0
        var length = Int(b1 & 0x7F)
        var offset = 2

        if length == 126 {
            guard buffer.count >= offset + 2 else { return nil }
            length = Int(buffer[buffer.startIndex + offset]) << 8 | Int(buffer[buffer.startIndex + offset + 1])
            offset += 2
        } else if length == 127 {
            guard buffer.count >= offset + 8 else { return nil }
            var len64: UInt64 = 0
            for i in 0..<8 {
                len64 = (len64 << 8) | UInt64(buffer[buffer.startIndex + offset + i])
            }
            length = Int(min(len64, 1_048_576))
            offset += 8
        }

        let maskLen = masked ? 4 : 0
        guard buffer.count >= offset + maskLen + length else { return nil }

        let maskStart = buffer.startIndex + offset
        let payloadStart = maskStart + maskLen
        var payload = Data(buffer[payloadStart..<(payloadStart + length)])
        if masked {
            let maskBytes = Array(buffer[maskStart..<(maskStart + 4)])
            for i in 0..<payload.count {
                payload[i] ^= maskBytes[i & 3]
            }
        }
        buffer.removeFirst(offset + maskLen + length)
        return WSFrame(opcode: opcode, payload: payload)
    }

    private static func wsFrame(opcode: UInt8, payload: Data) -> Data {
        var out = Data()
        out.append(0x80 | (opcode & 0x0F))
        let count = payload.count
        if count < 126 {
            out.append(UInt8(count))
        } else if count < 65_536 {
            out.append(126)
            out.append(UInt8((count >> 8) & 0xFF))
            out.append(UInt8(count & 0xFF))
        } else {
            out.append(127)
            let len64 = UInt64(count)
            for shift in stride(from: 56, through: 0, by: -8) {
                out.append(UInt8((len64 >> shift) & 0xFF))
            }
        }
        out.append(payload)
        return out
    }

    // MARK: HTTP parsing & routing

    struct ParsedRequest: Sendable {
        let method: String
        let path: String
        let headers: [String: String]
        let body: Data
        let trailing: Data
    }

    static func parseHTTPRequest(from data: Data) -> ParsedRequest? {
        let separator = Data([0x0D, 0x0A, 0x0D, 0x0A])
        guard let range = data.range(of: separator) else { return nil }
        let headerData = data[..<range.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        var contentLength = 0
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
            if name == "content-length" {
                contentLength = max(0, Int(value) ?? 0)
            }
        }
        let bodyByteCount = data.distance(from: range.upperBound, to: data.endIndex)
        guard bodyByteCount >= contentLength else { return nil }

        let bodyEnd = data.index(range.upperBound, offsetBy: contentLength)
        let body = Data(data[range.upperBound..<bodyEnd])
        let trailing = Data(data[bodyEnd..<data.endIndex])

        let method = String(parts[0]).uppercased()
        let target = String(parts[1])
        let path = target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
        return ParsedRequest(method: method, path: path, headers: headers, body: body, trailing: trailing)
    }

    static func route(request: ParsedRequest, port: UInt16) -> Data {
        let isHead = request.method == "HEAD"
        let effectiveMethod = isHead ? "GET" : request.method

        switch (effectiveMethod, request.path) {
        case ("GET", "/"):
            let body = encodeJSON([
                "name": "Acme Store Sample API",
                "spec": "http://127.0.0.1:\(port)/openapi.json",
                "graphql": "http://127.0.0.1:\(port)/graphql",
                "sse": "http://127.0.0.1:\(port)/ai/stream",
                "websocket": "ws://127.0.0.1:\(port)/ws",
            ])
            return jsonResponse(status: 200, reason: "OK", body: isHead ? Data() : body, contentLengthOverride: body.count)

        case ("GET", "/openapi.json"):
            let body = openAPISpecData(port: port)
            return jsonResponse(status: 200, reason: "OK", body: isHead ? Data() : body, contentLengthOverride: body.count)

        case ("GET", "/items"):
            let body = itemsPayloadData
            return jsonResponse(status: 200, reason: "OK", body: isHead ? Data() : body, contentLengthOverride: body.count)

        case ("GET", "/items/featured"):
            let body = featuredItemDriftingPayloadData
            return jsonResponse(status: 200, reason: "OK", body: isHead ? Data() : body, contentLengthOverride: body.count)

        case ("POST", "/auth/token"):
            let body = tokenPayloadData
            return jsonResponse(status: 200, reason: "OK", body: body)

        case ("POST", "/graphql"):
            return handleGraphQL(body: request.body)

        default:
            let body = encodeJSON([
                "error": "not_found",
                "path": request.path,
            ])
            return jsonResponse(status: 404, reason: "Not Found", body: isHead ? Data() : body, contentLengthOverride: body.count)
        }
    }

    private static func handleGraphQL(body: Data) -> Data {
        guard let obj = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else {
            return jsonResponse(status: 400, reason: "Bad Request", body: encodeJSON(["errors": [["message": "Invalid GraphQL JSON payload"]]]))
        }
        let query = (obj["query"] as? String) ?? ""
        let variables = (obj["variables"] as? [String: Any]) ?? [:]

        if query.contains("__schema") {
            return jsonResponse(status: 200, reason: "OK", body: graphQLIntrospectionPayloadData)
        }
        if query.contains("addItem") {
            let name = (variables["name"] as? String) ?? "Handcrafted Mug"
            let price = (variables["price"] as? Double) ?? 28.0
            let data = encodeJSON([
                "data": [
                    "addItem": [
                        "id": "sku_10",
                        "name": name,
                        "price": price,
                        "currency": "USD",
                        "inStock": true,
                    ],
                ],
            ])
            return jsonResponse(status: 200, reason: "OK", body: data)
        }
        if query.contains("viewer") {
            let data = encodeJSON([
                "data": [
                    "viewer": [
                        "id": "usr_42",
                        "name": "Nguyen An",
                        "role": "admin",
                    ],
                ],
            ])
            return jsonResponse(status: 200, reason: "OK", body: data)
        }
        if query.contains("featuredItem") {
            let data = encodeJSON([
                "data": [
                    "featuredItem": [
                        "id": "sku_09",
                        "name": "Cast Iron Teapot",
                        "price": 29.0,
                        "currency": "USD",
                        "inStock": true,
                    ],
                ],
            ])
            return jsonResponse(status: 200, reason: "OK", body: data)
        }
        let data = encodeJSON([
            "data": [
                "items": [
                    ["id": "sku_01", "name": "Ceramic Pour-Over", "price": 34.5, "currency": "USD", "inStock": true],
                    ["id": "sku_02", "name": "Linen Apron", "price": 48.0, "currency": "USD", "inStock": true],
                    ["id": "sku_03", "name": "Brass Kettle", "price": 92.0, "currency": "USD", "inStock": false],
                ],
            ],
        ])
        return jsonResponse(status: 200, reason: "OK", body: data)
    }

    private static func jsonResponse(status: Int, reason: String, body: Data, contentLengthOverride: Int? = nil) -> Data {
        let length = contentLengthOverride ?? body.count
        let head = [
            "HTTP/1.1 \(status) \(reason)",
            "Content-Type: application/json; charset=utf-8",
            "Content-Length: \(length)",
            "Cache-Control: no-store",
            "Connection: close",
            "",
            "",
        ].joined(separator: "\r\n")
        var out = Data(head.utf8)
        out.append(body)
        return out
    }

    // MARK: Sample payloads and OpenAPI 3.1 document

    /// Clean OpenAPI 3.1.0 document for the offline sample API (REST, GraphQL, SSE, WebSocket, Auth).
    static func openAPISpecData(port: UInt16) -> Data {
        let baseURL = "http://127.0.0.1:\(port)"
        let document: [String: Any] = [
            "openapi": "3.1.0",
            "info": [
                "title": "Acme Store Sample API",
                "version": "1.0.0",
                "description": "Built-in offline loopback playground for OpenAPI validation, GraphQL introspection, AI SSE streaming, WebSocket echo, and Pre/Post scripts.",
            ],
            "servers": [
                ["url": baseURL, "description": "Local offline sample server"],
            ],
            "tags": [
                ["name": "Catalog", "description": "Storefront catalog items (OpenAPI spec checks)"],
                ["name": "GraphQL", "description": "Built-in GraphQL endpoint with live __schema introspection"],
                ["name": "Streaming", "description": "Server-Sent Events (SSE) and WebSocket echo"],
                ["name": "Auth", "description": "Demo token issuance for Scripts & Captures"],
            ],
            "paths": [
                "/items": [
                    "get": [
                        "tags": ["Catalog"],
                        "summary": "List store items",
                        "operationId": "listItems",
                        "responses": [
                            "200": [
                                "description": "Catalog items matching the ItemList schema",
                                "content": [
                                    "application/json": [
                                        "schema": ["$ref": "#/components/schemas/ItemList"],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
                "/items/featured": [
                    "get": [
                        "tags": ["Catalog"],
                        "summary": "Get featured item",
                        "operationId": "getFeaturedItem",
                        "responses": [
                            "200": [
                                "description": "Featured store item",
                                "content": [
                                    "application/json": [
                                        "schema": ["$ref": "#/components/schemas/Item"],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
                "/graphql": [
                    "post": [
                        "tags": ["GraphQL"],
                        "summary": "Query store GraphQL API",
                        "operationId": "queryGraphQL",
                        "requestBody": [
                            "required": true,
                            "content": [
                                "application/json": [
                                    "schema": ["type": "object"],
                                    "example": [
                                        "query": "query ListItems {\n  items {\n    id\n    name\n    price\n    inStock\n  }\n}",
                                    ],
                                ],
                            ],
                        ],
                        "responses": [
                            "200": [
                                "description": "GraphQL execution result",
                                "content": [
                                    "application/json": [
                                        "schema": ["type": "object"],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
                "/ai/stream": [
                    "post": [
                        "tags": ["Streaming"],
                        "summary": "Stream AI tokens (SSE)",
                        "operationId": "streamAITokens",
                        "parameters": [
                            [
                                "name": "Accept",
                                "in": "header",
                                "required": false,
                                "schema": ["type": "string", "default": "text/event-stream"],
                            ],
                        ],
                        "requestBody": [
                            "required": false,
                            "content": [
                                "application/json": [
                                    "schema": ["type": "object"],
                                    "example": [
                                        "model": "specly-demo",
                                        "stream": true,
                                        "prompt": "Summarize Specly",
                                    ],
                                ],
                            ],
                        ],
                        "responses": [
                            "200": [
                                "description": "Server-Sent Events token stream",
                            ],
                        ],
                    ],
                ],
                "/ws": [
                    "get": [
                        "tags": ["Streaming"],
                        "summary": "WebSocket echo",
                        "operationId": "webSocketEcho",
                        "responses": [
                            "101": [
                                "description": "Switching Protocols (switch Request toggle to WS)",
                            ],
                        ],
                    ],
                ],
                "/auth/token": [
                    "post": [
                        "tags": ["Auth"],
                        "summary": "Issue demo access token",
                        "operationId": "issueDemoToken",
                        "requestBody": [
                            "required": false,
                            "content": [
                                "application/json": [
                                    "schema": ["$ref": "#/components/schemas/TokenRequest"],
                                    "example": [
                                        "clientId": "acme-demo",
                                        "scope": "catalog:read",
                                    ],
                                ],
                            ],
                        ],
                        "responses": [
                            "200": [
                                "description": "Demo bearer token",
                                "content": [
                                    "application/json": [
                                        "schema": ["$ref": "#/components/schemas/TokenResponse"],
                                    ],
                                ],
                            ],
                        ],
                    ],
                ],
            ],
            "components": [
                "schemas": [
                    "Item": [
                        "type": "object",
                        "required": ["id", "name", "price", "currency", "inStock"],
                        "properties": [
                            "id": ["type": "string"],
                            "name": ["type": "string"],
                            "price": ["type": "number"],
                            "currency": ["type": "string"],
                            "inStock": ["type": "boolean"],
                        ],
                    ],
                    "ItemList": [
                        "type": "object",
                        "required": ["items", "total"],
                        "properties": [
                            "items": [
                                "type": "array",
                                "items": ["$ref": "#/components/schemas/Item"],
                            ],
                            "total": ["type": "integer"],
                        ],
                    ],
                    "TokenRequest": [
                        "type": "object",
                        "properties": [
                            "clientId": ["type": "string", "example": "acme-demo"],
                            "scope": ["type": "string", "example": "catalog:read"],
                        ],
                    ],
                    "TokenResponse": [
                        "type": "object",
                        "required": ["accessToken", "tokenType", "expiresIn"],
                        "properties": [
                            "accessToken": ["type": "string"],
                            "tokenType": ["type": "string"],
                            "expiresIn": ["type": "integer"],
                        ],
                    ],
                ],
            ],
        ]
        return encodeJSON(document)
    }

    /// `POST /graphql` `__schema` introspection payload for live Schema Explorer.
    private static let graphQLIntrospectionPayloadData: Data = Data("""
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
              "description": "Acme Store GraphQL queries",
              "fields": [
                {
                  "name": "items",
                  "description": "List all storefront catalog items",
                  "args": [
                    { "name": "limit", "description": "Maximum number of items", "type": { "kind": "SCALAR", "name": "Int", "ofType": null }, "defaultValue": "10" }
                  ],
                  "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "LIST", "name": null, "ofType": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "OBJECT", "name": "Item", "ofType": null } } } },
                  "isDeprecated": false,
                  "deprecationReason": null
                },
                {
                  "name": "featuredItem",
                  "description": "Current featured catalog item",
                  "args": [],
                  "type": { "kind": "OBJECT", "name": "Item", "ofType": null },
                  "isDeprecated": false,
                  "deprecationReason": null
                },
                {
                  "name": "viewer",
                  "description": "Signed-in demo user profile",
                  "args": [],
                  "type": { "kind": "OBJECT", "name": "User", "ofType": null },
                  "isDeprecated": false,
                  "deprecationReason": null
                }
              ],
              "inputFields": null,
              "interfaces": [],
              "enumValues": null,
              "possibleTypes": null
            },
            {
              "kind": "OBJECT",
              "name": "Mutation",
              "description": "Acme Store GraphQL mutations",
              "fields": [
                {
                  "name": "addItem",
                  "description": "Create a demo storefront item",
                  "args": [
                    { "name": "name", "description": "Item title", "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "SCALAR", "name": "String", "ofType": null } }, "defaultValue": null },
                    { "name": "price", "description": "Price in USD", "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "SCALAR", "name": "Float", "ofType": null } }, "defaultValue": null }
                  ],
                  "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "OBJECT", "name": "Item", "ofType": null } },
                  "isDeprecated": false,
                  "deprecationReason": null
                }
              ],
              "inputFields": null,
              "interfaces": [],
              "enumValues": null,
              "possibleTypes": null
            },
            {
              "kind": "OBJECT",
              "name": "Item",
              "description": "A storefront product",
              "fields": [
                { "name": "id", "description": null, "args": [], "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "SCALAR", "name": "ID", "ofType": null } }, "isDeprecated": false, "deprecationReason": null },
                { "name": "name", "description": null, "args": [], "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "SCALAR", "name": "String", "ofType": null } }, "isDeprecated": false, "deprecationReason": null },
                { "name": "price", "description": null, "args": [], "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "SCALAR", "name": "Float", "ofType": null } }, "isDeprecated": false, "deprecationReason": null },
                { "name": "currency", "description": null, "args": [], "type": { "kind": "SCALAR", "name": "String", "ofType": null }, "isDeprecated": false, "deprecationReason": null },
                { "name": "inStock", "description": null, "args": [], "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "SCALAR", "name": "Boolean", "ofType": null } }, "isDeprecated": false, "deprecationReason": null }
              ],
              "inputFields": null,
              "interfaces": [],
              "enumValues": null,
              "possibleTypes": null
            },
            {
              "kind": "OBJECT",
              "name": "User",
              "description": "Demo account",
              "fields": [
                { "name": "id", "description": null, "args": [], "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "SCALAR", "name": "ID", "ofType": null } }, "isDeprecated": false, "deprecationReason": null },
                { "name": "name", "description": null, "args": [], "type": { "kind": "NON_NULL", "name": null, "ofType": { "kind": "SCALAR", "name": "String", "ofType": null } }, "isDeprecated": false, "deprecationReason": null },
                { "name": "role", "description": null, "args": [], "type": { "kind": "SCALAR", "name": "String", "ofType": null }, "isDeprecated": false, "deprecationReason": null }
              ],
              "inputFields": null,
              "interfaces": [],
              "enumValues": null,
              "possibleTypes": null
            },
            { "kind": "SCALAR", "name": "ID", "description": null, "fields": null, "inputFields": null, "interfaces": null, "enumValues": null, "possibleTypes": null },
            { "kind": "SCALAR", "name": "String", "description": null, "fields": null, "inputFields": null, "interfaces": null, "enumValues": null, "possibleTypes": null },
            { "kind": "SCALAR", "name": "Int", "description": null, "fields": null, "inputFields": null, "interfaces": null, "enumValues": null, "possibleTypes": null },
            { "kind": "SCALAR", "name": "Float", "description": null, "fields": null, "inputFields": null, "interfaces": null, "enumValues": null, "possibleTypes": null },
            { "kind": "SCALAR", "name": "Boolean", "description": null, "fields": null, "inputFields": null, "interfaces": null, "enumValues": null, "possibleTypes": null }
          ]
        }
      }
    }
    """.utf8)

    /// `GET /items`: 100% compliant with `#/components/schemas/ItemList`.
    private static let itemsPayloadData: Data = Data("""
    {
      "items": [
        {
          "id": "sku_01",
          "name": "Ceramic Pour-Over",
          "price": 34.5,
          "currency": "USD",
          "inStock": true
        },
        {
          "id": "sku_02",
          "name": "Linen Apron",
          "price": 48.0,
          "currency": "USD",
          "inStock": true
        },
        {
          "id": "sku_03",
          "name": "Brass Kettle",
          "price": 92.0,
          "currency": "USD",
          "inStock": false
        }
      ],
      "total": 3
    }
    """.utf8)

    /// `GET /items/featured`: intentionally drifts on 2 fields (`price` is a string instead of a
    /// number, and required `inStock` is omitted) so Specly immediately catches 2 real mismatches.
    private static let featuredItemDriftingPayloadData: Data = Data("""
    {
      "id": "sku_09",
      "name": "Cast Iron Teapot",
      "price": "29.00",
      "currency": "USD"
    }
    """.utf8)

    /// `POST /auth/token`: demo token response for trying "Save as variable" & Scripts.
    private static let tokenPayloadData: Data = Data("""
    {
      "accessToken": "demo_tok_9f3a7c2e8b14",
      "tokenType": "Bearer",
      "expiresIn": 3600
    }
    """.utf8)

    private static func encodeJSON(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .prettyPrinted])) ?? Data("{}".utf8)
    }

    private static func compactJSON(_ object: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
