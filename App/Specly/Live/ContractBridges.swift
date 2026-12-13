// The three places the app reads round-6 contract details: JSON error positions (worker-1),
// a header the transport refused (worker-0) and the docs page that led to a spec (worker-1).
// REAL version: replaces App/Specly/Live/ContractBridges.swift at merge.
import Foundation
import SpeclyCore
import SpeclyHTTP
import SpeclyOpenAPI

/// Where a JSON body stops parsing (1-based line and column), for the Body tab's inline error.
enum JSONBridge {
    /// `{{templates}}` become "0" plus spaces of the same length first, so a body with
    /// templates outside strings still reads and columns stay true.
    static func readError(_ text: String) -> (message: String, line: Int, column: Int)? {
        var blanked = text
        while let range = blanked.range(of: #"\{\{[^{}]*\}\}"#, options: .regularExpression) {
            blanked.replaceSubrange(range, with: "0" + String(repeating: " ", count: blanked[range].count - 1))
        }
        guard !blanked.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        do {
            _ = try JSONNode.parseJSON(blanked)
            return nil
        } catch {
            // The message also names the position ("Invalid JSON at line 3, column 7: ..."); the
            // UI shows line and column itself, so only the reason is kept.
            var message = error.message
            if let colon = message.range(of: #"^Invalid JSON at line \d+, column \d+: "#, options: .regularExpression) {
                message.removeSubrange(colon)
            }
            return (message, error.line ?? 1, error.column ?? 1)
        }
    }
}

/// The header a transport refused before connecting (`invalidHeader`), by the request's row.
enum HeaderErrorBridge {
    static func issue(_ error: TransportError, request: ResolvedRequest) -> (name: String, message: String)? {
        guard error.code == .invalidHeader, let issue = error.headerIssue else { return nil }
        // `row` indexes the request's headers; the table's rows come first, auth is added after.
        let name = issue.row.flatMap { request.headers.indices.contains($0) ? request.headers[$0].name : nil } ?? ""
        return (name, issue.message)
    }
}

/// The docs page that led to the spec (Swagger UI, Redoc), nil for direct hits.
enum DiscoveryBridge {
    static func pageURL(_ result: DiscoveryResult) -> URL? { result.pageURL }
}
