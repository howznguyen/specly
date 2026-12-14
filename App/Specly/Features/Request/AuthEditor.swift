import AppKit
import SpeclyAuth
import SpeclyCore
import SpeclyOpenAPI
import SwiftUI

/// The Auth tab in live mode. The type is picked from the tab's own menu (`Auth: Login flow ▾`);
/// this pane shows where the auth applies, an on/off switch that keeps the settings, the
/// settings of the type, the active identity's credentials, and the session's token status.
/// Secret fields are secure fields written to the Keychain only.
struct AuthEditor: View {
    @Bindable var model: AppModel
    let store: AuthSettingsStore
    let operationID: String

    private var level: AuthLevel { model.authEditorLevel }
    private var auth: Auth { store.auth(at: level, operation: operationID) }
    private var disabled: Bool { store.isDisabled(level, operation: operationID) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            if auth == .inherit {
                inheritCard
            } else {
                scopeRow
                Group {
                    settingsCard
                    if !CredentialField.fields(for: auth).isEmpty { credentialsCard }
                }
                // Off keeps the settings visible, dimmed and read-only, so it is clear what
                // comes back when it is switched on again.
                .disabled(disabled)
                .opacity(disabled ? 0.55 : 1)
                if auth.needsSession && !disabled { TokenStatusRow(model: model, flow: auth) }
            }
            suggestionNote
        }
        .task(id: "\(operationID)|\(model.activeIdentity ?? "")|\(model.baseURL)") { await model.refreshTokenStatus() }
    }

    // MARK: Where it applies

    /// `Applies to: this request` with Move to Whole API, Use inherited, and the on/off switch.
    private var scopeRow: some View {
        HStack(spacing: Space.s) {
            Text(appliesTo)
                .font(Typo.callout)
                .foregroundStyle(Palette.muted.color)
                .lineLimit(1)
                .layoutPriority(1)
            if level == .request, auth != .none {
                Button("Move to Whole API") { model.moveAuthToAPI() }
                    .buttonStyle(.specly(.ghost, size: .small))
                    .fixedSize()
                    .help("Make this the auth of every request; this request then inherits it")
            }
            if level == .request {
                let isPublicWithoutTagOverride = model.currentSpecRequiresAuth == false && !hasTagOverride
                Button(isPublicWithoutTagOverride ? String(localized: "Use spec default") : String(localized: "Use inherited")) {
                    model.useInheritedAuth()
                }
                .buttonStyle(.specly(.ghost, size: .small))
                .fixedSize()
                .help(isPublicWithoutTagOverride
                      ? String(localized: "Drop this request's own auth and follow the OpenAPI spec")
                      : String(localized: "Drop this request's own auth and use the one set above it"))
            } else {
                Button("Back to this request") { model.authEditorLevel = .request }
                    .buttonStyle(.specly(.ghost, size: .small))
                    .fixedSize()
            }
            Spacer(minLength: Space.s)
            if auth != .none {
                Toggle(isOn: Binding(get: { !disabled }, set: { on in
                    store.setDisabled(!on, at: level, operation: operationID)
                    model.authChanged()
                })) {
                    // The switch shows the state; the label says what it switches.
                    Text("Send auth").font(Typo.caption).foregroundStyle(Palette.muted.color)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
                .help(disabled ? String(localized: "Off: requests go out without this auth; the settings are kept") : String(localized: "Turn off without losing the settings"))
                .accessibilityLabel("Auth enabled")
            }
        }
    }

    private var appliesTo: String {
        switch level {
        case .request: String(localized: "Applies to: this request")
        case let .tag(name): String(localized: "Applies to: tag \(name)")
        case .api: String(localized: "Applies to: the whole API")
        }
    }

    private var hasTagOverride: Bool {
        guard let tag = model.currentTag, let folder = store.settings.tags[tag] else { return false }
        return folder != .inherit
    }

    // MARK: Inherit

    private var inheritCard: some View {
        let resolved = model.effectiveAuthResult
        return HStack(spacing: Space.s) {
            if level == .request, resolved.reason == .skippedForPublicEndpoint {
                Image(systemName: "lock.open")
                    .foregroundStyle(Palette.muted.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(publicEndpointTitle)
                        .font(Typo.body)
                        .foregroundStyle(Palette.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(publicEndpointDetail(skippedAPIAuth: resolved.skippedAPIAuth))
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.s)
                if resolved.skippedAPIAuth != nil {
                    Button(String(localized: "Use API auth")) {
                        withMotion(Motion.fast) { model.setPublicEndpointInheritsAPIAuth(true) }
                    }
                    .buttonStyle(.specly(.secondary, size: .small))
                    .fixedSize()
                    .help(String(localized: "Send this request with Whole API auth anyway"))
                }
            } else if level == .request, resolved.reason == .apiOptedIn {
                let off = store.isDisabled(.api, operation: operationID)
                Image(systemName: "arrow.turn.left.up")
                    .foregroundStyle(Palette.muted.color)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(off ? String(localized: "Uses \(LiveAuth.title(store.auth(at: .api, operation: operationID))) from Whole API, switched off")
                             : String(localized: "Uses \(LiveAuth.title(resolved.auth)) from Whole API"))
                        .font(Typo.body)
                        .foregroundStyle(Palette.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(model.currentSpecAuthRequirement == .optionalAnonymous
                         ? String(localized: "Auth is optional in OpenAPI spec; sending API auth by choice.")
                         : String(localized: "Public endpoint in OpenAPI spec; sending API auth by choice."))
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: Space.s)
                HStack(spacing: Space.xs) {
                    Button(String(localized: "Skip API auth")) {
                        withMotion(Motion.fast) { model.setPublicEndpointInheritsAPIAuth(false) }
                    }
                    .buttonStyle(.specly(.ghost, size: .small))
                    .fixedSize()
                    .help(String(localized: "Return to the OpenAPI spec default and skip API auth"))
                    Button(String(localized: "Edit")) { withMotion(Motion.fast) { model.authEditorLevel = .api } }
                        .buttonStyle(.specly(.ghost, size: .small))
                        .fixedSize()
                        .help(String(localized: "Edit the auth where it is set"))
                }
            } else if let source = resolved.level, source != level {
                let off = store.isDisabled(source, operation: operationID)
                Image(systemName: "arrow.turn.left.up")
                    .foregroundStyle(Palette.muted.color)
                    .accessibilityHidden(true)
                Text(off ? String(localized: "Uses \(LiveAuth.title(store.auth(at: source, operation: operationID))) from \(source.title), switched off")
                         : String(localized: "Uses \(LiveAuth.title(resolved.auth)) from \(source.title)"))
                    .font(Typo.body)
                Spacer(minLength: Space.s)
                Button(String(localized: "Edit")) { withMotion(Motion.fast) { model.authEditorLevel = source } }
                    .buttonStyle(.specly(.ghost, size: .small))
                    .fixedSize()
                    .help(String(localized: "Edit the auth where it is set"))
            } else {
                Image(systemName: "arrow.turn.left.up")
                    .foregroundStyle(Palette.muted.color)
                    .accessibilityHidden(true)
                Text("Nothing is set above this request, so it goes out without auth. Pick a type from the Auth tab's menu.")
                    .font(Typo.body)
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
        }
        .padding(Space.m)
        .speclyCard()
    }

    private var publicEndpointTitle: String {
        if model.currentSpecAuthRequirement == .optionalAnonymous {
            return String(localized: "Auth is optional in OpenAPI spec")
        }
        return String(localized: "No auth required by OpenAPI spec")
    }

    private func publicEndpointDetail(skippedAPIAuth: Auth?) -> String {
        if let skipped = skippedAPIAuth {
            let name = LiveAuth.shortTitle(skipped)
            if store.isDisabled(.api, operation: operationID) {
                return String(localized: "API auth (\(name)) is switched off and skipped for this public endpoint.")
            }
            if model.currentSpecAuthRequirement == .optionalAnonymous {
                return String(localized: "API auth (\(name)) is skipped by default for this endpoint.")
            }
            return String(localized: "API auth (\(name)) is skipped for this public endpoint.")
        }
        return String(localized: "Sent without authentication by default. Pick a type from the Auth tab's menu to override.")
    }

    // MARK: Settings per type

    @ViewBuilder
    private var settingsCard: some View {
        switch auth {
        case .none:
            Text("Requests at this level go out without auth, even when a level above sets one.")
                .font(Typo.callout)
                .foregroundStyle(Palette.muted.color)
                .padding(Space.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .speclyCard()
        case .bearer:
            note(String(localized: "Sent as Authorization: Bearer <token>. The token is a credential below."))
        case .basic:
            note(String(localized: "Sent as Authorization: Basic with the username and password below."))
        case let .apiKey(name, value, location):
            FormCard {
                FormRow(String(localized: "Name")) {
                    TemplateFieldBox(text: Binding(get: { name }, set: { set(.apiKey(name: $0, value: value, location: location)) }),
                                     placeholder: "X-API-Key", lookup: model.variableInfo)
                }
                FormRow(String(localized: "Send in")) {
                    SpeclySegmented(selection: Binding(get: { location }, set: { set(.apiKey(name: name, value: value, location: $0)) }),
                                    items: [.init(value: .header, title: String(localized: "Header")), .init(value: .query, title: String(localized: "Query"))],
                                    compact: true)
                }
            }
        case let .oauth2(settings):
            OAuth2Form(settings: settings, lookup: model.variableInfo, set: { set(.oauth2($0)) })
        case let .login(flow):
            LoginFlowForm(flow: flow, lookup: model.variableInfo, set: { set(.login($0)) })
        case let .awsSigV4(settings):
            AWSSigV4Form(settings: settings, lookup: model.variableInfo, set: { set(.awsSigV4($0)) })
        case .inherit:
            EmptyView()
        }
    }

    private func set(_ auth: Auth) {
        store.setAuth(auth, at: level, operation: operationID)
        model.authChanged()
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Typo.callout)
            .foregroundStyle(Palette.muted.color)
            .padding(.horizontal, Space.xs)
    }

    // MARK: Credentials

    private var credentialsCard: some View {
        let identity = model.activeIdentity
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.xs) {
                SectionLabel(text: identity.map { String(localized: "Credentials for \($0)") } ?? String(localized: "Credentials"))
                Spacer()
                Text(identity == nil ? String(localized: "Add an account (as: on the URL bar) to keep several") : String(localized: "Per account on this server"))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.faint.color)
                    .lineLimit(1)
            }
            FormCard {
                ForEach(CredentialField.fields(for: auth), id: \.self) { field in
                    FormRow(field.title) {
                        CredentialFieldView(store: store, field: field, identity: identity, environment: model.baseURL, onChange: model.authChanged)
                    }
                }
            }
        }
    }

    // MARK: Spec suggestion

    @ViewBuilder
    private var suggestionNote: some View {
        if let suggestion = model.authSuggestions.first,
           model.effectiveAuth.auth == .none,
           model.effectiveAuthResult.skippedAPIAuth == nil {
            HStack(spacing: Space.s) {
                Image(systemName: "doc.text").foregroundStyle(Palette.faint.color).accessibilityHidden(true)
                Text("The spec declares \(suggestion.scheme): \(LiveAuth.title(suggestion.auth))")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .help(String(localized: "From the spec: \(suggestion.source)"))
                Spacer(minLength: Space.s)
                Button("Use it") { model.setUpAuthFromSpec() }
                    .buttonStyle(.specly(.secondary, size: .small))
            }
        }
    }

    // MARK: Type menu (the Auth tab's menu)

    /// The native menu behind `Auth: <type> ▾`: the types, inherit and no auth, then actions.
    /// It changes the level the pane edits (this request, unless Edit moved it up).
    @MainActor
    static func typeMenu(model: AppModel) -> NSMenu {
        let menu = NSMenu()
        guard let store = model.authStore else { return menu }
        let operation = model.selectedRequestID
        let level = model.authEditorLevel
        let current = store.auth(at: level, operation: operation)
        // OAuth 2 is two entries (client credentials, authorization code) for one auth type.
        let currentKey: String = {
            if case let .oauth2(settings) = current { return settings.grantType == "authorization_code" ? "oauth2code" : "oauth2" }
            return current.typeName
        }()
        func choose(_ type: String) {
            guard currentKey != type else { return }
            store.setAuth(defaultAuth(type, model: model), at: level, operation: operation)
            model.authChanged()
        }
        for (type, title) in [("bearer", String(localized: "Bearer token")), ("basic", String(localized: "Basic")), ("apiKey", String(localized: "API key")),
                              ("awsSigV4", String(localized: "AWS SigV4")),
                              ("oauth2", String(localized: "OAuth 2 client credentials")),
                              ("oauth2code", String(localized: "OAuth 2 authorization code (browser)")), ("login", String(localized: "Login flow"))] {
            menu.addItem(ClosureMenuItem(title, checked: currentKey == type) { choose(type) })
        }
        menu.addItem(.separator())
        if level == .request {
            let tagAuth = model.currentTag.flatMap { store.settings.tags[$0] }.flatMap { $0 == .inherit ? nil : $0 }
            let isPublicWithoutTagOverride = model.currentSpecRequiresAuth == false && tagAuth == nil
            if isPublicWithoutTagOverride {
                let optedIn = store.inheritsAPIAuth(for: operation)
                menu.addItem(ClosureMenuItem(String(localized: "Spec default (No auth)"), checked: current == .inherit && !optedIn) {
                    let changedOwnAuth = current != .inherit
                    store.setAuth(.inherit, at: .request, operation: operation)
                    store.setDisabled(false, at: .request, operation: operation)
                    store.setInheritsAPIAuth(false, for: operation)
                    if changedOwnAuth { model.authChanged() }
                    Task { await model.refreshTokenStatus() }
                })
                if store.settings.api != .none {
                    menu.addItem(ClosureMenuItem(String(localized: "Use API auth (\(LiveAuth.shortTitle(store.settings.api)))"), checked: current == .inherit && optedIn) {
                        let changedOwnAuth = current != .inherit
                        store.setAuth(.inherit, at: .request, operation: operation)
                        store.setDisabled(false, at: .request, operation: operation)
                        store.setInheritsAPIAuth(true, for: operation)
                        if changedOwnAuth { model.authChanged() }
                        Task { await model.refreshTokenStatus() }
                    })
                }
            } else {
                let above = store.effectiveAuth(operation: "", tag: model.currentTag).level
                menu.addItem(ClosureMenuItem(String(localized: "Inherit from \(above?.title ?? String(localized: "Whole API"))"), checked: current == .inherit) { choose("inherit") })
            }
        }
        menu.addItem(ClosureMenuItem(String(localized: "No auth"), checked: current == .none) { choose("none") })
        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: String(localized: "Actions")))
        menu.addItem(ClosureMenuItem(String(localized: "Move to Whole API"), enabled: level == .request && current != .inherit && current != .none) {
            model.moveAuthToAPI()
        })
        return menu
    }

    /// A new auth of `type`: the spec's suggestion of that type when there is one, else defaults
    /// that read the credentials through `{{name}}`.
    @MainActor
    static func defaultAuth(_ type: String, model: AppModel) -> Auth {
        if type != "oauth2code", let suggested = model.authSuggestions.first(where: { $0.auth.typeName == type }) { return suggested.auth }
        switch type {
        case "inherit": return .inherit
        case "bearer": return .bearer(token: "{{token}}")
        case "basic": return .basic(username: "{{username}}", password: "{{password}}")
        case "apiKey": return .apiKey(name: "X-API-Key", value: "{{apiKey}}", location: .header)
        case "oauth2": return .oauth2(OAuth2Settings(grantType: "client_credentials", tokenURL: "{{origin}}/oauth/token", clientID: "{{clientId}}", clientSecret: "{{clientSecret}}"))
        case "oauth2code":
            // The browser comes back to a loopback port Specly opens (redirect left empty), with PKCE.
            return .oauth2(OAuth2Settings(grantType: "authorization_code", authorizationURL: "{{origin}}/oauth/authorize",
                                          tokenURL: "{{origin}}/oauth/token", clientID: "{{clientId}}", pkce: true))
        case "login":
            return .login(model.live.flatMap(LiveAuthSuggestions.loginGuess(api:)) ?? LoginFlow(
                request: LoginRequest(url: "{{baseUrl}}/auth/login", body: .json(LiveAuthSuggestions.loginBody))))
        case "awsSigV4":
            return .awsSigV4(AWSSigV4Settings(
                accessKeyID: "{{awsAccessKeyId}}",
                secretAccessKey: "{{awsSecretKey}}",
                sessionToken: nil,
                region: "us-east-1",
                service: "execute-api",
                addAuthDataTo: .headers
            ))
        default: return .none
        }
    }
}

// MARK: Form parts

/// A card of label and field rows, labels in one trailing-aligned column.
struct FormCard<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: Space.m, verticalSpacing: Space.s) {
            content
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .speclyCard()
    }
}

/// One labelled row in a `FormCard`.
struct FormRow<Field: View>: View {
    let label: String
    @ViewBuilder let field: Field

    init(_ label: String, @ViewBuilder field: () -> Field) {
        self.label = label
        self.field = field()
    }

    var body: some View {
        GridRow {
            Text(label)
                .font(Typo.callout)
                .foregroundStyle(Palette.muted.color)
                .gridColumnAlignment(.trailing)
                .lineLimit(1)
            field
                .environment(\.fieldLabel, label)
                .textFieldStyle(.roundedBorder)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A credential of the active identity. Secret ones are secure fields stored in the Keychain;
/// the value is read once when the field appears and written as it changes.
struct CredentialFieldView: View {
    let store: AuthSettingsStore
    let field: CredentialField
    let identity: String?
    let environment: String
    var onChange: () -> Void = {}

    @State private var value = ""
    @State private var loaded = false

    var body: some View {
        HStack(spacing: Space.s) {
            // Commits values set through accessibility too (VoiceOver, automation).
            CommitFieldBox(text: $value, placeholder: String(localized: "Not set"), secure: field.isSecret,
                           accessibilityLabel: field.title)
            if field.isSecret {
                Label("Keychain", systemImage: "lock.fill")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.faint.color)
                    .help("Saved in the Keychain, never in a file")
            }
        }
        .task(id: "\(identity ?? "")|\(environment)|\(field.rawValue)") {
            loaded = false
            value = store.credential(field, identity: identity, environment: environment)
            loaded = true
        }
        .onChange(of: value) { _, newValue in
            guard loaded, newValue != store.credential(field, identity: identity, environment: environment) else { return }
            store.setCredential(newValue, for: field, identity: identity, environment: environment)
            onChange()
        }
    }
}

/// AWS Signature Version 4 settings: Access Key ID, Secret Access Key, optional Session Token,
/// Region, Service Name, and placement (Headers vs Query presigning).
private struct AWSSigV4Form: View {
    let settings: AWSSigV4Settings
    let lookup: (String) -> VariableInfo
    let set: (AWSSigV4Settings) -> Void

    var body: some View {
        FormCard {
            FormRow(String(localized: "Access Key ID")) {
                TemplateFieldBox(
                    text: Binding(get: { settings.accessKeyID }, set: { var s = settings; s.accessKeyID = $0; set(s) }),
                    placeholder: "{{awsAccessKeyId}}",
                    lookup: lookup
                )
            }
            FormRow(String(localized: "Secret Access Key")) {
                TemplateFieldBox(
                    text: Binding(get: { settings.secretAccessKey }, set: { var s = settings; s.secretAccessKey = $0; set(s) }),
                    placeholder: "{{awsSecretKey}}",
                    lookup: lookup
                )
            }
            FormRow(String(localized: "Session Token")) {
                TemplateFieldBox(
                    text: Binding(get: { settings.sessionToken ?? "" }, set: { var s = settings; s.sessionToken = $0.isEmpty ? nil : $0; set(s) }),
                    placeholder: String(localized: "Optional (STS temporary credentials)"),
                    lookup: lookup
                )
            }
            FormRow(String(localized: "AWS Region")) {
                TemplateFieldBox(
                    text: Binding(get: { settings.region }, set: { var s = settings; s.region = $0; set(s) }),
                    placeholder: "us-east-1",
                    lookup: lookup
                )
            }
            FormRow(String(localized: "Service Name")) {
                TemplateFieldBox(
                    text: Binding(get: { settings.service }, set: { var s = settings; s.service = $0; set(s) }),
                    placeholder: "execute-api",
                    lookup: lookup
                )
            }
            FormRow(String(localized: "Add to")) {
                SpeclySegmented(
                    selection: Binding(get: { settings.addAuthDataTo }, set: { var s = settings; s.addAuthDataTo = $0; set(s) }),
                    items: [
                        .init(value: .headers, title: String(localized: "Headers")),
                        .init(value: .query, title: String(localized: "Query")),
                    ],
                    compact: true
                )
            }
        }
    }
}

/// OAuth 2: client credentials (token URL, scope, audience, client authentication), and for the authorization code
/// grant also the authorization URL, client id, redirect URI and PKCE. Sign-in opens the browser.
private struct OAuth2Form: View {
    let settings: OAuth2Settings
    let lookup: (String) -> VariableInfo
    let set: (OAuth2Settings) -> Void

    /// `{{clientId}}` and nothing else: the Credentials card asks for it.
    static func isLoneVariable(_ template: String) -> Bool {
        let trimmed = template.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("{{"), trimmed.hasSuffix("}}"), trimmed.count > 4 else { return false }
        let name = trimmed.dropFirst(2).dropLast(2).trimmingCharacters(in: .whitespaces)
        return !name.isEmpty && !name.hasPrefix("$") && !name.contains("{") && !name.contains("}")
            && !CredentialField.builtIn.contains(name)
    }

    var body: some View {
        FormCard {
            if settings.grantType == "authorization_code" {
                FormRow(String(localized: "Authorization URL")) {
                    TemplateFieldBox(text: binding(\.authorizationURL), placeholder: "{{origin}}/oauth/authorize", lookup: lookup)
                }
                // One Client ID field: a lone `{{name}}` here is filled under Credentials (per account),
                // so the row shows only when the value is typed in place.
                if !Self.isLoneVariable(settings.clientID ?? "") {
                    FormRow(String(localized: "Client ID")) {
                        TemplateFieldBox(text: binding(\.clientID), placeholder: "{{clientId}}", lookup: lookup)
                    }
                }
                FormRow(String(localized: "Redirect URI")) {
                    TemplateFieldBox(text: binding(\.redirectURI), placeholder: String(localized: "Empty: a loopback port Specly opens"), lookup: lookup)
                }
                FormRow(String(localized: "PKCE")) {
                    Toggle("Use PKCE (S256)", isOn: Binding(get: { settings.pkce }, set: { var s = settings; s.pkce = $0; set(s) }))
                        .toggleStyle(.checkbox)
                }
            }
            FormRow(String(localized: "Token URL")) {
                TemplateFieldBox(text: binding(\.tokenURL), placeholder: "{{origin}}/oauth/token", lookup: lookup)
            }
            FormRow(String(localized: "Scope")) {
                TemplateFieldBox(text: binding(\.scope), placeholder: String(localized: "Optional, space separated"), lookup: lookup)
            }
            FormRow(String(localized: "Audience")) {
                TemplateFieldBox(text: binding(\.audience), placeholder: String(localized: "Optional"), lookup: lookup)
            }
            FormRow(String(localized: "Send client credentials")) {
                SpeclySegmented(selection: Binding(get: { settings.clientAuthentication }, set: { var s = settings; s.clientAuthentication = $0; set(s) }),
                                items: [.init(value: .basic, title: String(localized: "Basic header")), .init(value: .body, title: String(localized: "In body"))],
                                compact: true)
            }
        }
    }

    private func binding(_ path: WritableKeyPath<OAuth2Settings, String?>) -> Binding<String> {
        Binding(get: { settings[keyPath: path] ?? "" }, set: { value in
            var copy = settings
            copy[keyPath: path] = value.isEmpty ? nil : value
            set(copy)
        })
    }
}

/// A login flow: the login request, where the tokens are in its response, how the token is
/// sent, and an optional refresh request.
private struct LoginFlowForm: View {
    let flow: LoginFlow
    let lookup: (String) -> VariableInfo
    let set: (LoginFlow) -> Void
    /// Token paths, placement and refresh are usually right from the spec; folded by default.
    @State private var showDetails = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                SectionLabel(text: String(localized: "Login request"))
                FormCard {
                    FormRow(String(localized: "URL")) {
                        HStack(spacing: Space.s) {
                            HTTPMethodPicker(
                                method: Binding(get: { flow.request.method }, set: { var f = flow; f.request.method = $0; set(f) }),
                                methods: ["POST", "GET", "PUT"],
                                accessibilityLabel: String(localized: "Method")
                            )
                            TemplateFieldBox(text: Binding(get: { flow.request.url }, set: { var f = flow; f.request.url = $0; set(f) }),
                                             placeholder: "{{baseUrl}}/auth/login", lookup: lookup)
                        }
                    }
                    FormRow(String(localized: "Body")) {
                        bodyEditor(Binding(get: { Self.text(flow.request.body) }, set: { var f = flow; f.request.body = .json($0); set(f) }))
                    }
                }
            }
            DisclosureGroup(isExpanded: $showDetails) {
                details.padding(.top, Space.s)
            } label: {
                HStack(spacing: Space.s) {
                    Text("Token and refresh").font(Typo.callout.weight(.medium))
                    Text(verbatim: summary)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.faint.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
        }
    }

    /// `$.accessToken → Authorization header · refresh request`
    private var summary: String {
        let token = flow.extract.accessToken ?? String(localized: "cookie session")
        let placement: String
        switch flow.apply.location {
        case .header: placement = String(localized: "\(flow.apply.name) header")
        case .query: placement = String(localized: "\(flow.apply.name) query")
        case .cookie: placement = String(localized: "\(flow.apply.name) cookie")
        case .none: placement = String(localized: "session cookie")
        }
        let refresh = flow.refresh == nil ? String(localized: "signs in again on expiry") : String(localized: "refresh request")
        return "\(token) → \(placement) · \(refresh)"
    }

    @ViewBuilder
    private var details: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            VStack(alignment: .leading, spacing: Space.xs) {
                SectionLabel(text: String(localized: "Token from the response"))
                FormCard {
                    FormRow(String(localized: "Access token")) { path(\.accessToken, prompt: "$.accessToken") }
                    FormRow(String(localized: "Refresh token")) { path(\.refreshToken, prompt: "$.refreshToken") }
                    FormRow(String(localized: "Expires in")) { path(\.expiresIn, prompt: String(localized: "$.expiresIn, else the JWT exp")) }
                }
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                SectionLabel(text: String(localized: "Send the token as"))
                FormCard {
                    FormRow(String(localized: "In")) {
                        FieldMenuPicker(
                            selection: Binding(get: { flow.apply.location }, set: { var f = flow; f.apply.location = $0; set(f) }),
                            options: [
                                (.header, String(localized: "Header")),
                                (.query, String(localized: "Query")),
                                (.cookie, String(localized: "Cookie")),
                                (.none, String(localized: "Session cookie only")),
                            ],
                            accessibilityLabel: String(localized: "Send the token in")
                        )
                    }
                    if flow.apply.location != .none {
                        FormRow(String(localized: "Name")) {
                            TemplateFieldBox(text: Binding(get: { flow.apply.name }, set: { var f = flow; f.apply.name = $0; set(f) }), lookup: lookup)
                        }
                        FormRow(String(localized: "Value")) {
                            TemplateFieldBox(text: Binding(get: { flow.apply.value }, set: { var f = flow; f.apply.value = $0; set(f) }),
                                             placeholder: "Bearer {{accessToken}}", lookup: lookup)
                        }
                    }
                }
            }
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack {
                    SectionLabel(text: String(localized: "Refresh"))
                    Spacer()
                    Toggle("Refresh with a request", isOn: Binding(
                        get: { flow.refresh != nil },
                        set: { on in
                            var f = flow
                            f.refresh = on ? LoginRequest(url: "{{baseUrl}}/auth/refresh", body: .json(LiveAuthSuggestions.refreshBody)) : nil
                            set(f)
                        }))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .font(Typo.caption)
                }
                if let refresh = flow.refresh {
                    FormCard {
                        FormRow(String(localized: "URL")) {
                            TemplateFieldBox(text: Binding(get: { refresh.url }, set: { var f = flow; f.refresh?.url = $0; set(f) }), lookup: lookup)
                        }
                        FormRow(String(localized: "Body")) {
                            bodyEditor(Binding(get: { Self.text(refresh.body) }, set: { var f = flow; f.refresh?.body = .json($0); set(f) }))
                        }
                    }
                } else {
                    Text("Without a refresh request, an expired token or a 401 signs in again.")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.faint.color)
                }
            }
        }
    }

    private func path(_ key: WritableKeyPath<TokenExtraction, String?>, prompt: String) -> some View {
        TemplateFieldBox(text: Binding(get: { flow.extract[keyPath: key] ?? "" }, set: { value in
            var f = flow
            f.extract[keyPath: key] = value.isEmpty ? nil : value
            set(f)
        }), placeholder: prompt, lookup: lookup)
    }

    /// JSON with highlighting; pretty-printed bodies never wrap inside a word.
    private func bodyEditor(_ text: Binding<String>) -> some View {
        TemplateFieldBox(text: text, json: true, lookup: lookup)
    }

    private static func text(_ body: SpeclyCore.Body) -> String {
        switch body {
        case let .json(text), let .raw(text, _): text
        default: ""
        }
    }
}

/// The session's token status: `Signed in as admin · expires in 24 s`, `Session cookie` or
/// `Not signed in`, with Copy token, Sign in again (the old Test login) and Sign out. A failed
/// sign-in shows its reason below; a fresh one shows the token details.
struct TokenStatusRow: View {
    @Bindable var model: AppModel
    let flow: Auth

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                Image(systemName: state == nil ? "key" : "key.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(state == nil ? Palette.faint.color : Palette.ok.color)
                    .accessibilityHidden(true)
                // Ticks once a second while a token has an expiry; a text change, not motion.
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(verbatim: statusText(at: context.date))
                        .font(Typo.digits(12))
                        .foregroundStyle(state == nil ? Palette.muted.color : Palette.ink.color)
                        .lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: Space.s)
                if let token = state?.accessToken {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(token, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc").font(.system(size: 11))
                    }
                    .buttonStyle(.specly(.ghost, size: .small))
                    .help("Copy token")
                    .accessibilityLabel("Copy token")
                }
                Button {
                    let flow = flow
                    Task { await model.runTestLogin(flow) }
                } label: {
                    HStack(spacing: 5) {
                        if isRunning { ProgressView().controlSize(.mini) }
                        Text(state == nil ? "Sign in" : "Sign in again")
                    }
                    .fixedSize()
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .disabled(isRunning)
                .help(model.activeIdentity.map { String(localized: "Sign in now as \($0); the token is kept for the next sends") }
                      ?? String(localized: "Sign in now; the token is kept for the next sends"))
                if state != nil {
                    Button("Sign out") { Task { await model.signOut() } }
                        .buttonStyle(.specly(.ghost, size: .small))
                        .fixedSize()
                        .help("Drop this account's token and cookies")
                }
            }
            .padding(.horizontal, Space.m)
            .frame(minHeight: 36)
            .speclyCard()
            switch model.loginTest {
            case let .done(state): TokenSummary(state: state)
            case let .failed(message):
                Label(message, systemImage: "xmark.octagon")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.bad.color)
                    .padding(Space.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.badSoft.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                    .textSelection(.enabled)
            default: EmptyView()
            }
        }
    }

    private var state: TokenState? { model.tokenStatus }

    private var isRunning: Bool {
        if case .running = model.loginTest { return true }
        return false
    }

    private func statusText(at now: Date) -> String {
        guard let state else { return String(localized: "Not signed in") }
        let who = model.activeIdentity.map { String(localized: "Signed in as \($0)") } ?? String(localized: "Signed in")
        if state.accessToken == nil { return String(localized: "Session cookie") + (model.activeIdentity.map { " · \($0)" } ?? "") }
        guard let expiresAt = state.expiresAt else { return who + " · " + String(localized: "no expiry given") }
        let seconds = Int(expiresAt.timeIntervalSince(now).rounded(.down))
        if seconds <= 0 { return who + " · " + String(localized: "expired, renews on the next send") }
        return who + " · " + (seconds < 120 ? String(localized: "expires in \(seconds) s") : String(localized: "expires in \(seconds / 60) min"))
    }
}

/// The token a sign-in returned: masked, its expiry, and a JWT's claims.
struct TokenSummary: View {
    let state: TokenState

    var body: some View {
        FormCard {
            if let token = state.accessToken {
                FormRow(String(localized: "Access token")) {
                    Text(verbatim: JWT.masked(token)).font(Typo.codeSmall).textSelection(.disabled)
                }
            } else {
                FormRow(String(localized: "Session")) {
                    Text("Cookie session, \(state.cookies.count) cookies").font(Typo.callout)
                }
            }
            FormRow(String(localized: "Expires")) {
                Text(verbatim: expiryText).font(Typo.digits(12))
            }
            if let refresh = state.refreshToken {
                FormRow(String(localized: "Refresh token")) { Text(verbatim: JWT.masked(refresh)).font(Typo.codeSmall) }
            }
            if let token = state.accessToken, let jwt = JWT(token) {
                ForEach(Array(jwt.claims.enumerated()), id: \.offset) { _, claim in
                    FormRow(claim.name) {
                        Text(verbatim: claimText(claim))
                            .font(Typo.codeSmall)
                            .lineLimit(2)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var expiryText: String {
        guard let expiresAt = state.expiresAt else { return String(localized: "no expiry given") }
        let seconds = Int(expiresAt.timeIntervalSince(state.obtainedAt).rounded())
        return String(localized: "in \(seconds) s, at \(expiresAt.formatted(date: .omitted, time: .standard))")
    }

    private func claimText(_ claim: (name: String, value: String)) -> String {
        guard ["exp", "iat", "nbf"].contains(claim.name), let seconds = Double(claim.value) else { return claim.value }
        return claim.value + "  (" + Date(timeIntervalSince1970: seconds).formatted(date: .abbreviated, time: .standard) + ")"
    }
}
