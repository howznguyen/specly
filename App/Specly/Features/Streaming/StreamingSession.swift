import Foundation
import Observation
import SpeclyCore
import SpeclyHTTP

/// Live state for a single Server-Sent Events (`text/event-stream`) stream.
@MainActor
@Observable
final class SSEStreamSession {
    enum Status: Equatable, Sendable {
        case connecting
        case streaming
        case completed
        case disconnected
        case failed(String)

        var isActive: Bool {
            switch self {
            case .connecting, .streaming: true
            case .completed, .disconnected, .failed: false
            }
        }
    }

    struct EventRow: Identifiable, Equatable, Sendable {
        let id: UUID
        let index: Int
        let event: SSEEvent
        let receivedAt: Date
        let elapsedMs: Double
        let textDelta: String?
        let isDone: Bool

        var byteCount: Int { event.data.utf8.count }

        init(
            id: UUID = UUID(),
            index: Int,
            event: SSEEvent,
            receivedAt: Date,
            elapsedMs: Double
        ) {
            self.id = id
            self.index = index
            self.event = event
            self.receivedAt = receivedAt
            self.elapsedMs = elapsedMs
            let aiEvent = SSEParser.extractAIStreamEvent(from: event.data)
            switch aiEvent {
            case .delta(let text):
                self.textDelta = text
                self.isDone = false
            case .done:
                self.textDelta = nil
                self.isDone = true
            case nil:
                self.textDelta = nil
                self.isDone = false
            }
        }
    }

    var status: Status = .connecting
    var request: ResolvedRequest
    var options: SSEOptions
    var response: SSEStreamResponse?
    var events: [EventRow] = []
    var combinedText: String = ""
    var totalBytes: Int = 0
    var lastEventID: String?
    var elapsedMs: Double = 0
    var isDoneSentinelReceived: Bool = false

    private var streamTask: Task<Void, Never>?
    private var attachedParser = SSEParser()
    private var attachedOriginNanos: UInt64 = DispatchTime.now().uptimeNanoseconds
    private var attachedCancelHandler: (() -> Void)?

    var hasAIDeltas: Bool { !combinedText.isEmpty }

    init(request: ResolvedRequest, options: SSEOptions = .init()) {
        self.request = request
        self.options = options
    }

    // MARK: Standalone SSEClient lifecycle

    /// Starts streaming `request` via `SSEClient`.
    func start() {
        disconnect()
        status = .connecting
        response = nil
        events = []
        combinedText = ""
        totalBytes = 0
        elapsedMs = 0
        isDoneSentinelReceived = false

        let request = self.request
        let options = self.options
        let client = SSEClient()

        streamTask = Task { @MainActor [weak self] in
            let stream = client.stream(request, options: options)
            do {
                for try await item in stream {
                    guard let self, !Task.isCancelled else { return }
                    switch item {
                    case .opened(let head):
                        self.response = head
                        self.elapsedMs = head.ttfbMs
                        withMotion(Motion.fast) {
                            self.status = .streaming
                        }

                    case .event(let event, let receivedAt, let elapsedMs):
                        self.appendEvent(event, receivedAt: receivedAt, elapsedMs: elapsedMs)

                    case .completed(_, let totalBytes, let elapsedMs):
                        self.totalBytes = totalBytes
                        self.elapsedMs = elapsedMs
                        withMotion(Motion.fast) {
                            self.status = .completed
                        }
                    }
                }
                guard let self else { return }
                if self.status.isActive {
                    withMotion(Motion.fast) {
                        self.status = Task.isCancelled ? .disconnected : .completed
                    }
                }
            } catch {
                guard let self else { return }
                if Task.isCancelled {
                    withMotion(Motion.fast) { self.status = .disconnected }
                } else {
                    withMotion(Motion.fast) { self.status = .failed(error.localizedDescription) }
                }
            }
        }
    }

    /// Reconnects to the SSE endpoint, preserving `Last-Event-ID` when available.
    func reconnect() {
        if let lastEventID, !lastEventID.isEmpty {
            options.lastEventID = lastEventID
        }
        attachedCancelHandler = nil
        start()
    }

    /// Disconnects the active SSE stream cleanly.
    func disconnect() {
        streamTask?.cancel()
        streamTask = nil
        attachedCancelHandler?()
        attachedCancelHandler = nil
        if status.isActive {
            withMotion(Motion.fast) {
                status = .disconnected
            }
        }
    }

    /// Clears captured events and assembled text while keeping the connection state intact.
    func clear() {
        withMotion(Motion.fast) {
            events.removeAll()
            combinedText = ""
            totalBytes = 0
            isDoneSentinelReceived = false
        }
    }

    // MARK: Attached live HTTP auto-engage lifecycle

    /// Engages this session from an in-flight HTTP response whose `Content-Type` is `text/event-stream`.
    func attachOpened(
        status httpStatus: Int,
        headers: [HTTPHeader],
        startedAtNanos: UInt64,
        onCancel: @escaping () -> Void
    ) {
        attachedParser = SSEParser()
        attachedOriginNanos = startedAtNanos
        attachedCancelHandler = onCancel
        let ttfb = Double(DispatchTime.now().uptimeNanoseconds - startedAtNanos) / 1_000_000
        let sent = SentRequest(
            method: request.method,
            url: request.url,
            httpVersion: "HTTP/1.1",
            headers: request.headers,
            head: nil,
            body: Data()
        )
        self.response = SSEStreamResponse(
            status: httpStatus,
            reason: HTTPStatusText.phrase(httpStatus),
            httpVersion: "HTTP/1.1",
            headers: headers,
            ttfbMs: ttfb,
            remoteAddress: nil,
            sent: sent
        )
        self.elapsedMs = ttfb
        withMotion(Motion.fast) {
            self.status = .streaming
        }
    }

    /// Feeds raw wire bytes from an attached `NIOHTTPTransport` `.bodyChunk` into the live SSE parser.
    func attachBodyChunk(_ data: Data) {
        guard !data.isEmpty else { return }
        totalBytes += data.count
        let parsed = attachedParser.feed(data)
        let now = Date()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - attachedOriginNanos) / 1_000_000
        elapsedMs = elapsed
        for event in parsed {
            appendEvent(event, receivedAt: now, elapsedMs: elapsed)
        }
    }

    /// Completes an attached HTTP SSE stream cleanly.
    func finishAttached() {
        _ = attachedParser.finish()
        attachedCancelHandler = nil
        if status.isActive {
            withMotion(Motion.fast) {
                status = .completed
            }
        }
    }

    /// Marks an attached HTTP SSE stream as failed or disconnected.
    func failAttached(message: String, cancelled: Bool = false) {
        attachedCancelHandler = nil
        withMotion(Motion.fast) {
            status = cancelled ? .disconnected : .failed(message)
        }
    }

    // MARK: Formatting & Copy helpers

    /// Full raw SSE wire transcript for copying.
    var rawTranscript: String {
        events.map { row in
            var lines: [String] = []
            if let id = row.event.id { lines.append("id: \(id)") }
            if row.event.event != "message" { lines.append("event: \(row.event.event)") }
            for dataLine in row.event.data.split(separator: "\n", omittingEmptySubsequences: false) {
                lines.append("data: \(dataLine)")
            }
            return lines.joined(separator: "\n")
        }.joined(separator: "\n\n")
    }

    /// Combined text suitable for AI/LLM streams, falling back to joined raw data for non-LLM streams.
    var displayCombinedText: String {
        if !combinedText.isEmpty {
            return combinedText
        }
        return events
            .filter { !$0.isDone }
            .map(\.event.data)
            .joined(separator: "\n")
    }

    private func appendEvent(_ event: SSEEvent, receivedAt: Date, elapsedMs: Double) {
        let row = EventRow(
            index: events.count + 1,
            event: event,
            receivedAt: receivedAt,
            elapsedMs: elapsedMs
        )
        events.append(row)
        self.elapsedMs = elapsedMs
        if let id = event.id {
            self.lastEventID = id
        }
        if let delta = row.textDelta {
            self.combinedText += delta
        }
        if row.isDone {
            self.isDoneSentinelReceived = true
        }
    }
}

/// Live bidirectional WebSocket session backing `WebSocketPaneView`.
@MainActor
@Observable
final class WebSocketSession {
    enum Status: Equatable, Sendable {
        case disconnected
        case connecting
        case connected
        case failed(String)

        var isConnected: Bool { self == .connected }
        var isConnecting: Bool { self == .connecting }
    }

    var url: String = "ws://localhost:8080"
    var status: Status = .disconnected
    var handshake: WebSocketHandshake?
    var messages: [WebSocketMessage] = []
    var customHeaders: [HTTPHeader] = []
    var lastError: String?

    private var connection: WebSocketConnection?
    private var connectTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?

    /// Connects to `url` (or overrides `self.url` when provided).
    func connect(
        url overrideURL: String? = nil,
        headers: [HTTPHeader]? = nil,
        options: WebSocketOptions = .init()
    ) {
        if let overrideURL { self.url = overrideURL }
        if let headers { self.customHeaders = headers }
        let targetURL = self.url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetURL.isEmpty else { return }

        teardownTasks()
        lastError = nil
        handshake = nil
        withMotion(Motion.fast) {
            status = .connecting
        }

        let headersToSend = self.customHeaders
        let client = WebSocketClient()

        connectTask = Task { @MainActor [weak self] in
            do {
                let conn = try await client.connect(url: targetURL, headers: headersToSend, options: options)
                guard let self, !Task.isCancelled else {
                    _ = try? await conn.close()
                    return
                }
                self.connection = conn
                self.handshake = conn.handshake
                withMotion(Motion.fast) {
                    self.status = .connected
                }
                self.startReceiving(from: conn)
            } catch {
                guard let self else { return }
                if Task.isCancelled {
                    withMotion(Motion.fast) { self.status = .disconnected }
                } else {
                    let message = (error as? TransportError)?.message ?? error.localizedDescription
                    self.lastError = message
                    withMotion(Motion.fast) { self.status = .failed(message) }
                }
            }
        }
    }

    /// Cleanly disconnects the active WebSocket connection with normal closure (1000).
    func disconnect() {
        let active = connection
        connection = nil
        teardownTasks()
        withMotion(Motion.fast) {
            status = .disconnected
        }
        if let active {
            Task {
                if let closeMsg = try? await active.close(code: .normalClosure) {
                    await MainActor.run { [weak self] in
                        self?.messages.append(closeMsg)
                    }
                }
            }
        }
    }

    /// Sends a UTF-8 text message over the active WebSocket connection.
    func sendText(_ text: String) {
        guard let active = connection, status == .connected, !text.isEmpty else { return }
        Task { @MainActor [weak self] in
            do {
                let sent = try await active.sendText(text)
                withMotion(Motion.fast) {
                    self?.messages.append(sent)
                }
            } catch {
                let message = (error as? TransportError)?.message ?? error.localizedDescription
                self?.lastError = message
                withMotion(Motion.fast) {
                    self?.status = .failed(message)
                }
            }
        }
    }

    /// Sends a WebSocket ping frame to test liveness.
    func sendPing() {
        guard let active = connection, status == .connected else { return }
        Task { @MainActor [weak self] in
            do {
                let sent = try await active.sendPing()
                withMotion(Motion.fast) {
                    self?.messages.append(sent)
                }
            } catch {
                let message = (error as? TransportError)?.message ?? error.localizedDescription
                self?.lastError = message
            }
        }
    }

    /// Clears the message log.
    func clearMessages() {
        withMotion(Motion.fast) {
            messages.removeAll()
        }
    }

    private func startReceiving(from conn: WebSocketConnection) {
        receiveTask?.cancel()
        receiveTask = Task { @MainActor [weak self] in
            do {
                for try await message in conn.messages {
                    guard let self, !Task.isCancelled else { return }
                    withMotion(Motion.fast) {
                        self.messages.append(message)
                    }
                }
                guard let self, self.connection === conn else { return }
                self.connection = nil
                withMotion(Motion.fast) {
                    self.status = .disconnected
                }
            } catch {
                guard let self, self.connection === conn else { return }
                self.connection = nil
                if !Task.isCancelled {
                    let message = (error as? TransportError)?.message ?? error.localizedDescription
                    self.lastError = message
                    withMotion(Motion.fast) {
                        self.status = .failed(message)
                    }
                }
            }
        }
    }

    private func teardownTasks() {
        connectTask?.cancel()
        connectTask = nil
        receiveTask?.cancel()
        receiveTask = nil
    }
}
