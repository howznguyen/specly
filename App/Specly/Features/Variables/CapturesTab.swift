import SpeclyCore
import SwiftUI

/// The selected request's captures ("save from response"): each rule runs after every send and stores
/// a value as a variable, with what it did on the last send.
struct CapturesTab: View {
    @Bindable var model: AppModel

    var body: some View {
        let rules = model.currentCaptures
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack {
                SectionLabel(text: String(localized: "Save from response"))
                Spacer()
                Button {
                    model.currentCaptures = rules + [CaptureRule(name: Self.freeName(in: rules), source: .body("$.id"))]
                } label: { Label("Add Capture", systemImage: "plus") }
                    .buttonStyle(.specly(.ghost, size: .small))
            }
            if rules.isEmpty {
                empty
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(rules.enumerated()), id: \.offset) { index, _ in
                        CaptureRow(rule: binding(index), line: model.captureRuns[model.selectedRequestID]?.lines.first { $0.name == rules[index].name },
                                   hasIdentity: model.activeIdentity != nil) {
                            var all = model.currentCaptures
                            all.remove(at: index)
                            model.currentCaptures = all
                        }
                        if index < rules.count - 1 { Divider().overlay(Palette.line.color) }
                    }
                }
                .speclyCard()
                Text("Rules run after every send, on 2xx responses unless set to always. Use the value as {{name}} in any request.")
                    .font(Typo.caption).foregroundStyle(Palette.faint.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var empty: some View {
        VStack(spacing: Space.s) {
            Image(systemName: "tray.and.arrow.down")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Palette.faint.color)
                .accessibilityHidden(true)
            Text("Nothing is saved from this response yet. Right-click a value in the response and choose Save as Variable, or add a capture.")
                .font(Typo.callout).foregroundStyle(Palette.muted.color)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(Space.l)
        .speclyCard()
    }

    private func binding(_ index: Int) -> Binding<CaptureRule> {
        Binding(get: { model.currentCaptures[safe: index] ?? CaptureRule(name: "", source: .status) },
                set: { rule in
                    var all = model.currentCaptures
                    guard all.indices.contains(index) else { return }
                    all[index] = rule
                    model.currentCaptures = all
                })
    }

    static func freeName(in rules: [CaptureRule]) -> String {
        var name = "id"
        var n = 2
        while rules.contains(where: { $0.name == name }) { name = "id\(n)"; n += 1 }
        return name
    }
}

/// One rule: on/off, name, where the value comes from, where it is kept, secret, remove; and below,
/// what it did on the last send.
private struct CaptureRow: View {
    @Binding var rule: CaptureRule
    let line: CaptureRun.Line?
    let hasIdentity: Bool
    let remove: () -> Void

    private enum Kind: Hashable { case body, header, status, cookie }

    private var kind: Kind {
        switch rule.source {
        case .body: .body
        case .header: .header
        case .status: .status
        case .cookie: .cookie
        }
    }

    private var argument: Binding<String> {
        Binding(get: {
            switch rule.source {
            case let .body(path): path
            case let .header(name), let .cookie(name): name
            case .status: ""
            }
        }, set: { text in
            switch rule.source {
            case .body: rule.source = .body(text)
            case .header: rule.source = .header(text)
            case .cookie: rule.source = .cookie(text)
            case .status: break
            }
        })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                Toggle("", isOn: $rule.enabled).toggleStyle(.checkbox).labelsHidden()
                    .accessibilityLabel(String(localized: "Capture \(rule.name) on"))
                CommitFieldBox(text: $rule.name, placeholder: String(localized: "name"), accessibilityLabel: String(localized: "Variable name"))
                    .frame(width: 110)
                Menu {
                    Button("Body (JSONPath)") { rule.source = .body("$.id") }
                    Button("Header") { rule.source = .header("Location") }
                    Button("Status") { rule.source = .status }
                    Button("Cookie") { rule.source = .cookie("session") }
                } label: { Text(kindTitle) }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Where the value comes from")
                if kind != .status {
                    CommitFieldBox(text: argument, placeholder: kind == .body ? "$.id" : String(localized: "name"),
                                   accessibilityLabel: kind == .body ? String(localized: "JSONPath") : String(localized: "Name"))
                } else {
                    Spacer(minLength: 0)
                }
                Menu {
                    Button("This session") { rule.scope = .run }
                    Button("Environment") { rule.scope = .environment }
                    if hasIdentity || rule.scope == .identity { Button("Account") { rule.scope = .identity } }
                    Divider()
                    Toggle("Also on errors (any status)", isOn: Binding(get: { rule.when == .always }, set: { rule.when = $0 ? .always : .success }))
                } label: { Text(scopeTitle) }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Where the value is kept, and on which responses the rule runs")
                Toggle(isOn: $rule.secret) { Image(systemName: rule.secret ? "lock.fill" : "lock.open") }
                    .toggleStyle(.button).buttonStyle(.borderless)
                    .foregroundStyle(rule.secret ? Theme.shared.accent.base.color : Palette.faint.color)
                    .help(rule.secret ? String(localized: "Secret: masked; the Keychain on an environment or account") : String(localized: "Make secret"))
                    .accessibilityLabel(String(localized: "Secret"))
                Button(action: remove) { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).foregroundStyle(Palette.faint.color)
                    .help("Remove this capture")
                    .accessibilityLabel(String(localized: "Remove capture \(rule.name)"))
            }
            result.padding(.leading, 24)
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
    }

    private var kindTitle: String {
        switch kind {
        case .body: String(localized: "Body")
        case .header: String(localized: "Header")
        case .status: String(localized: "Status")
        case .cookie: String(localized: "Cookie")
        }
    }

    private var scopeTitle: String {
        CaptureRun.scopeTitle(rule.scope).capitalizedFirst + (rule.when == .always ? " · " + String(localized: "always") : "")
    }

    @ViewBuilder
    private var result: some View {
        if let line {
            HStack(spacing: Space.xs) {
                Image(systemName: line.ok ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(line.ok ? Palette.ok.color : Palette.warn.color)
                    .accessibilityHidden(true)
                if let shown = line.shown {
                    Text(verbatim: shown).font(Typo.codeSmall).lineLimit(1).truncationMode(.tail)
                }
                Text(verbatim: line.shown == nil ? line.note : "· " + line.note)
                    .foregroundStyle(Palette.muted.color).lineLimit(1)
            }
            .font(Typo.caption)
            .accessibilityElement(children: .combine)
        } else {
            Text("Not run yet: send the request.").font(Typo.caption).foregroundStyle(Palette.faint.color)
        }
    }
}

extension String {
    /// "this session" → "This session".
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
