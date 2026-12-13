import Foundation
import SpeclyCore
import SpeclyOpenAPI
import SwiftUI

/// What the sheet asks for: the spec URL that answered 401 and the challenge it sent.
struct SpecCredentialRequest: Identifiable, Equatable {
    let url: URL
    /// `WWW-Authenticate` scheme (`Basic`, `Bearer`), or nil when the server named none.
    let scheme: String?
    /// True when the last try already sent credentials and got 401 again.
    var rejected = false

    init(url: URL, scheme: String?, rejected: Bool = false) {
        self.url = url
        self.scheme = scheme
        self.rejected = rejected
    }

    /// From discovery's typed `authRequired`.
    init(_ required: AuthRequired) {
        self.init(url: required.url, scheme: required.challenges.first?.scheme, rejected: required.credentialsRejected)
    }
    var id: String { url.absoluteString }
}

/// The sheet shown when a spec needs sign-in: pick Basic, Bearer or API key (preselected from the
/// challenge), fill it in, optionally save it to the Keychain, and try again.
struct SpecCredentialsSheet: View {
    let request: SpecCredentialRequest
    let onSubmit: (SpecCredentials, Bool) -> Void
    let onCancel: () -> Void

    private enum Kind: Hashable { case basic, bearer, apiKey }
    @State private var kind: Kind
    @State private var username = ""
    @State private var password = ""
    @State private var token = ""
    @State private var header = "X-API-Key"
    @State private var value = ""
    @State private var saveToKeychain = true

    init(request: SpecCredentialRequest, onSubmit: @escaping (SpecCredentials, Bool) -> Void, onCancel: @escaping () -> Void) {
        self.request = request
        self.onSubmit = onSubmit
        self.onCancel = onCancel
        _kind = State(initialValue: request.scheme?.lowercased() == "bearer" ? .bearer : .basic)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("This spec needs sign-in").font(Typo.title)
                Text(verbatim: request.url.absoluteString)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.muted.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(request.url.absoluteString)
                Text(challengeText)
                    .font(Typo.callout)
                    .foregroundStyle(request.rejected ? Palette.bad.color : Palette.muted.color)
            }
            SpeclySegmented(selection: $kind, items: [
                .init(value: .basic, title: String(localized: "Basic")),
                .init(value: .bearer, title: String(localized: "Bearer")),
                .init(value: .apiKey, title: String(localized: "API key")),
            ])
            FormCard {
                switch kind {
                case .basic:
                    FormRow(String(localized: "Username")) { CommitFieldBox(text: $username, accessibilityLabel: String(localized: "Username")) }
                    FormRow(String(localized: "Password")) { CommitFieldBox(text: $password, secure: true, accessibilityLabel: String(localized: "Password")) }
                case .bearer:
                    FormRow(String(localized: "Token")) { CommitFieldBox(text: $token, secure: true, accessibilityLabel: String(localized: "Token")) }
                case .apiKey:
                    FormRow(String(localized: "Header")) { CommitFieldBox(text: $header, accessibilityLabel: String(localized: "Header")) }
                    FormRow(String(localized: "Key")) { CommitFieldBox(text: $value, secure: true, accessibilityLabel: String(localized: "Key")) }
                }
            }
            Toggle("Save to Keychain for this server", isOn: $saveToKeychain)
                .font(Typo.callout)
                .help("Opening or syncing a spec from this server uses these credentials again")
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                    .buttonStyle(.specly(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button("Try again") { if let credential { onSubmit(credential, saveToKeychain) } }
                    .buttonStyle(.specly(.primary))
                    .keyboardShortcut(.defaultAction)
                    .opacity(credential == nil ? 0.45 : 1)
                    .help(credential == nil ? String(localized: "Fill in the fields first") : String(localized: "Read the spec again with these credentials"))
            }
        }
        .padding(Space.xl)
        .frame(width: 480)
    }

    private var challengeText: String {
        if request.rejected { return String(localized: "Those credentials were refused (401). Check them and try again.") }
        switch request.scheme?.lowercased() {
        case "basic": return String(localized: "The server asks for Basic auth (username and password).")
        case "bearer": return String(localized: "The server asks for a Bearer token.")
        default: return String(localized: "The server answered 401 without saying which kind of auth it wants.")
        }
    }

    private var credential: SpecCredentials? {
        switch kind {
        case .basic: username.isEmpty ? nil : .basic(username: username, password: password)
        case .bearer: token.isEmpty ? nil : .bearer(token: token)
        case .apiKey: header.isEmpty || value.isEmpty ? nil : .apiKey(header: header, value: value)
        }
    }
}
