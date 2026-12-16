import SpeclyCore
import SpeclyImport

@MainActor
extension AppModel {
    /// Fills the selected request from a pasted cURL command: query and header rows (spec rows by name, others as
    /// your rows) and a text body. Returns what was not applied, in short lines. Auth from the command is never
    /// stored (it may be a secret): set it on the Auth tab.
    @discardableResult
    func applyCurl(_ request: Request) -> [String] {
        guard var draft = currentDraft else { return [String(localized: "No request is open.")] }
        var notes: [String] = []
        let urlParts = URLQuery.split(request.url)
        if draft.isDiskRequest {
            draft.method = request.method.uppercased()
            draft.diskURLTemplate = urlParts.base
            draft.urlOverride = nil
        } else if request.method.uppercased() != draft.method.uppercased() {
            notes.append(String(localized: "The command is \(request.method.uppercased()); this request stays \(draft.method.uppercased())."))
        }
        func put(_ param: Parameter, _ location: ParameterLocation) {
            if let index = draft.params.firstIndex(where: { $0.location == location && $0.name.lowercased() == param.name.lowercased() }) {
                draft.params[index].value = param.value
                draft.params[index].enabled = param.enabled
            } else {
                draft.params.append(.user(param.name, param.value, enabled: param.enabled, location: location))
            }
        }
        // The URL's own query (cURL puts it in the URL) and any separate query rows.
        let fromURL = urlParts.items.map { Parameter(name: $0.name, value: $0.value ?? "") }
        for param in fromURL + request.query { put(param, .query) }
        for header in request.headers {
            if ["authorization", "cookie", "proxy-authorization"].contains(header.name.lowercased()) {
                notes.append(String(localized: "\(header.name) was not copied: set credentials on the Auth tab."))
                continue
            }
            put(header, .header)
        }
        switch request.body {
        case .none:
            break
        case let .json(text), let .raw(text, _):
            if draft.isDiskRequest || draft.hasBody {
                draft.bodyKind = .text
                draft.body = text
            } else {
                notes.append(String(localized: "The body was not applied: this operation has no request body."))
            }
        default:
            notes.append(String(localized: "Form, multipart and file bodies are not applied; add them on the Body tab."))
        }
        if request.auth != .none, notes.allSatisfy({ !$0.contains("Auth tab") }) {
            notes.append(String(localized: "The command's auth was not stored: set it on the Auth tab."))
        }
        currentDraft = draft
        return notes
    }
}
