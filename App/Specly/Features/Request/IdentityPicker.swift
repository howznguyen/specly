import SwiftUI

/// `as: admin ▾` on the URL bar: the identity requests run as on the current server. Pick one,
/// add, rename or delete. Each identity keeps its own credentials (secrets in the Keychain),
/// token and cookies. A native menu, so it opens and closes without added motion.
struct IdentityPicker: View {
    @Bindable var model: AppModel
    let store: AuthSettingsStore

    private enum Prompt: Identifiable {
        case add, rename(String)
        var id: String {
            switch self {
            case .add: "add"
            case let .rename(name): "rename-" + name
            }
        }
    }

    @State private var prompt: Prompt?
    @State private var name = ""
    @State private var deleting: String?

    private var identities: [String] { store.identities(in: model.baseURL).map(\.name) }
    private var active: String? { model.activeIdentity }

    var body: some View {
        Menu {
            Picker("Identity", selection: Binding(get: { active }, set: { name in model.selectIdentity(name); Task { await model.refreshTokenStatus() } })) {
                Text("Default (no account)").tag(String?.none)
                ForEach(identities, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Add account…") { name = ""; prompt = .add }
            if let active {
                Button("Rename \(active)…") { name = active; prompt = .rename(active) }
                Button("Delete \(active)…", role: .destructive) { deleting = active }
            }
        } label: {
            // A borderless menu button shows one title and an icon. With no identities yet it is
            // the icon alone, so the URL keeps its room in a narrow pane.
            Label(active.map { String(localized: "as: \($0)") } ?? String(localized: "as: default"), systemImage: active == nil ? "person.crop.circle.dashed" : "person.crop.circle")
                .labelStyle(.titleAndIcon)
                .font(Typo.callout)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .tint(Palette.muted.color)
        .fixedSize()
        .help(active.map { String(localized: "Requests run as \($0) on this server. Each identity has its own credentials and token.") }
              ?? String(localized: "Requests use this server's default credentials. Add identities to switch between accounts."))
        .accessibilityLabel(active.map { String(localized: "Account: \($0)") } ?? String(localized: "Account: default, no account chosen"))
        .alert(promptTitle, isPresented: Binding(get: { prompt != nil }, set: { if !$0 { prompt = nil } })) {
            TextField("Name", text: $name)
            Button(promptAction) { commit() }
                .disabled(name.trimmingCharacters(in: .whitespaces).hasPrefix("@"))
            Button("Cancel", role: .cancel) { prompt = nil }
        } message: {
            Text("Letters, digits, - and _, not starting with @ (reserved). For example admin, member, readonly.")
        }
        .confirmationDialog(deleting.map { String(localized: "Delete identity \($0)?") } ?? "",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) {
                if let deleting { store.deleteIdentity(deleting, in: model.baseURL); model.authChanged() }
                deleting = nil
            }
        } message: {
            Text("Its credentials are removed from the Keychain.")
        }
    }

    private var promptTitle: String {
        if case let .rename(old) = prompt { return String(localized: "Rename \(old)") }
        return String(localized: "New account on this server")
    }

    private var promptAction: String {
        if case .rename = prompt { return String(localized: "Rename") }
        return String(localized: "Add")
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { prompt = nil; return }
        switch prompt {
        case .add: store.addIdentity(trimmed, in: model.baseURL)
        case let .rename(old): store.renameIdentity(old, to: trimmed, in: model.baseURL)
        case nil: break
        }
        model.authChanged()
        prompt = nil
    }
}
