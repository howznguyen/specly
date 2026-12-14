import AppKit
import SpeclyHTTP
import SwiftUI

/// Inspect, filter, add, edit, and delete cookies in the active session's cookie jar.
struct CookieManagerSheet: View {
    @Bindable var model: AppModel
    var onClose: () -> Void = {}

    @State private var jar: CookieJar?
    @State private var cookies: [Cookie] = []
    @State private var searchText = ""
    @State private var selectedDomain: String?
    @State private var editorMode: EditorMode?

    fileprivate enum EditorMode: Identifiable {
        case add(defaultDomain: String)
        case edit(Cookie)

        var id: String {
            switch self {
            case .add: "add"
            case let .edit(c): "\(c.domain)|\(c.path)|\(c.name)"
            }
        }
    }

    private var filteredCookies: [Cookie] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return cookies }
        return cookies.filter { cookie in
            cookie.name.lowercased().contains(q)
                || cookie.value.lowercased().contains(q)
                || cookie.domain.lowercased().contains(q)
                || cookie.path.lowercased().contains(q)
        }
    }

    private var domains: [String] {
        Array(Set(filteredCookies.map(\.domain))).sorted()
    }

    private var visibleCookies: [Cookie] {
        let base: [Cookie]
        if let selectedDomain, domains.contains(selectedDomain) {
            base = filteredCookies.filter { $0.domain == selectedDomain }
        } else {
            base = filteredCookies
        }
        return base.sorted { a, b in
            if a.domain != b.domain { return a.domain < b.domain }
            if a.path != b.path { return a.path < b.path }
            return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
        }
    }

    private var defaultDomain: String {
        if let selectedDomain, !selectedDomain.isEmpty { return selectedDomain }
        if let host = URL(string: model.baseURL)?.host, !host.isEmpty { return host }
        return domains.first ?? "localhost"
    }

    private var sessionSubtitle: String {
        let who = model.activeIdentity.map { String(localized: "account \($0)") } ?? String(localized: "default account")
        let env = model.baseURL.isEmpty ? String(localized: "this workspace") : model.baseURL
        return String(localized: "Cookie jar for \(who) on \(env).")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            header
            searchBar
            contentSplit
                .frame(height: 360)
            footer
        }
        .padding(Space.xl)
        .frame(width: 740)
        .sheetBackground()
        .task {
            await loadJar()
        }
        .sheet(item: $editorMode) { mode in
            CookieEditorForm(
                mode: mode,
                onSave: { original, updated in
                    guard let jar else { return }
                    if let original,
                       original.name != updated.name || original.domain != updated.domain || original.path != updated.path {
                        jar.delete(name: original.name, domain: original.domain, path: original.path)
                    }
                    jar.upsert(updated)
                    reloadCookies()
                    editorMode = nil
                },
                onCancel: { editorMode = nil }
            )
            .speclyTheme()
        }
    }

    // MARK: Header & Search

    private var header: some View {
        HStack(alignment: .top, spacing: Space.m) {
            VStack(alignment: .leading, spacing: Space.xxs) {
                HStack(spacing: Space.s) {
                    Text("Cookies")
                        .font(Typo.title)
                    Text("\(cookies.count)")
                        .font(Typo.digits(11.5, weight: .medium))
                        .foregroundStyle(Palette.muted.color)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Palette.selection.color, in: Capsule())
                }
                Text(sessionSubtitle)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: Space.s)
            HStack(spacing: Space.xs) {
                Button {
                    editorMode = .add(defaultDomain: defaultDomain)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text(String(localized: "Add Cookie"))
                    }
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .disabled(jar == nil)

                Button(String(localized: "Clear All")) {
                    jar?.clearAll()
                    selectedDomain = nil
                    reloadCookies()
                }
                .buttonStyle(.specly(.ghost, size: .small))
                .disabled(cookies.isEmpty)
            }
        }
    }

    private var searchBar: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12))
                .foregroundStyle(Palette.faint.color)
                .accessibilityHidden(true)
            TextField(
                "",
                text: $searchText,
                prompt: Text(String(localized: "Filter by domain, name, value, or path")).foregroundStyle(Palette.faint.color)
            )
            .labelsHidden()
            .textFieldStyle(.plain)
            .font(Typo.body)
            .foregroundStyle(Palette.ink.color)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(Palette.faint.color)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Clear search"))
            }
        }
        .padding(.horizontal, Space.s)
        .frame(height: 30)
        .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                .strokeBorder(Palette.line.color, lineWidth: 1)
        )
    }

    // MARK: Split List

    private var contentSplit: some View {
        HStack(spacing: 0) {
            domainSidebar
                .frame(width: 204)
            Rectangle()
                .fill(Palette.line.color)
                .frame(width: 1)
            cookieListPane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.pane.color, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                .strokeBorder(Palette.line.color, lineWidth: 1)
        )
    }

    private var domainSidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                domainRow(
                    title: String(localized: "All Domains"),
                    count: filteredCookies.count,
                    selected: selectedDomain == nil || !domains.contains(selectedDomain ?? ""),
                    canClear: false,
                    onSelect: { selectedDomain = nil },
                    onClear: {}
                )
                if !domains.isEmpty {
                    Rectangle()
                        .fill(Palette.line.color)
                        .frame(height: 1)
                        .padding(.vertical, 4)
                        .padding(.horizontal, Space.xs)
                }
                ForEach(domains, id: \.self) { domain in
                    let count = filteredCookies.filter { $0.domain == domain }.count
                    domainRow(
                        title: domain,
                        count: count,
                        selected: selectedDomain == domain,
                        canClear: true,
                        onSelect: { selectedDomain = domain },
                        onClear: {
                            jar?.clearDomain(domain)
                            if selectedDomain == domain { selectedDomain = nil }
                            reloadCookies()
                        }
                    )
                }
            }
            .padding(Space.xs)
        }
        .background(Palette.sidebar.color)
    }

    private func domainRow(
        title: String,
        count: Int,
        selected: Bool,
        canClear: Bool,
        onSelect: @escaping () -> Void,
        onClear: @escaping () -> Void
    ) -> some View {
        HStack(spacing: Space.xs) {
            Button(action: onSelect) {
                HStack(spacing: Space.xs) {
                    Text(title)
                        .font(Typo.callout.weight(selected ? .medium : .regular))
                        .foregroundStyle(selected ? Palette.ink.color : Palette.muted.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    Text("\(count)")
                        .font(Typo.digits(11))
                        .foregroundStyle(Palette.faint.color)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if canClear {
                Button(action: onClear) {
                    Image(systemName: "trash")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.faint.color)
                }
                .buttonStyle(.plain)
                .help(String(localized: "Clear all cookies for \(title)"))
                .accessibilityLabel(String(localized: "Clear cookies for \(title)"))
            }
        }
        .padding(.horizontal, Space.s)
        .frame(height: 28)
        .background(
            selected ? Palette.sidebarSelection.color : .clear,
            in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
        )
    }

    private var cookieListPane: some View {
        Group {
            if visibleCookies.isEmpty {
                VStack(spacing: Space.s) {
                    Image(systemName: "tray")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(Palette.faint.color)
                        .accessibilityHidden(true)
                    Text(cookies.isEmpty
                         ? String(localized: "No cookies stored in this session yet.")
                         : String(localized: "No cookies match the current filter."))
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                    if cookies.isEmpty {
                        Text("Cookies from Set-Cookie responses appear here automatically, or add one manually.")
                            .font(Typo.caption)
                            .foregroundStyle(Palette.faint.color)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(Space.l)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(visibleCookies.enumerated()), id: \.offset) { index, cookie in
                            cookieRow(cookie, divider: index < visibleCookies.count - 1)
                        }
                    }
                }
            }
        }
    }

    private func cookieRow(_ cookie: Cookie, divider: Bool) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                    Text(cookie.name)
                        .font(Typo.codeSmall.weight(.semibold))
                        .foregroundStyle(Palette.ink.color)
                        .lineLimit(1)
                    Text(cookie.domain + cookie.path)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.muted.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: Space.s)
                    HStack(spacing: 4) {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString("\(cookie.name)=\(cookie.value)", forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10.5))
                        }
                        .buttonStyle(.specly(.ghost, size: .small))
                        .help(String(localized: "Copy name=value"))

                        Button(String(localized: "Edit")) {
                            editorMode = .edit(cookie)
                        }
                        .buttonStyle(.specly(.ghost, size: .small))

                        Button {
                            jar?.delete(name: cookie.name, domain: cookie.domain, path: cookie.path)
                            reloadCookies()
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 10.5))
                        }
                        .buttonStyle(.specly(.ghost, size: .small))
                        .help(String(localized: "Delete cookie"))
                    }
                }

                Text(cookie.value.isEmpty ? "<empty>" : cookie.value)
                    .font(Typo.codeSmall)
                    .foregroundStyle(cookie.value.isEmpty ? Palette.faint.color : Palette.ink.color)
                    .lineLimit(2)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Space.s)
                    .padding(.vertical, 5)
                    .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))

                HStack(spacing: 6) {
                    attributeBadge(Self.expiryLabel(cookie.expires))
                    if cookie.httpOnly { attributeBadge("HttpOnly") }
                    if cookie.secure { attributeBadge("Secure") }
                    if let sameSite = cookie.sameSite, !sameSite.isEmpty {
                        attributeBadge("SameSite=\(sameSite)")
                    }
                    if cookie.hostOnly { attributeBadge("Host-only") }
                }
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, 10)

            if divider {
                Rectangle()
                    .fill(Palette.line.color)
                    .frame(height: 1)
                    .padding(.leading, Space.m)
            }
        }
    }

    private func attributeBadge(_ text: String) -> some View {
        Text(text)
            .font(Font.system(size: 10.5, weight: .medium))
            .foregroundStyle(Palette.muted.color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Palette.selection.color, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
    }

    private var footer: some View {
        HStack {
            if let selectedDomain, domains.contains(selectedDomain) {
                Button(String(localized: "Clear \(selectedDomain)")) {
                    jar?.clearDomain(selectedDomain)
                    self.selectedDomain = nil
                    reloadCookies()
                }
                .buttonStyle(.specly(.ghost, size: .small))
            }
            Spacer()
            Button(String(localized: "Done"), action: onClose)
                .buttonStyle(.specly(.primary))
                .keyboardShortcut(.defaultAction)
        }
    }

    // MARK: Data

    private func loadJar() async {
        let active = await model.activeCookieJar()
        jar = active
        reloadCookies()
    }

    private func reloadCookies() {
        cookies = jar?.allCookies() ?? []
        model.activeCookieCount = cookies.count
    }

    private static let expiryFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    private static func expiryLabel(_ date: Date?) -> String {
        guard let date else { return String(localized: "Session") }
        return String(localized: "Expires \(expiryFormatter.string(from: date))")
    }
}

// MARK: - Add / Edit Cookie Sheet

private struct CookieEditorForm: View {
    enum SameSiteChoice: String, CaseIterable {
        case unset = ""
        case lax = "Lax"
        case strict = "Strict"
        case none = "None"

        var title: String {
            switch self {
            case .unset: String(localized: "Unset")
            case .lax: "Lax"
            case .strict: "Strict"
            case .none: "None"
            }
        }
    }

    private let original: Cookie?
    let onSave: (Cookie?, Cookie) -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var value: String
    @State private var domain: String
    @State private var path: String
    @State private var isSession: Bool
    @State private var expires: Date
    @State private var httpOnly: Bool
    @State private var secure: Bool
    @State private var hostOnly: Bool
    @State private var sameSite: SameSiteChoice

    init(mode: CookieManagerSheet.EditorMode, onSave: @escaping (Cookie?, Cookie) -> Void, onCancel: @escaping () -> Void) {
        self.onSave = onSave
        self.onCancel = onCancel
        switch mode {
        case let .add(defaultDomain):
            self.original = nil
            _name = State(initialValue: "")
            _value = State(initialValue: "")
            _domain = State(initialValue: defaultDomain)
            _path = State(initialValue: "/")
            _isSession = State(initialValue: true)
            _expires = State(initialValue: Date().addingTimeInterval(86400 * 7))
            _httpOnly = State(initialValue: false)
            _secure = State(initialValue: false)
            _hostOnly = State(initialValue: true)
            _sameSite = State(initialValue: .unset)
        case let .edit(cookie):
            self.original = cookie
            _name = State(initialValue: cookie.name)
            _value = State(initialValue: cookie.value)
            _domain = State(initialValue: cookie.domain)
            _path = State(initialValue: cookie.path)
            _isSession = State(initialValue: cookie.expires == nil)
            _expires = State(initialValue: cookie.expires ?? Date().addingTimeInterval(86400 * 7))
            _httpOnly = State(initialValue: cookie.httpOnly)
            _secure = State(initialValue: cookie.secure)
            _hostOnly = State(initialValue: cookie.hostOnly)
            let ss = cookie.sameSite?.lowercased() ?? ""
            let mapped: SameSiteChoice = ss == "lax" ? .lax : ss == "strict" ? .strict : ss == "none" ? .none : .unset
            _sameSite = State(initialValue: mapped)
        }
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !domain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text(original == nil ? String(localized: "Add Cookie") : String(localized: "Edit Cookie"))
                .font(Typo.title)

            FormCard {
                FormRow(String(localized: "Name")) {
                    TextField("session_id", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .font(Typo.codeSmall)
                }
                FormRow(String(localized: "Value")) {
                    TextField("value", text: $value)
                        .textFieldStyle(.roundedBorder)
                        .font(Typo.codeSmall)
                }
                FormRow(String(localized: "Domain")) {
                    TextField("api.example.com", text: $domain)
                        .textFieldStyle(.roundedBorder)
                        .font(Typo.codeSmall)
                }
                FormRow(String(localized: "Path")) {
                    TextField("/", text: $path)
                        .textFieldStyle(.roundedBorder)
                        .font(Typo.codeSmall)
                }
                FormRow(String(localized: "Expires")) {
                    HStack(spacing: Space.s) {
                        Toggle(String(localized: "Session cookie"), isOn: $isSession)
                            .toggleStyle(.checkbox)
                        if !isSession {
                            DatePicker("", selection: $expires, displayedComponents: [.date, .hourAndMinute])
                                .labelsHidden()
                                .datePickerStyle(.compact)
                        }
                    }
                }
                FormRow(String(localized: "SameSite")) {
                    SpeclySegmented(
                        selection: $sameSite,
                        items: SameSiteChoice.allCases.map { .init(value: $0, title: $0.title) },
                        compact: true
                    )
                }
                FormRow(String(localized: "Flags")) {
                    HStack(spacing: Space.m) {
                        Toggle("HttpOnly", isOn: $httpOnly).toggleStyle(.checkbox)
                        Toggle("Secure", isOn: $secure).toggleStyle(.checkbox)
                        Toggle("Host-only", isOn: $hostOnly).toggleStyle(.checkbox)
                    }
                }
            }

            HStack {
                Spacer()
                Button(String(localized: "Cancel"), action: onCancel)
                    .buttonStyle(.specly(.secondary))
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "Save")) {
                    let cleanPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cookie = Cookie(
                        name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                        value: value,
                        domain: domain.trimmingCharacters(in: .whitespacesAndNewlines),
                        hostOnly: hostOnly,
                        path: cleanPath.isEmpty ? "/" : cleanPath,
                        expires: isSession ? nil : expires,
                        secure: secure,
                        httpOnly: httpOnly,
                        sameSite: sameSite == .unset ? nil : sameSite.rawValue,
                        created: original?.created ?? Date()
                    )
                    onSave(original, cookie)
                }
                .buttonStyle(.specly(.primary))
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(Space.xl)
        .frame(width: 480)
        .sheetBackground()
    }
}
