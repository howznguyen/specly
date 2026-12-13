import AppKit
import SpeclyCore
import SwiftUI

/// One row of a key/value table (query, path, headers, form fields).
struct KVRow: Identifiable, Equatable {
    var id = UUID()
    var enabled = true
    var name = ""
    var value = ""
    /// The row comes from the spec: its name is fixed and it cannot be removed (only turned off).
    var fromSpec = false
    /// A path parameter: always sent, cannot be turned off or removed.
    var locked = false
    var required = false
    /// Small muted type text under the value (`integer · int64`).
    var typeText = ""
    var description: String?
    /// Spec findings and validation notes, shown under the row (warning tone; Send stays possible).
    var findings: [String] = []
    /// Placeholder for the value field.
    var placeholder = ""
}

/// What the table offers while typing and pasting, per table.
struct KVTableOptions {
    /// Shown in the ghost row and used in labels ("parameter", "header", "field").
    var noun: String
    /// Name completions for what has been typed so far.
    var nameCompletions: (String) -> [String] = { _ in [] }
    /// Value completions for a row's name and what has been typed so far.
    var valueCompletions: (String, String) -> [String] = { _, _ in [] }
    /// Turns pasted text into rows (query string, header block, curl -H); empty when it is plain text.
    var parsePaste: (String) -> [SpeclyCore.Parameter] = { _ in [] }
    /// `{{variable}}` lookup for the value cells.
    var lookup: (String) -> VariableInfo = { _ in .runtime("") }
    /// Rows can be added, removed and renamed (false for path parameters and read-only collection tables).
    var editable = true
    /// Values can be typed. Path parameters keep their rows fixed but take values; read-only collection
    /// tables (`editable: false`) are read-only here too unless they say otherwise.
    var valuesEditable: Bool? = nil
    var canTypeValues: Bool { valuesEditable ?? editable }
}

/// The key/value table: on/off, name, value with `{{variables}}`, type and findings, remove.
/// An empty last row adds a row as you type; Return and Tab move between cells; Delete on an
/// empty row removes it; rows reorder by their handle; pasting a query string, a header block
/// or `curl -H` lines into a name cell makes rows; Bulk edit shows the rows as text.
struct KVTable: View {
    let title: String
    @Binding var rows: [KVRow]
    let options: KVTableOptions
    /// Extra controls at the end of the header (Headers: "Show auto headers").
    var accessory: AnyView?
    @State private var bulk = false
    @State private var bulkText = ""
    @State private var ghostName = ""
    @State private var ghostValue = ""
    @State private var focus = Focus()
    @State private var dropTarget: UUID?

    struct Focus: Equatable {
        enum Column { case name, value }
        var row: UUID?
        var column: Column = .name
        var ticket = 0
    }

    /// The ghost row's id, for focus.
    private static let ghost = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                SectionLabel(text: title)
                Spacer()
                if let accessory { accessory }
                if options.editable { bulkToggle }
            }
            if bulk {
                TemplateField(text: Binding(get: { bulkText }, set: { bulkText = $0; applyBulk($0) }),
                              placeholder: String(localized: "name: value, one per line; // turns a row off"),
                              multiline: true, lookup: options.lookup,
                              accessibilityLabel: String(localized: "Bulk edit"))
                    .padding(Space.xs)
                    .frame(minHeight: 120)
                    .speclyCard(fill: Palette.codeBackground.color)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Divider().overlay(Palette.line.color) }
                        rowView(row)
                    }
                    if options.editable {
                        if !rows.isEmpty { Divider().overlay(Palette.line.color) }
                        ghostRow
                    }
                }
                .speclyCard()
                .accessibilityElement(children: .contain)
                .accessibilityLabel(String(localized: "\(title) table"))
            }
        }
    }

    /// The Bulk edit switch, for the section header.
    private var bulkToggle: some View {
        Button(bulk ? String(localized: "Table") : String(localized: "Bulk edit")) {
            if !bulk { bulkText = BulkEdit.print(rows.map { SpeclyCore.Parameter(name: $0.name, value: $0.value, enabled: $0.enabled) }) }
            bulk.toggle()
        }
        .buttonStyle(.plain)
        .font(Typo.caption.weight(.medium))
        .foregroundStyle(Theme.shared.accent.base.color)
        .help("Edit the rows as text: name: value, one per line")
    }

    // MARK: Rows

    @ViewBuilder
    private func rowView(_ row: KVRow) -> some View {
        KVRowView(row: row, options: options,
                  focus: focus,
                  dropTargeted: dropTarget == row.id,
                  set: { change in update(row.id, change) },
                  remove: { remove(row.id, focusPrevious: false) },
                  command: { column, command in handle(command, in: column, of: row.id) },
                  paste: { text in paste(text, at: row.id) })
            .dropDestination(for: String.self) { items, _ in
                guard let raw = items.first, let moved = UUID(uuidString: raw) else { return false }
                move(moved, before: row.id)
                return true
            } isTargeted: { dropTarget = $0 ? row.id : (dropTarget == row.id ? nil : dropTarget) }
    }

    private var ghostRow: some View {
        HStack(alignment: .top, spacing: Space.s) {
            Image(systemName: "plus").font(.system(size: 11)).foregroundStyle(Palette.faint.color)
                .frame(width: 30, height: 22).accessibilityHidden(true)
            KVCell(text: Binding(get: { ghostName }, set: { addFromGhost(name: $0) }),
                   placeholder: String(localized: "Add \(options.noun)"),
                   // No completion here: the first key moves typing into a new row, where it starts.
                   lookup: options.lookup, variables: false,
                   focusTicket: focus.row == Self.ghost && focus.column == .name ? focus.ticket : 0,
                   accessibilityLabel: String(localized: "New \(options.noun) name"),
                   command: { handle($0, in: .name, of: Self.ghost) },
                   paste: { paste($0, at: nil) })
                .frame(minWidth: 64, maxWidth: 160)
            KVCell(text: Binding(get: { ghostValue }, set: { addFromGhost(value: $0) }),
                   placeholder: String(localized: "value"), lookup: options.lookup,
                   focusTicket: focus.row == Self.ghost && focus.column == .value ? focus.ticket : 0,
                   accessibilityLabel: String(localized: "New \(options.noun) value"),
                   command: { handle($0, in: .value, of: Self.ghost) })
        }
        .padding(.horizontal, Space.m)
        .frame(minHeight: 30)
    }

    // MARK: Edits

    private func update(_ id: UUID, _ change: (inout KVRow) -> Void) {
        guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
        change(&rows[index])
    }

    private func addFromGhost(name: String? = nil, value: String? = nil) {
        let row = KVRow(name: name ?? "", value: value ?? "")
        guard !row.name.isEmpty || !row.value.isEmpty else { return }
        rows.append(row)
        ghostName = ""
        ghostValue = ""
        // Typing goes on in the new row, in the same cell.
        requestFocus(row.id, name == nil ? .value : .name)
    }

    private func remove(_ id: UUID, focusPrevious: Bool) {
        guard let index = rows.firstIndex(where: { $0.id == id }), !rows[index].fromSpec, !rows[index].locked else { return }
        rows.remove(at: index)
        if focusPrevious {
            if index > 0 { requestFocus(rows[index - 1].id, .value) } else { requestFocus(Self.ghost, .name) }
        }
    }

    private func move(_ id: UUID, before target: UUID) {
        guard id != target, let from = rows.firstIndex(where: { $0.id == id }) else { return }
        let row = rows.remove(at: from)
        let to = rows.firstIndex(where: { $0.id == target }) ?? rows.count
        rows.insert(row, at: to)
        dropTarget = nil
    }

    private func requestFocus(_ row: UUID, _ column: Focus.Column) {
        focus = Focus(row: row, column: column, ticket: focus.ticket + 1)
    }

    /// Return and Tab walk name → value → next row; Shift-Tab walks back; Delete on an empty
    /// row removes it.
    private func handle(_ command: FieldCommand, in column: Focus.Column, of id: UUID) -> Bool {
        let order = rows.map(\.id) + (options.editable ? [Self.ghost] : [])
        guard let index = order.firstIndex(of: id) else { return false }
        func editableName(_ rowID: UUID) -> Bool { rowID == Self.ghost || !(rows.first { $0.id == rowID }?.fromSpec ?? true) && options.editable }
        switch command {
        case .submit, .tab:
            if column == .name { requestFocus(id, .value); return true }
            guard index + 1 < order.count else { return command == .submit }
            let next = order[index + 1]
            requestFocus(next, editableName(next) ? .name : .value)
            return true
        case .backtab:
            if column == .value, editableName(id) { requestFocus(id, .name); return true }
            guard index > 0 else { return false }
            requestFocus(order[index - 1], .value)
            return true
        case .deleteOnEmpty:
            guard id != Self.ghost, let row = rows.first(where: { $0.id == id }), row.name.isEmpty, row.value.isEmpty else { return false }
            remove(id, focusPrevious: true)
            return true
        }
    }

    /// Pasted text that parses into rows replaces an empty row (or goes after the row).
    private func paste(_ text: String, at id: UUID?) -> Bool {
        let parsed = options.parsePaste(text)
        guard options.editable, !parsed.isEmpty else { return false }
        let new = parsed.map { KVRow(enabled: $0.enabled, name: $0.name, value: $0.value) }
        if let id, let index = rows.firstIndex(where: { $0.id == id }) {
            let empty = rows[index].name.isEmpty && rows[index].value.isEmpty && !rows[index].fromSpec
            if empty { rows.remove(at: index) }
            rows.insert(contentsOf: new, at: empty ? index : index + 1)
        } else {
            rows.append(contentsOf: new)
            ghostName = ""
        }
        if let last = new.last { requestFocus(last.id, .value) }
        return true
    }

    /// Bulk text back to rows: spec rows match by name (in order) and keep their place in the
    /// spec's terms; spec rows left out are turned off, never removed.
    private func applyBulk(_ text: String) {
        var parsed = BulkEdit.parse(text)
        var result: [KVRow] = []
        for var row in rows where row.fromSpec || row.locked {
            if let match = parsed.firstIndex(where: { $0.name == row.name }) {
                row.value = parsed[match].value
                row.enabled = row.locked || parsed[match].enabled
                parsed.remove(at: match)
            } else if !row.locked {
                row.enabled = false
            }
            result.append(row)
        }
        let previousUser = rows.filter { !$0.fromSpec && !$0.locked }
        for (index, item) in parsed.enumerated() {
            var row = previousUser.indices.contains(index) ? previousUser[index] : KVRow()
            row.name = item.name
            row.value = item.value
            row.enabled = item.enabled
            result.append(row)
        }
        rows = result
    }
}

/// One table row. Spec names are labels (with the required star); others are fields.
private struct KVRowView: View {
    let row: KVRow
    let options: KVTableOptions
    let focus: KVTable.Focus
    let dropTargeted: Bool
    let set: ((inout KVRow) -> Void) -> Void
    let remove: () -> Void
    let command: (KVTable.Focus.Column, FieldCommand) -> Bool
    let paste: (String) -> Bool
    @State private var hovering = false

    var body: some View {
        // Top-aligned on a 22pt cell line: AppKit cells have no text baseline for SwiftUI.
        HStack(alignment: .top, spacing: Space.s) {
            // Handle (on hover) and the on/off box share a fixed column.
            HStack(spacing: 2) {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.faint.color)
                    .opacity(hovering && !row.locked && options.editable ? 1 : 0)
                    .frame(width: 12)
                    .draggable(row.id.uuidString)
                    .help("Drag to reorder")
                    .accessibilityHidden(true)
                Button { if options.editable { set { $0.enabled.toggle() } } } label: {
                    Image(systemName: row.enabled ? "checkmark.square.fill" : "square")
                        .foregroundStyle(row.enabled ? Theme.shared.accent.base.color : Palette.faint.color)
                }
                .buttonStyle(.plain)
                .disabled(row.locked)
                .help(row.locked ? String(localized: "Path parameters are always sent") : String(localized: "Turn on or off"))
                .accessibilityLabel(row.enabled ? String(localized: "\(row.name), on") : String(localized: "\(row.name), off"))
            }
            .frame(width: 30, height: 22, alignment: .leading)

            nameCell
                .frame(minWidth: 64, maxWidth: 160, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                KVCell(text: Binding(get: { row.value }, set: { value in set { $0.value = value; if !value.isEmpty { $0.enabled = true } } }),
                       placeholder: row.placeholder.isEmpty ? String(localized: "value") : row.placeholder,
                       completions: { options.valueCompletions(row.name, $0) }, lookup: options.lookup,
                       focusTicket: focus.row == row.id && focus.column == .value ? focus.ticket : 0,
                       textColor: row.enabled ? Palette.ink.nsColor : Palette.faint.nsColor,
                       accessibilityLabel: String(localized: "\(row.name) value"),
                       command: { command(.value, $0) }, readOnly: !options.canTypeValues)
                if row.locked && row.value.trimmingCharacters(in: .whitespaces).isEmpty || row.required && row.enabled && row.value.isEmpty {
                    Text("Required to send").font(Typo.caption.weight(.medium)).foregroundStyle(Palette.bad.color)
                } else if !row.typeText.isEmpty, !row.value.isEmpty {
                    Text(verbatim: row.typeText).font(Typo.caption).foregroundStyle(Palette.faint.color).lineLimit(1)
                }
                ForEach(Array(row.findings.enumerated()), id: \.offset) { _, finding in
                    HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10)).accessibilityHidden(true)
                        Text(verbatim: finding).lineLimit(2)
                    }
                    .font(Typo.caption.weight(.medium))
                    .foregroundStyle(Palette.warn.color)
                    .help("From the spec. The request is still sent.")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if let description = row.description, !description.isEmpty {
                Image(systemName: "doc.text").font(.system(size: 11)).foregroundStyle(Palette.faint.color)
                    .frame(height: 22)
                    .help(description).accessibilityLabel(description)
            }
            if options.editable && !row.fromSpec && !row.locked {
                Button(action: remove) { Image(systemName: "minus.circle").foregroundStyle(Palette.faint.color) }
                    .frame(height: 22)
                    .buttonStyle(.plain)
                    .opacity(hovering ? 1 : 0.5)
                    .help("Remove this row")
                    .accessibilityLabel(String(localized: "Remove \(row.name)"))
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.xs + Space.xxs)
        .frame(minHeight: 30)
        .background(alignment: .top) {
            if dropTargeted { Rectangle().fill(Theme.shared.accent.base.color).frame(height: 2) }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
    }

    @ViewBuilder
    private var nameCell: some View {
        if row.fromSpec || row.locked || !options.editable {
            HStack(spacing: 2) {
                Text(verbatim: row.name)
                    .font(Typo.codeSmall.weight(.medium))
                    .foregroundStyle(row.enabled ? Palette.ink.color : Palette.faint.color)
                    .lineLimit(1).truncationMode(.tail)
                    .help(row.name)
                if row.required || row.locked {
                    Text(verbatim: "*").font(Typo.codeSmall.weight(.semibold)).foregroundStyle(Palette.bad.color)
                        .help("Required").accessibilityLabel("required")
                }
            }
            .padding(.leading, 4)
            .frame(height: 22)
        } else {
            KVCell(text: Binding(get: { row.name }, set: { name in set { $0.name = name } }),
                   placeholder: String(localized: "name"),
                   completions: options.nameCompletions, lookup: options.lookup, variables: false,
                   focusTicket: focus.row == row.id && focus.column == .name ? focus.ticket : 0,
                   textColor: row.enabled ? Palette.ink.nsColor : Palette.faint.nsColor,
                   accessibilityLabel: String(localized: "\(options.noun) name"),
                   command: { command(.name, $0) }, paste: paste)
        }
    }
}

/// A table cell: a borderless one-line template field, ellipsis while idle.
struct KVCell: View {
    @Binding var text: String
    var placeholder = ""
    var completions: ((String) -> [String])?
    var lookup: (String) -> VariableInfo
    var variables = true
    var focusTicket = 0
    var textColor: NSColor = Palette.ink.nsColor
    var accessibilityLabel: String?
    var command: ((FieldCommand) -> Bool)?
    var paste: ((String) -> Bool)?
    var onFocusChange: (Bool) -> Void = { _ in }
    var readOnly = false
    @State private var focused = false

    var body: some View {
        TemplateField(text: $text, placeholder: placeholder, variables: variables, lookup: lookup,
                      accessibilityLabel: accessibilityLabel, onFocus: { focused = $0; onFocusChange($0) },
                      completions: completions, onCommand: command, onPaste: paste,
                      focusTicket: focusTicket, truncatesWhenIdle: true, textColor: textColor, readOnly: readOnly)
            .frame(height: 22)
            .background(focused ? Palette.codeBackground.color : .clear, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.xs, style: .continuous)
                .strokeBorder(focused ? Theme.shared.accent.base.color : .clear, lineWidth: 1.5))
    }
}
