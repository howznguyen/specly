import SwiftUI

// Prototype-only view models. When the UI is wired to the core these are replaced by
// types from SpeclyCore / SpeclyOpenAPI; the views only need the shapes below.

/// HTTP method of a request, with its sidebar colour.
enum HTTPMethod: String, Sendable, CaseIterable {
    case GET, POST, PUT, PATCH, DELETE, HEAD, OPTIONS, TRACE
    /// A method the display does not know; requests still send the spec's method.
    case OTHER

    var color: Color {
        switch self {
        case .HEAD, .OPTIONS, .TRACE, .OTHER: Palette.muted.color
        case .GET: Palette.methodGet.color
        case .POST: Palette.methodPost.color
        case .PUT: Palette.methodPut.color
        case .PATCH: Palette.methodPatch.color
        case .DELETE: Palette.methodDelete.color
        }
    }
}

/// Result of the last spec check for a request.
enum SpecStatus: Sendable, Equatable {
    case ok, warn, bad, none

    var tone: Tone {
        switch self {
        case .ok: .ok
        case .warn: .warn
        case .bad: .bad
        case .none: .neutral
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .ok: String(localized: "Matched spec on last send")
        case .warn: String(localized: "Warnings on last send")
        case .bad: String(localized: "Spec mismatch on last send")
        case .none: String(localized: "Not sent yet")
        }
    }
}

/// One request in the collection sidebar.
struct RequestItem: Identifiable, Hashable, Sendable {
    let id: String
    let method: HTTPMethod
    let path: String
    var status: SpecStatus
    var isNew = false
    var isChanged = false
    /// Operation summary from the spec; the row shows it with the path as secondary text.
    var title: String? = nil
    /// Status code of the last send, shown next to the spec dot.
    var lastStatus: Int? = nil
}

/// Requests grouped by OpenAPI tag.
struct RequestGroup: Identifiable, Hashable, Sendable {
    let tag: String
    var items: [RequestItem]
    var id: String { tag }
}

/// What the fake backend returns: matching the spec or drifting from it.
enum BackendMode: String, CaseIterable, Sendable {
    case matching, drifting
}

/// An inline note on one line of the JSON viewer.
struct LineAnnotation: Sendable, Hashable {
    enum Kind: Sendable { case mismatch, missing, warning }
    /// Zero-based line index in the displayed text.
    let line: Int
    let kind: Kind
    let note: String
}

/// One spec-check finding, shown in the strip under the response.
struct SpecIssue: Identifiable, Sendable, Hashable {
    enum Kind: Sendable, Hashable { case mismatch, warning }
    let field: String
    let message: String
    var kind: Kind = .mismatch
    var id: String { field + "|" + message }
}

/// A response as the response pane shows it.
struct ResponseDisplay: Sendable {
    let statusCode: Int
    let statusText: String
    let durationMs: Int
    let sizeBytes: Int
    let httpVersion: String
    let body: String
    let annotations: [LineAnnotation]
    let issues: [SpecIssue]
    let headers: [(String, String)]
    let timeline: [TimelinePhase]
    /// Schema the response was checked against.
    let checkedAgainst: String
    /// The request head exactly as sent, plus the body when it is text.
    var requestHead: String = MockData.getUserRequestHead
    /// Facts about the connection for the Timeline tab.
    var connection: [(String, String)] = MockData.connectionFacts
    /// Total findings, when `issues` was cut short for the strip.
    var totalIssueCount: Int? = nil
    /// True when no spec check ran (no operation, no schema).
    var unchecked = false
    /// The request is not an operation of the spec, so nothing was checked at all.
    var notInSpec = false
    /// The body exactly as received (Raw view); nil for the mock samples.
    var rawBody: String?
    /// Raw decoded response bytes for native Preview (HTML, Image, SVG, PDF) and binary hex fallback.
    var rawData: Data? = nil
    /// Spec findings by JSON pointer, so a filtered view can still mark its lines.
    var pointerNotes: [PointerNote] = []
    /// Sign-in calls made for this send (login, refresh, OAuth 2 token), in order.
    var authSteps: [AuthStep] = []
    /// True when a 401 made the app sign in again and resend once; the response shown is the resend's.
    var resent = false
    /// The resend got 401 again: the credentials themselves are refused.
    var stillUnauthorized = false
    /// What the request's captures took from this response (secrets masked).
    var captures: [CaptureRun.Line] = []
    /// Pre-request and post-response script test results, variable changes, and console logs.
    var scriptSummary: ScriptRunSummary? = nil

    var mismatchCount: Int { issues.filter { $0.kind == .mismatch }.count }
    var hasWarningsOnly: Bool { mismatchCount == 0 && !issues.isEmpty }
    var contentTypeHeader: String? {
        headers.first { $0.0.caseInsensitiveCompare("content-type") == .orderedSame }?.1
    }
}

/// One phase of a request's timeline.
struct TimelinePhase: Identifiable, Sendable {
    enum Kind: Sendable { case dns, connect, tls, send, wait, download }
    let kind: Kind
    let title: String
    let ms: Double
    var id: String { title }

    /// "12 ms", or "<1 ms" for very fast phases.
    var msText: String { Self.format(ms) }

    /// Durations under 1 s in whole ms, longer ones in seconds. No digit grouping, so a
    /// Vietnamese locale never shows "1.434 ms".
    static func format(_ ms: Double) -> String {
        if ms > 0, ms < 1 { return "<1 ms" }
        if ms >= 1000 { return String(format: "%.2f s", ms / 1000) }
        return "\(Int(ms.rounded())) ms"
    }

    @MainActor var color: Color {
        switch kind {
        case .dns: Palette.phaseDNS.color
        case .connect: Palette.phaseConnect.color
        case .tls: Palette.phaseTLS.color
        case .send: Palette.phaseSend.color
        case .wait: Theme.shared.accent.base.color
        case .download: Palette.ok.color
        }
    }
}

/// One endpoint change in the "spec changed" sheet.
struct SpecChange: Identifiable, Sendable {
    enum Kind: Sendable { case added, changed, removed }
    let kind: Kind
    let method: HTTPMethod
    let path: String
    let summary: String
    /// What happens to the user's own edits, shown as a "kept your edits" note.
    let keptNote: String?
    var id: String { method.rawValue + path }
}

/// One row of the drift table: spec vs actual for one field.
struct DriftRow: Identifiable, Sendable, Hashable {
    enum Result: Sendable, Hashable { case match, mismatch, warning }
    let field: String
    let spec: String
    let actual: String
    let result: Result
    /// Short label for the result column ("Wrong type", "Missing", ...).
    let label: String
    var id: String { field }
}

/// One probe in the Open server flow.
struct ProbeStep: Identifiable, Sendable {
    enum Outcome: Sendable, Equatable {
        case pending
        /// Accepted as the spec, with a summary ("Swagger 2.0 · 20 endpoints").
        case found(String)
        /// Rejected: status (if any) and why ("404", "not a spec: HTML", "redirect → /v2/").
        case rejected(status: Int?, reason: String)
    }
    /// Path shown in the row (or the full URL when the origin differs).
    let path: String
    var outcome: Outcome
    var ms: Int
    /// Unique key when paths can repeat (live probes use the full URL).
    var key: String? = nil
    var id: String { key ?? path }

    static func notFound(_ path: String, _ code: Int, ms: Int) -> ProbeStep {
        ProbeStep(path: path, outcome: .rejected(status: code, reason: String(localized: "not found")), ms: ms)
    }
}

/// A recent collection on the welcome window.
struct RecentCollection: Identifiable, Sendable {
    let name: String
    let location: String
    let status: SpecStatus
    let symbol: String
    var id: String { name }
}

/// Environment in the toolbar picker.
struct EnvironmentItem: Identifiable, Hashable, Sendable {
    let name: String
    var isProduction = false
    var id: String { name }
}

/// Identity (account) in the toolbar picker.
struct IdentityItem: Identifiable, Hashable, Sendable {
    let name: String
    let detail: String
    var id: String { name }
}

/// Reason phrases for HTTP/2 responses, which carry none on the wire.
enum HTTPStatusText {
    static func phrase(_ code: Int) -> String {
        switch code {
        case 200: "OK"
        case 201: "Created"
        case 202: "Accepted"
        case 204: "No Content"
        case 301: "Moved Permanently"
        case 302: "Found"
        case 304: "Not Modified"
        case 307: "Temporary Redirect"
        case 308: "Permanent Redirect"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 409: "Conflict"
        case 415: "Unsupported Media Type"
        case 422: "Unprocessable Content"
        case 429: "Too Many Requests"
        case 500: "Internal Server Error"
        case 502: "Bad Gateway"
        case 503: "Service Unavailable"
        case 504: "Gateway Timeout"
        default: ""
        }
    }
}

/// A spec finding at a JSON pointer (the line it marks depends on the view).
struct PointerNote: Sendable, Hashable {
    let pointer: String
    let kind: LineAnnotation.Kind
    let note: String
}
