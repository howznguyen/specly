import SpeclyAuth
import SpeclyCore
import SwiftUI

/// The Headers tab: the request's own headers as a table, then the headers Specly adds when
/// sending (from the body, auth, the spec and the connection), muted, with their source. Auto
/// headers can be overridden with a row of the same name; Accept can be turned off.
struct HeadersTab: View {
    @Bindable var model: AppModel
    @State private var auto: [EffectiveHeader] = []

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            KVTable(title: String(localized: "Headers"), rows: model.rowsBinding(.header), options: model.tableOptions(.header))
            if !autoRows.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack {
                        SectionLabel(text: String(localized: "Sent automatically"))
                        Spacer()
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(autoRows.enumerated()), id: \.offset) { index, header in
                            if index > 0 { Divider().overlay(Palette.line.color) }
                            AutoHeaderRow(header: header, off: isOff(header),
                                          toggle: canTurnOff(header) ? { toggle(header) } : nil,
                                          override: header.control == .override ? { override(header) } : nil)
                        }
                    }
                    .speclyCard()
                }
            }
        }
        .task(id: previewKey) { await refresh() }
    }

    /// Headers Specly adds; the request's own rows are in the table above. The Accept the app
    /// adds from the spec is a request header to the transport, shown here as an auto header.
    private var autoRows: [EffectiveHeader] {
        let off = model.currentDraft?.disabledAutoHeaders ?? []
        let tableNames = Set(model.rows(.header).filter(\.enabled).map { $0.name.lowercased() })
        var rows = auto.compactMap { header -> EffectiveHeader? in
            if header.control != .row { return header }
            guard header.name.lowercased() == "accept", !tableNames.contains("accept") else { return nil }
            var accept = header
            accept.source = .spec
            accept.control = .override
            accept.detail = String(localized: "the spec's success response type")
            return accept
        }
        // A turned-off Accept stays listed (struck through) so it can be turned on again.
        if off.contains("accept"), !rows.contains(where: { $0.name.lowercased() == "accept" }), let accept = model.currentDraft?.accept {
            rows.insert(EffectiveHeader(name: "Accept", value: accept, source: .spec, control: .override,
                                        detail: String(localized: "the spec's success response type")), at: min(1, rows.count))
        }
        return rows
    }

    private var previewKey: String {
        guard let draft = model.currentDraft else { return "" }
        let request = draft.resolved(baseURL: model.baseURL)
        return "\(request.url)|\(request.headers.map { $0.name + ":" + $0.value })|\(request.body.typeName)|\(model.effectiveAuth.auth)|\(model.tokenStatus != nil)"
    }

    private func refresh() async {
        guard let draft = model.currentDraft else { auto = []; return }
        let context = await model.previewContext()
        auto = await EffectiveHeadersBridge.preview(request: draft.resolved(baseURL: model.baseURL), auth: model.effectiveAuth.auth,
                                                    resolver: context.resolver, cookieJar: context.cookieJar,
                                                    tokenState: model.tokenStatus, specHeaders: context.specHeaders)
    }

    private func isOff(_ header: EffectiveHeader) -> Bool {
        model.currentDraft?.disabledAutoHeaders.contains(header.name.lowercased()) ?? false
    }

    private func canTurnOff(_ header: EffectiveHeader) -> Bool { header.name.lowercased() == "accept" }

    private func toggle(_ header: EffectiveHeader) {
        guard var draft = model.currentDraft else { return }
        let name = header.name.lowercased()
        if draft.disabledAutoHeaders.contains(name) { draft.disabledAutoHeaders.remove(name) } else { draft.disabledAutoHeaders.insert(name) }
        model.currentDraft = draft
    }

    /// Adds a row of the same name with the current value, which then wins.
    private func override(_ header: EffectiveHeader) {
        var rows = model.rows(.header)
        guard !rows.contains(where: { $0.name.lowercased() == header.name.lowercased() }) else { return }
        let masked = header.value.contains("•") || header.value.contains("{{accessToken}}") || header.value.hasSuffix("…")
        rows.append(KVRow(name: header.name, value: masked ? "" : header.value))
        model.setRows(rows, .header)
    }
}

/// One auto header: name and value muted, its source, and Override (or on/off for Accept).
private struct AutoHeaderRow: View {
    let header: EffectiveHeader
    let off: Bool
    let toggle: (() -> Void)?
    let override: (() -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Group {
                if let toggle {
                    Button(action: toggle) {
                        Image(systemName: off ? "square" : "checkmark.square")
                            .foregroundStyle(Palette.faint.color)
                    }
                    .buttonStyle(.plain)
                    .help(off ? String(localized: "Send \(header.name) again") : String(localized: "Do not send \(header.name)"))
                    .accessibilityLabel(off ? String(localized: "\(header.name), off") : String(localized: "\(header.name), on"))
                } else {
                    Image(systemName: header.control == .fixed ? "lock" : "arrow.turn.down.right")
                        .font(.system(size: 10))
                        .foregroundStyle(Palette.faint.color)
                        .help(header.control == .fixed ? String(localized: "Set by the connection") : String(localized: "Added when sent"))
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 30, alignment: .leading)
            Text(verbatim: header.name)
                .font(Typo.codeSmall.weight(.medium))
                .foregroundStyle(Palette.muted.color)
                .strikethrough(off)
                .lineLimit(1)
                .frame(minWidth: 64, maxWidth: 160, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: header.value)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.faint.color)
                    .strikethrough(off)
                    .lineLimit(1).truncationMode(.middle)
                Text(verbatim: sourceText).font(Typo.caption).foregroundStyle(Palette.faint.color).lineLimit(1)
                    .help(header.detail ?? sourceText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let override {
                Button(String(localized: "Override"), action: override)
                    .buttonStyle(.plain)
                    .font(Typo.caption.weight(.medium))
                    .foregroundStyle(Theme.shared.accent.base.color)
                    .help(String(localized: "Add a \(header.name) row of your own; it is sent instead"))
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.xs + Space.xxs)
        // One label and one hint for the row (a tooltip on the row repeated in every child).
        .accessibilityElement(children: .contain)
        .accessibilityLabel(off ? String(localized: "\(header.name), \(header.value), off") : "\(header.name), \(header.value)")
        .accessibilityHint(sourceText)
    }

    private var sourceText: String {
        let source: String = switch header.source {
        case .user: String(localized: "your row")
        case .spec: String(localized: "spec")
        case .body: String(localized: "body")
        case .auth: String(localized: "auth")
        case .cookie: String(localized: "cookie")
        case .transport: String(localized: "connection")
        }
        return header.detail.map { "\(source) · \($0)" } ?? source
    }
}
