import AppKit
import Observation
import SwiftUI

/// Data backing `DriftView` in both Mock mode (sample data) and Live mode (real response validation).
struct DriftContext: Sendable, Hashable {
    let method: HTTPMethod
    let path: String
    let statusCode: Int
    let statusText: String
    let checkedAgainst: String
    let rows: [DriftRow]
    let isLive: Bool

    static let mock = DriftContext(
        method: .GET,
        path: "/users/{id}",
        statusCode: 200,
        statusText: "OK",
        checkedAgainst: "#/components/schemas/User · openapi.json",
        rows: MockData.driftRows,
        isLive: false
    )

    static func emptyLive(method: HTTPMethod, path: String) -> DriftContext {
        DriftContext(
            method: method,
            path: path,
            statusCode: 0,
            statusText: "",
            checkedAgainst: String(localized: "No response yet"),
            rows: [],
            isLive: true
        )
    }

    static func live(sample: ResponseDisplay, method: HTTPMethod, path: String) -> DriftContext {
        var rows: [DriftRow] = []
        var seenFields: Set<String> = []
        var usedRowIDs: Set<String> = []

        for (index, issue) in sample.issues.enumerated() {
            let fieldName = issue.field.isEmpty ? "response#\(index + 1)" : issue.field
            let baseNormalized = fieldName.hasPrefix("/") ? String(fieldName.dropFirst()) : fieldName
            var uniqueField = baseNormalized
            var suffix = 2
            while usedRowIDs.contains(uniqueField) {
                uniqueField = "\(baseNormalized) (#\(suffix))"
                suffix += 1
            }
            usedRowIDs.insert(uniqueField)

            let result: DriftRow.Result = issue.kind == .warning ? .warning : .mismatch
            let label = Self.shortLabel(for: issue.message, result: result)
            rows.append(DriftRow(
                field: uniqueField,
                spec: issue.message,
                actual: Self.actualHint(for: baseNormalized, rawBody: sample.rawBody ?? sample.body, message: issue.message),
                result: result,
                label: label
            ))
            seenFields.insert(baseNormalized)
            if let rootKey = baseNormalized.split(separator: "/").first.map(String.init) {
                seenFields.insert(rootKey)
            }
        }

        // Append top-level JSON fields that did not trigger an issue as matched rows so the
        // table gives a complete field-by-field view of the response.
        if let raw = (sample.rawBody ?? sample.body).data(using: .utf8),
           let obj = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] {
            for key in obj.keys.sorted() where !seenFields.contains(key) {
                let valueDesc = Self.compactJSONValue(obj[key])
                let typeName = Self.inferredType(obj[key])
                rows.append(DriftRow(
                    field: key,
                    spec: typeName,
                    actual: valueDesc,
                    result: .match,
                    label: String(localized: "Match")
                ))
            }
        }

        return DriftContext(
            method: method,
            path: path,
            statusCode: sample.statusCode,
            statusText: sample.statusText,
            checkedAgainst: sample.checkedAgainst,
            rows: rows,
            isLive: true
        )
    }

    private static func shortLabel(for message: String, result: DriftRow.Result) -> String {
        let lower = message.lowercased()
        if lower.contains("missing") || lower.contains("required") { return String(localized: "Missing") }
        if lower.contains("enum") { return String(localized: "Not in enum") }
        if lower.contains("format") { return String(localized: "Wrong format") }
        if lower.contains("not declared") || lower.contains("undeclared") { return String(localized: "Undeclared") }
        if lower.contains("expected") || lower.contains("type") || lower.contains("got ") { return String(localized: "Wrong type") }
        return result == .warning ? String(localized: "Warning") : String(localized: "Mismatch")
    }

    private static func actualHint(for field: String, rawBody: String, message: String) -> String {
        if message.lowercased().contains("missing") { return String(localized: "missing") }
        guard let data = rawBody.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) else {
            return "—"
        }
        let parts = field.split(separator: "/").map(String.init)
        var current: Any = root
        for part in parts {
            if let dict = current as? [String: Any], let next = dict[part] {
                current = next
            } else if let arr = current as? [Any], let idx = Int(part), arr.indices.contains(idx) {
                current = arr[idx]
            } else {
                return "—"
            }
        }
        return compactJSONValue(current)
    }

    private static func compactJSONValue(_ value: Any?) -> String {
        guard let value else { return "null" }
        if value is NSNull { return "null" }
        if let s = value as? String { return "\"\(s)\"" }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return n.stringValue
        }
        if let arr = value as? [Any] { return "[\(arr.count) items]" }
        if let dict = value as? [String: Any] { return "{\(dict.count) keys}" }
        return String(describing: value)
    }

    private static func inferredType(_ value: Any?) -> String {
        guard let value else { return "null" }
        if value is NSNull { return "null" }
        if value is String { return "string" }
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return "boolean" }
            return floor(n.doubleValue) == n.doubleValue ? "integer" : "number"
        }
        if value is [Any] { return "array" }
        if value is [String: Any] { return "object" }
        return "value"
    }
}

/// Selection held in an observable object, so each table cell re-renders itself when the
/// selection moves (cells read it directly; Table does not refresh cells for a captured flag).
@MainActor
@Observable
final class DriftSelection {
    var id: DriftRow.ID?
    init(id: DriftRow.ID? = nil) { self.id = id }
}

/// Field-by-field comparison of spec and actual response, with a detail panel for the
/// selected field.
///
/// SwiftUI `Table`: tens of rows per response, native column resizing, keyboard selection.
struct DriftView: View {
    enum Filter: Hashable { case all, mismatch, warning, match }

    var context: DriftContext = .mock
    var compact = false
    @State private var filter: Filter = .all
    @State private var picked: DriftSelection
    @State private var toasts = StateToastCenter()

    init(context: DriftContext = .mock, compact: Bool = false) {
        self.context = context
        self.compact = compact
        _picked = State(initialValue: DriftSelection(id: context.rows.first?.id))
    }

    private var rows: [DriftRow] {
        context.rows.filter { row in
            switch filter {
            case .all: true
            case .mismatch: row.result == .mismatch
            case .warning: row.result == .warning
            case .match: row.result == .match
            }
        }
    }

    private func count(_ result: DriftRow.Result) -> Int {
        context.rows.filter { $0.result == result }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !compact { header }
            HStack {
                SpeclySegmented(selection: $filter, items: [
                    .init(value: .all, title: String(localized: "All"), count: context.rows.count),
                    .init(value: .mismatch, title: String(localized: "Mismatches"), count: count(.mismatch), tone: .bad),
                    .init(value: .warning, title: String(localized: "Warnings"), count: count(.warning), tone: .warn),
                    .init(value: .match, title: String(localized: "Matches"), count: count(.match), tone: .ok),
                ], compact: compact)
                Spacer()
            }
            .padding(Space.m)

            if context.rows.isEmpty {
                VStack(spacing: Space.s) {
                    Image(systemName: "tablecells")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(Palette.faint.color)
                    Text(context.statusCode == 0
                         ? String(localized: "Send a request first to compare its response against the spec.")
                         : String(localized: "No structured JSON fields to compare for this response."))
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if compact {
                VStack(spacing: 0) {
                    table
                    Divider().overlay(Palette.line.color)
                    detail.frame(height: 210)
                }
            } else {
                HSplitView {
                    table.frame(minWidth: 520)
                    detail.frame(minWidth: 280, idealWidth: 320, maxWidth: 380)
                }
            }
        }
        .background(Palette.pane.color)
        .overlay(alignment: .bottomTrailing) {
            StateToastStack(center: toasts)
        }
    }

    private var header: some View {
        HStack(spacing: Space.m) {
            MethodBadge(method: context.method, width: nil)
            Text(verbatim: context.path).font(Typo.code)
            if context.statusCode > 0 {
                StatusPill(
                    tone: context.statusCode < 300 ? .ok : context.statusCode < 500 ? .warn : .bad,
                    text: "\(context.statusCode) \(context.statusText)",
                    showsDot: false,
                    monospacedDigits: true
                )
                Text("against ").foregroundStyle(Palette.muted.color)
                    + Text(verbatim: context.checkedAgainst).font(Typo.codeSmall)
            } else {
                Text(verbatim: context.checkedAgainst).foregroundStyle(Palette.muted.color)
            }
            Spacer()
        }
        .font(Typo.callout)
        .padding([.horizontal, .top], Space.l)
    }

    private var table: some View {
        Table(rows, selection: $picked.id) {
            TableColumn("Field") { row in
                DriftCell(row: row, column: .field, picked: picked)
            }
            .width(min: 110, ideal: 135)
            TableColumn("Spec says") { row in
                DriftCell(row: row, column: .spec, picked: picked)
            }
            .width(min: 140, ideal: 195)
            TableColumn("Actual") { row in
                DriftCell(row: row, column: .actual, picked: picked)
            }
            .width(min: 220, ideal: 280)
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .scrollContentBackground(.hidden)
    }

    private func tone(_ result: DriftRow.Result) -> Tone { result.tone }

    @ViewBuilder
    private var detail: some View {
        if let row = context.rows.first(where: { $0.id == picked.id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.m) {
                    HStack(spacing: Space.s) {
                        Text(verbatim: row.field).font(Typo.code.weight(.semibold))
                        TagBadge(text: row.label.uppercased(), tone: tone(row.result))
                        Spacer()
                    }
                    factGrid(row)
                    if row.result != .match {
                        SectionLabel(text: String(localized: "Actions"))
                        VStack(spacing: 2) {
                            ActionRow(
                                symbol: "paperplane",
                                title: String(localized: "Copy report for backend"),
                                detail: String(localized: "Copy a Markdown bug report with the endpoint, status and field mismatch")
                            ) {
                                let md = """
                                **Spec \(row.label.lowercased())** · `\(context.method.rawValue) \(context.path)` (\(context.statusCode) \(context.statusText))

                                - **Field:** `\(row.field)`
                                - **Spec:** \(row.spec)
                                - **Actual:** `\(row.actual)`
                                """
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(md, forType: .string)
                                toasts.push(String(localized: "Copied Markdown report"), symbol: "doc.on.clipboard", tone: .ok, key: "drift-copy")
                            }
                            ActionRow(
                                symbol: "doc.on.doc",
                                title: String(localized: "Copy field path"),
                                detail: String(localized: "Copy the JSON field path for this finding")
                            ) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(row.field, forType: .string)
                                toasts.push(String(localized: "Copied \(row.field)"), symbol: "doc.on.doc", tone: .ok, key: "drift-field")
                            }
                        }
                    }
                }
                .padding(Space.l)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Palette.window.color)
            .id(row.id)
            .transition(.opacity)
        } else {
            Text("Select a field to see details")
                .font(Typo.callout)
                .foregroundStyle(Palette.muted.color)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.window.color)
        }
    }

    private func factGrid(_ row: DriftRow) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: Space.m, verticalSpacing: Space.s) {
            GridRow {
                Text("Spec").foregroundStyle(Palette.muted.color)
                Text(verbatim: row.spec).font(Typo.codeSmall)
            }
            GridRow {
                Text("Actual").foregroundStyle(Palette.muted.color)
                Text(verbatim: row.actual).font(Typo.codeSmall).foregroundStyle(tone(row.result).foreground)
            }
        }
        .font(Typo.callout)
        .padding(Space.m)
        .speclyCard()
    }
}

/// A row-shaped action with an icon, title and one line of detail.
struct ActionRow: View {
    let symbol: String
    let title: String
    let detail: String
    var pro = false
    var action: () -> Void = {}
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s) {
                Image(systemName: symbol)
                    .frame(width: 18)
                    .foregroundStyle(Theme.shared.accent.base.color)
                Text(title).font(Typo.callout.weight(.medium))
                if pro { TagBadge(text: "PRO", tone: .accent) }
                Spacer(minLength: 0)
            }
            .padding(Space.s)
            .background(hovering ? Palette.selection.color : Color.clear, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(detail)
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}

extension DriftRow.Result {
    var tone: Tone {
        switch self {
        case .match: .ok
        case .mismatch: .bad
        case .warning: .warn
        }
    }

    var symbol: String {
        switch self {
        case .match: "checkmark.circle.fill"
        case .mismatch: "xmark.octagon.fill"
        case .warning: "exclamationmark.triangle.fill"
        }
    }
}

/// One drift table cell. On a selected row in the key window (system accent fill) it switches
/// to the on-selection colour and rings the result icon, as the sidebar rows do.
private struct DriftCell: View {
    enum Column { case field, spec, actual }
    let row: DriftRow
    let column: Column
    let picked: DriftSelection
    @Environment(\.controlActiveState) private var activeState

    var body: some View {
        let emphasized = picked.id == row.id && activeState != .inactive
        switch column {
        case .field:
            HStack(spacing: 6) {
                Image(systemName: row.result.symbol)
                    .font(.system(size: 11))
                    .foregroundStyle(row.result.tone.foreground)
                    .padding(emphasized ? 1 : 0)
                    .background { if emphasized { Circle().fill(OnSelection.text) } }
                    .accessibilityLabel(row.label)
                Text(verbatim: row.field).font(Typo.codeSmall.weight(.medium))
                    .foregroundStyle(emphasized ? OnSelection.text : Palette.ink.color)
            }
        case .spec:
            Text(verbatim: row.spec).font(Typo.callout)
                .foregroundStyle(emphasized ? OnSelection.text : Palette.muted.color)
                .lineLimit(1)
                .truncationMode(.tail)
        case .actual:
            HStack(spacing: 6) {
                Text(verbatim: row.actual).font(Typo.codeSmall)
                    .foregroundStyle(emphasized ? OnSelection.text : row.result == .match ? Palette.ink.color : row.result.tone.foreground)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if row.result != .match {
                    TagBadge(text: row.label.uppercased(), tone: row.result.tone, emphasized: emphasized)
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)
                }
            }
        }
    }
}
