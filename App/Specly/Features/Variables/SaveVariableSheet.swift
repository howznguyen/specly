import SpeclyCore
import SwiftUI

/// "Save as Variable…" on a response value: the value's JSON pointer and the body it came from.
struct SaveVariableRequest: Identifiable {
    let id = UUID()
    let pointer: String
    let body: String

    /// The value as a capture takes it (strings as they are, objects as compact JSON); nil if the body changed.
    var value: String? {
        guard let root = try? JSONNode.parseJSON(body), let node = root.value(at: pointer) else { return nil }
        return Captures.text(node)
    }

    /// `/0/id` → `$[0].id`, `/a b` → `$['a b']`.
    var jsonPath: String {
        let tokens = Pointer.tokens(pointer) ?? []
        return "$" + tokens.map { token in
            if let index = Int(token), index >= 0 { return "[\(index)]" }
            let simple = token.first.map { $0.isLetter || $0 == "_" } == true
                && token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
            return simple ? ".\(token)" : "['" + token.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'") + "']"
        }.joined()
    }

    /// The last key (`id`), or the parent's key with it (`/user/id` → `userId`), as a variable name.
    var suggestedName: String {
        let keys = (Pointer.tokens(pointer) ?? []).filter { Int($0) == nil }
        func clean(_ text: String) -> String {
            let parts = text.split { !($0.isLetter || $0.isNumber) }
            guard let first = parts.first else { return "" }
            return first.prefix(1).lowercased() + first.dropFirst() + parts.dropFirst().map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
        }
        guard let last = keys.last.map(clean), !last.isEmpty else { return "value" }
        if last.lowercased() == "id", keys.count > 1 {
            let parent = clean(keys[keys.count - 2])
            if !parent.isEmpty { return parent + "Id" }
        }
        return last
    }
}

/// Names the variable, picks where it is kept, then adds a capture rule to the request (so every later
/// send updates it) and sets the value now.
struct SaveVariableSheet: View {
    @Bindable var model: AppModel
    let request: SaveVariableRequest
    var onClose: () -> Void

    @State private var name = ""
    @State private var path = ""
    @State private var scope: CaptureRule.Scope = .run
    @State private var secret = false
    @State private var value: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                Text("Save as Variable").font(Typo.title)
                Text("Adds a capture to this request: every send stores the value again, so {{name}} stays current.")
                    .font(Typo.callout).foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FormCard {
                FormRow(String(localized: "Name")) {
                    CommitFieldBox(text: $name, placeholder: "itemId")
                }
                FormRow(String(localized: "JSONPath")) {
                    CommitFieldBox(text: $path, placeholder: "$.id")
                }
                FormRow(String(localized: "Value now")) {
                    Text(verbatim: shownValue)
                        .font(Typo.codeSmall)
                        .foregroundStyle(value == nil ? Palette.bad.color : Palette.muted.color)
                        .lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                FormRow(String(localized: "Keep in")) {
                    FieldMenuPicker(
                        selection: $scope,
                        options: {
                            var opts: [(CaptureRule.Scope, String)] = [
                                (.run, String(localized: "This session")),
                                (.environment, String(localized: "Environment")),
                            ]
                            if let id = model.activeIdentity {
                                opts.append((.identity, String(localized: "Account \(id)")))
                            }
                            return opts
                        }(),
                        accessibilityLabel: String(localized: "Keep in")
                    )
                }
                FormRow(String(localized: "Secret")) {
                    Toggle("Mask it; on the environment or account it goes to the Keychain", isOn: $secret).toggleStyle(.checkbox)
                }
            }
            Text(scopeNote).font(Typo.caption).foregroundStyle(Palette.faint.color).fixedSize(horizontal: false, vertical: true)
            if let problem {
                Text(verbatim: problem).font(Typo.callout).foregroundStyle(Palette.bad.color)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onClose).buttonStyle(.speclySecondary).keyboardShortcut(.cancelAction)
                Button("Save Variable", action: save).buttonStyle(.speclyPrimary).keyboardShortcut(.defaultAction)
                    .disabled(problem != nil)
            }
        }
        .padding(Space.xl)
        .frame(width: 520)
        .sheetBackground()
        .onAppear {
            name = request.suggestedName
            path = request.jsonPath
            value = request.value
            secret = CredentialField.looksSecret(name)
        }
        .onChange(of: path) { _, path in value = Self.value(at: path, in: request.body) }
    }

    private var shownValue: String {
        guard let value else { return String(localized: "Nothing at this path") }
        return secret ? CaptureRun.mask : value
    }

    private var scopeNote: String {
        switch scope {
        case .run: String(localized: "This session: in memory until Specly quits, never written to disk.")
        case .environment: String(localized: "Environment: kept for the server \(model.baseURL), like a variable you typed (the Keychain for a secret).")
        case .identity: String(localized: "Account: kept for \(model.activeIdentity ?? "") in this environment (the Keychain for a secret).")
        }
    }

    private var problem: String? {
        if !VariablesPanel.isValidName(name) { return String(localized: "Name it with letters, digits, _ . or -.") }
        if CredentialField.builtIn.contains(name) { return String(localized: "{{\(name)}} is filled in by Specly and cannot be captured.") }
        if (try? JSONQuery(path)) == nil { return String(localized: "This JSONPath does not parse.") }
        return nil
    }

    /// The first value a JSONPath finds in the body, as a capture takes it.
    static func value(at path: String, in body: String) -> String? {
        let rule = CaptureRule(name: "v", source: .body(path))
        return Captures.apply([rule], status: 200, headers: [], body: Data(body.utf8)).values.first?.value
    }

    private func save() {
        guard problem == nil else { return }
        model.saveAsVariable(name: name, source: .body(path), scope: scope, secret: secret, value: value)
        onClose()
    }
}
