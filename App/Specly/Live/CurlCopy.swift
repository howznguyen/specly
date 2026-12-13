import AppKit
import SpeclyCore
import SpeclyImport

/// "Copy as cURL" for the selected live request.
@MainActor
extension AppModel {
    /// The selected request as a multi-line cURL command, or nil when no request is open.
    ///
    /// Nothing is resolved: `{{variables}}` (secrets included) stay as typed, so no stored secret or session token is
    /// printed, and files stay as paths (never read). The auth Specly adds is a placeholder (`Authorization: Bearer
    /// {{accessToken}}`, `{{credentials}}`, `{{apiKey}}`). A header the user typed with a literal value (an
    /// `Authorization` or `Cookie` row) is copied as typed, and then no placeholder is added for it.
    func curlCommand() -> CurlCommand? {
        guard let draft = currentDraft, let live else { return nil }
        var request = draft.resolved(baseURL: baseURL)
        request.body = draft.resolvedBody(readingBase64: false)
        var placeholders: [String] = []
        let tag = live.operations[draft.operationID]?.tags.first ?? currentTag
        let auth = authStore?.effectiveAuth(operation: draft.operationID, tag: tag).auth ?? .none
        let has = { (name: String) in request.headers.contains { $0.name.lowercased() == name.lowercased() } }
        switch auth {
        case .bearer, .login, .oauth2:
            if !has("Authorization") { request.headers.append(HTTPHeader("Authorization", "Bearer {{accessToken}}")); placeholders.append("accessToken") }
        case .basic:
            if !has("Authorization") { request.headers.append(HTTPHeader("Authorization", "Basic {{credentials}}")); placeholders.append("credentials") }
        case let .apiKey(name, _, location) where location == .header:
            if !has(name) { request.headers.append(HTTPHeader(name, "{{apiKey}}")); placeholders.append("apiKey") }
        default:
            break
        }
        // Variables typed in the request that have no value here stay placeholders too.
        let text = request.url + request.headers.map(\.value).joined()
        for name in Self.templateNames(text) where !placeholders.contains(name) {
            if case .undefined = variableInfo(name) { placeholders.append(name) }
        }
        return CurlExport.command(request, placeholders: placeholders)
    }

    /// Copies ``curlCommand()`` to the clipboard. Returns whether something was copied.
    @discardableResult
    func copyAsCurl() -> Bool {
        guard let command = curlCommand() else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command.multiLine, forType: .string)
        return true
    }

    static func templateNames(_ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: #"\{\{\s*([^{}\s]+)\s*\}\}"#) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }
}
