import Foundation
import SpeclyAuth
import SpeclyCore
import SpeclyHTTP

/// SSE and WebSocket streaming integration for ``AppModel``.
@MainActor
extension AppModel {
    /// True when the currently selected draft resolves to a `ws://` or `wss://` URL.
    var isCurrentRequestWebSocketURL: Bool {
        guard let draft = currentDraft else { return false }
        let url = draft.resolved(baseURL: baseURL).url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return url.hasPrefix("ws://") || url.hasPrefix("wss://")
    }

    /// True when the WebSocket workbench should be shown (either via protocol toggle or `ws://`/`wss://` URL).
    var isWebSocketActive: Bool {
        isWebSocketMode || isCurrentRequestWebSocketURL
    }

    /// Opens or closes the WebSocket workbench, prefilling the URL and headers from the active draft.
    func setWebSocketMode(_ enabled: Bool) {
        if enabled {
            syncWebSocketDraftContext()
        }
        withMotion(Motion.fast) {
            isWebSocketMode = enabled
        }
    }

    /// Syncs the WebSocket workbench URL and headers from the selected request draft when not connected.
    func syncWebSocketDraftContext() {
        guard !webSocketSession.status.isConnected, !webSocketSession.status.isConnecting else { return }
        guard let draft = currentDraft else { return }
        let resolved = draft.resolved(baseURL: baseURL)
        let candidate = resolved.url.trimmingCharacters(in: .whitespacesAndNewlines)
        if candidate.lowercased().hasPrefix("ws://") || candidate.lowercased().hasPrefix("wss://") {
            webSocketSession.url = candidate
        } else if candidate.lowercased().hasPrefix("https://") {
            webSocketSession.url = "wss://" + candidate.dropFirst("https://".count)
        } else if candidate.lowercased().hasPrefix("http://") {
            webSocketSession.url = "ws://" + candidate.dropFirst("http://".count)
        }
        webSocketSession.customHeaders = resolved.headers
    }

    /// Connects the WebSocket workbench using a resolved `ws://` / `wss://` request.
    func connectWebSocket(from request: ResolvedRequest) {
        withMotion(Motion.fast) {
            isWebSocketMode = true
        }
        let transportOptions = AppSettings.shared.transportOptions()
        let wsOptions = WebSocketOptions(
            connectTimeout: transportOptions.connectTimeout,
            allowInsecureTLS: transportOptions.allowInsecureTLS,
            userAgent: transportOptions.userAgent
        )
        webSocketSession.connect(url: request.url, headers: request.headers, options: wsOptions)
    }

    /// Returns true if a request explicitly requests `Accept: text/event-stream`.
    nonisolated static func requestsEventStream(_ request: ResolvedRequest) -> Bool {
        request.headers.first(named: "Accept")?.lowercased().contains("text/event-stream") ?? false
    }

    /// Returns true if HTTP response headers advertise `Content-Type: text/event-stream`.
    nonisolated static func isEventStreamHeaders(_ headers: [HTTPHeader]) -> Bool {
        headers.first(named: "Content-Type")?.lowercased().contains("text/event-stream") ?? false
    }

    /// Starts an explicit live SSE stream using `SSEClient` (no finite request timeout).
    func startSSEStream(
        _ request: ResolvedRequest,
        for id: String,
        cookieJar: CookieJar? = nil
    ) {
        var options = SSEOptions(from: AppSettings.shared.transportOptions())
        options.cookieJar = cookieJar
        let session = SSEStreamSession(request: request, options: options)
        responses[id] = .streaming(session)
        if id == selectedRequestID {
            withMotion(Motion.fast) {
                response = .streaming(session)
            }
        }
        session.start()
    }

    /// Cancels an active SSE stream on the selected request, if one is running.
    func cancelActiveSSEStream() {
        if case let .streaming(session) = response, session.status.isActive {
            session.disconnect()
        }
    }

    /// Hooks into live `AuthSession.send` transport events so any HTTP response returning
    /// `Content-Type: text/event-stream` automatically engages `SSEStreamView` on the first chunk.
    func handleStreamingTransportEvent(
        _ event: AuthEvent,
        for id: String,
        request: ResolvedRequest,
        startedAtNanos: UInt64,
        attached: AttachedSSEBox
    ) {
        guard case let .transport(transportEvent) = event else { return }
        switch transportEvent {
        case let .responseHead(status, headers):
            guard Self.isEventStreamHeaders(headers) else { return }
            let options = SSEOptions(from: AppSettings.shared.transportOptions())
            let session = SSEStreamSession(request: request, options: options)
            attached.set(session)
            session.attachOpened(status: status, headers: headers, startedAtNanos: startedAtNanos) { [weak self] in
                self?.cancelSend()
            }
            responses[id] = .streaming(session)
            if id == selectedRequestID {
                withMotion(Motion.fast) {
                    response = .streaming(session)
                }
            }

        case let .bodyChunk(data):
            attached.get()?.attachBodyChunk(data)

        default:
            break
        }
    }
}

/// Main-actor reference box tracking whether an in-flight HTTP send auto-engaged SSE streaming.
@MainActor
final class AttachedSSEBox {
    private var session: SSEStreamSession?
    func set(_ session: SSEStreamSession) { self.session = session }
    func get() -> SSEStreamSession? { session }
    var isEngaged: Bool { session != nil }
}
