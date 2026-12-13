import Foundation

/// A pre-request or post-response (`test`) JavaScript script attached to a collection, folder, or request.
///
/// Scripts are executed inside Specly's sandboxed QuickJS-NG runtime (`SpeclyScript.ScriptRunner`) when
/// ``enabled`` is `true`. Imported Postman scripts default to `enabled: false` for safety until the user
/// explicitly enables them; simple capture assignments extracted during import live in ``CaptureRule``.
/// Written as `scripts:` in request, folder and collection files.
public struct Script: Codable, Equatable, Hashable, Sendable {
    /// When the script runs.
    public enum Listen: String, Codable, Hashable, Sendable, CaseIterable {
        /// Before the request is sent.
        case prerequest
        /// After the response arrives (Postman's "Tests" tab).
        case test
    }

    public var listen: Listen
    /// Whether the script runs during a send. Defaults to `true`; Postman imports write `false` for safety.
    public var enabled: Bool
    /// The source lines, as written.
    public var exec: [String]

    public init(listen: Listen, enabled: Bool = true, exec: [String]) {
        self.listen = listen
        self.enabled = enabled
        self.exec = exec
    }
}
