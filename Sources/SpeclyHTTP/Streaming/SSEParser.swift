import Foundation

/// A single Server-Sent Event parsed according to the WHATWG EventSource specification.
public struct SSEEvent: Equatable, Hashable, Sendable, Codable {
    /// Event type (`event:` field). Defaults to `"message"` when omitted or empty.
    public var event: String
    /// Event payload (`data:` fields joined by `"\n"`).
    public var data: String
    /// Last event ID (`id:` field), if one has been received on this stream.
    public var id: String?
    /// Reconnection delay in milliseconds (`retry:` field), if specified for this event.
    public var retry: Int?

    public init(event: String = "message", data: String, id: String? = nil, retry: Int? = nil) {
        self.event = event
        self.data = data
        self.id = id
        self.retry = retry
    }
}

/// High-level semantic event extracted from an AI/LLM SSE `data:` payload.
public enum SSEAIStreamEvent: Equatable, Hashable, Sendable {
    /// Incremental text chunk (e.g. OpenAI `choices[0].delta.content` or Anthropic `delta.text`).
    case delta(String)
    /// Explicit end-of-stream marker (e.g. `[DONE]` or Anthropic `message_stop`).
    case done
}

/// Extracts an incremental text delta from an AI/LLM SSE `data:` payload.
///
/// Recognizes:
/// - OpenAI Chat Completions (`choices[0].delta.content`)
/// - OpenAI Responses API (`type == "response.output_text.delta"`, `delta`)
/// - OpenAI legacy Completions (`choices[0].text`)
/// - Anthropic Messages (`delta.text`)
/// - Gemini SSE (`candidates[0].content.parts[0].text`)
/// - `[DONE]` sentinel (returns `nil`)
public func extractStreamingTextDelta(from data: String) -> String? {
    SSEParser.extractStreamingTextDelta(from: data)
}

/// Incremental, pure-Swift WHATWG EventSource (`text/event-stream`) parser.
///
/// Safe across arbitrary TCP / chunk boundaries, including multi-byte UTF-8 sequences and
/// `\r\n` line endings split across separate chunks. Cross-platform (macOS + Linux).
public struct SSEParser: Sendable {
    /// The most recent `id:` value accepted on the stream (persists across events per WHATWG).
    public private(set) var lastEventID: String?
    /// The most recent valid `retry:` value in milliseconds accepted on the stream.
    public private(set) var retryMs: Int?

    // Raw byte buffering so multi-byte UTF-8 characters split across chunks decode losslessly.
    private var lineBuffer: [UInt8] = []
    private var pendingCR = false

    // Leading UTF-8 BOM (0xEF 0xBB 0xBF) detection across arbitrary chunk splits.
    private var bomChecked = false
    private var bomBuffer: [UInt8] = []

    // Current in-progress event fields.
    private var dataLines: [String] = []
    private var eventType: String?
    private var eventRetry: Int?

    private static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]

    public init() {}

    /// Feeds raw bytes from the wire and returns any complete events emitted by this chunk.
    @discardableResult
    public mutating func feed(_ data: Data) -> [SSEEvent] {
        feedBytes(data)
    }

    /// Feeds any sequence of UTF-8 bytes and returns any complete events emitted by this chunk.
    @discardableResult
    public mutating func feed<S: Sequence>(_ bytes: S) -> [SSEEvent] where S.Element == UInt8 {
        feedBytes(bytes)
    }

    /// Feeds a Swift string (encoded as UTF-8) and returns any complete events emitted.
    @discardableResult
    public mutating func feed(_ string: String) -> [SSEEvent] {
        feedBytes(string.utf8)
    }

    /// Signals EOF on the stream.
    ///
    /// Per the WHATWG EventSource specification, any incomplete trailing event that was not
    /// terminated by a blank line is discarded at EOF.
    @discardableResult
    public mutating func finish() -> [SSEEvent] {
        if !bomChecked && !bomBuffer.isEmpty {
            let leftover = bomBuffer
            bomBuffer.removeAll(keepingCapacity: false)
            bomChecked = true
            _ = feedBytes(leftover)
        }
        lineBuffer.removeAll(keepingCapacity: false)
        pendingCR = false
        dataLines.removeAll(keepingCapacity: false)
        eventType = nil
        eventRetry = nil
        return []
    }

    // MARK: AI / LLM stream helpers

    /// Parses an AI/LLM SSE payload into either a text `.delta(String)` or a `.done` sentinel.
    public static func extractAIStreamEvent(from data: String) -> SSEAIStreamEvent? {
        let trimmed = data.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed == "[DONE]" { return .done }
        guard trimmed.first == "{",
              let raw = trimmed.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] else {
            return nil
        }

        // OpenAI Chat Completions: { "choices": [{ "delta": { "content": "..." } }] }
        // Also OpenAI legacy Completions: { "choices": [{ "text": "..." }] }
        if let choices = object["choices"] as? [[String: Any]], let first = choices.first {
            if let delta = first["delta"] as? [String: Any], let content = delta["content"] as? String {
                return content.isEmpty ? nil : .delta(content)
            }
            if let text = first["text"] as? String {
                return text.isEmpty ? nil : .delta(text)
            }
        }

        // Anthropic Messages API: { "type": "content_block_delta", "delta": { "type": "text_delta", "text": "..." } }
        if let type = object["type"] as? String {
            if type == "message_stop" || type == "response.completed" {
                return .done
            }
            // OpenAI Responses API: { "type": "response.output_text.delta", "delta": "..." }
            if type == "response.output_text.delta", let delta = object["delta"] as? String {
                return delta.isEmpty ? nil : .delta(delta)
            }
        }
        if let delta = object["delta"] as? [String: Any], let text = delta["text"] as? String {
            return text.isEmpty ? nil : .delta(text)
        }

        // Gemini SSE: { "candidates": [{ "content": { "parts": [{ "text": "..." }] } }] }
        if let candidates = object["candidates"] as? [[String: Any]],
           let first = candidates.first,
           let content = first["content"] as? [String: Any],
           let parts = content["parts"] as? [[String: Any]],
           let firstPart = parts.first,
           let text = firstPart["text"] as? String {
            return text.isEmpty ? nil : .delta(text)
        }

        return nil
    }

    /// Convenience wrapper returning only incremental text deltas (`nil` for `[DONE]` and metadata frames).
    public static func extractStreamingTextDelta(from data: String) -> String? {
        guard case let .delta(text) = extractAIStreamEvent(from: data) else { return nil }
        return text
    }

    // MARK: Line scanning & field dispatch

    private mutating func feedBytes<S: Sequence>(_ bytes: S) -> [SSEEvent] where S.Element == UInt8 {
        var emitted: [SSEEvent] = []
        for byte in bytes {
            if !bomChecked {
                if byte == Self.utf8BOM[bomBuffer.count] {
                    bomBuffer.append(byte)
                    if bomBuffer.count == Self.utf8BOM.count {
                        bomBuffer.removeAll(keepingCapacity: false)
                        bomChecked = true
                    }
                    continue
                } else {
                    bomChecked = true
                    if !bomBuffer.isEmpty {
                        let replay = bomBuffer
                        bomBuffer.removeAll(keepingCapacity: false)
                        for b in replay {
                            processByte(b, emitted: &emitted)
                        }
                    }
                }
            }
            processByte(byte, emitted: &emitted)
        }
        return emitted
    }

    private mutating func processByte(_ byte: UInt8, emitted: inout [SSEEvent]) {
        if pendingCR {
            pendingCR = false
            if byte == 0x0A {
                // Completes a `\r\n` sequence whose `\r` already dispatched the line.
                return
            }
        }

        if byte == 0x0D { // '\r'
            pendingCR = true
            dispatchLine(into: &emitted)
            return
        }

        if byte == 0x0A { // '\n'
            dispatchLine(into: &emitted)
            return
        }

        lineBuffer.append(byte)
    }

    private mutating func dispatchLine(into emitted: inout [SSEEvent]) {
        let line = String(decoding: lineBuffer, as: UTF8.self)
        lineBuffer.removeAll(keepingCapacity: true)

        // Blank line dispatches the buffered event.
        if line.isEmpty {
            if !dataLines.isEmpty {
                let event = SSEEvent(
                    event: eventType ?? "message",
                    data: dataLines.joined(separator: "\n"),
                    id: lastEventID,
                    retry: eventRetry
                )
                emitted.append(event)
            }
            // Per WHATWG spec, event type & data reset on every blank line; lastEventID & retryMs persist.
            dataLines.removeAll(keepingCapacity: true)
            eventType = nil
            eventRetry = nil
            return
        }

        // Comment line (starts with ':') is ignored.
        if line.first == ":" {
            return
        }

        let field: Substring
        var value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            let afterColon = line.index(after: colon)
            value = line[afterColon...]
            // Strip a single leading U+0020 SPACE if present.
            if value.first == " " {
                value = value.dropFirst()
            }
        } else {
            field = line[...]
            value = ""
        }

        switch field {
        case "event":
            eventType = value.isEmpty ? nil : String(value)
        case "data":
            dataLines.append(String(value))
        case "id":
            // Per WHATWG spec: ignore id fields containing U+0000 NULL.
            if !value.contains("\u{0000}") {
                lastEventID = String(value)
            }
        case "retry":
            // Per WHATWG spec: must consist solely of ASCII digits.
            if !value.isEmpty, value.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let ms = Int(value) {
                retryMs = ms
                eventRetry = ms
            }
        default:
            break
        }
    }
}
