import AppKit
import SpeclyCore
import SwiftUI

/// The response body with its tools: Pretty or Raw (the bytes as received), folding from the
/// gutter or with ⌥⌘← / ⌥⌘→ (⇧ for all), and a JSONPath filter (⇧⌘F or the filter button)
/// whose view still marks spec findings. Folds are kept while this body is shown.
struct ResponseBodyView: View {
    let source: JSONDocument
    /// The body as received; nil when there is nothing different to show (mock samples).
    var raw: String?
    var notes: [PointerNote] = []
    var revealLine: Int?
    /// Live: "Save as Variable…" on a value, with its JSON pointer.
    var saveAsVariable: ((String) -> Void)?

    enum Mode: Hashable { case pretty, raw }

    @State private var mode: Mode = .pretty
    @State private var folded: Set<Int> = []
    @State private var shown: JSONDocument?
    @State private var rawDocument: JSONDocument?
    @State private var filtering = false
    @State private var query = ""
    @State private var filter: FilterResult?
    @State private var parsed: JSONNode?
    @State private var working = false
    @State private var filterFocus = 0

    struct FilterResult {
        var document: JSONDocument?
        var count = 0
        var error: String?
    }

    /// What folding applies to: the pretty body, the raw body or the filter's result.
    private var base: JSONDocument {
        if mode == .raw, let rawDocument { return rawDocument }
        if filtering, let document = filter?.document { return document }
        return source
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar.fixedSize(horizontal: false, vertical: true)
            if filtering { filterBar.fixedSize(horizontal: false, vertical: true) }
            Divider().overlay(Palette.line.color)
            JSONViewer(document: shown ?? base, revealLine: shown == nil && base.id == source.id ? revealLine : nil,
                       foldMark: foldMark, toggle: toggle, command: command, filterShortcut: openFilter,
                       saveAsVariable: saveAsVariable)
                .frame(maxHeight: .infinity)
        }
        .task(id: source.id) {
            folded = []
            mode = .pretty
            filter = nil
            parsed = nil
            if let raw { rawDocument = await JSONDocument.make(text: raw) } else { rawDocument = nil }
            await rebuild()
        }
        .onChange(of: folded) { _, _ in Task { await rebuild() } }
        .onChange(of: mode) { _, _ in folded = []; Task { await rebuild() } }
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: Space.s) {
            if raw != nil {
                SpeclySegmented(selection: $mode, items: [
                    .init(value: .pretty, title: String(localized: "Pretty")),
                    .init(value: .raw, title: String(localized: "Raw")),
                ], compact: true)
                .help("Raw shows the body exactly as received")
            }
            Spacer()
            if !folded.isEmpty {
                Button(String(localized: "Unfold all")) { folded = [] }
                    .buttonStyle(.plain).font(Typo.caption.weight(.medium)).foregroundStyle(Theme.shared.accent.base.color)
                    .help("Unfold every object and array (⌥⇧⌘→)")
            }
            Button { filtering ? closeFilter() : openFilter() } label: {
                Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .foregroundStyle(filtering ? Theme.shared.accent.base.color : Palette.muted.color)
            }
            .buttonStyle(.plain)
            .disabled(mode == .raw)
            .help("Filter with JSONPath (⇧⌘F)")
            .accessibilityLabel(String(localized: "Filter with JSONPath"))
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.xs)
    }

    private var filterBar: some View {
        HStack(spacing: Space.s) {
            KVCell(text: $query, placeholder: "$.items[*].id", lookup: { _ in .runtime("") }, variables: false,
                   focusTicket: filterFocus, accessibilityLabel: String(localized: "JSONPath filter"),
                   command: { command in
                       if command == .submit { Task { await runFilter() }; return true }
                       return false
                   })
                .frame(maxWidth: .infinity)
                .layoutPriority(-1)
            Group {
                if working {
                    ProgressView().controlSize(.mini)
                } else if let error = filter?.error {
                    Text(verbatim: error).foregroundStyle(Palette.bad.color).lineLimit(1).truncationMode(.tail)
                } else if let filter, filter.document != nil {
                    Text(filter.count == 1 ? String(localized: "1 match") : String(localized: "\(filter.count) matches"))
                        .foregroundStyle(filter.count == 0 ? Palette.warn.color : Palette.muted.color)
                }
            }
            .font(Typo.caption.weight(.medium))
            .lineLimit(1)
            .fixedSize(horizontal: filter?.error == nil, vertical: true)
            .frame(maxWidth: 240, alignment: .trailing)
            Button(action: closeFilter) { Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.faint.color) }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close the filter (Esc)")
                .accessibilityLabel(String(localized: "Close filter"))
        }
        .padding(.horizontal, Space.m)
        .padding(.bottom, Space.xs)
        .onChange(of: query) { _, _ in Task { await runFilter() } }
    }

    private func openFilter() {
        guard mode == .pretty else { return }
        filtering = true
        filterFocus += 1
    }

    private func closeFilter() {
        filtering = false
        filter = nil
        folded = []
        Task { await rebuild() }
    }

    // MARK: Folding

    private func baseLine(_ shownLine: Int) -> Int {
        (shown?.sourceLines?[safe: shownLine]).map { $0 } ?? shownLine
    }

    private func foldMark(_ line: Int) -> JSONTextView.FoldMark {
        let document = shown ?? base
        if document.foldedLines.contains(line) { return .folded }
        return base.foldRegions[baseLine(line)] != nil ? .open : .none
    }

    private func toggle(_ line: Int) {
        let start = baseLine(line)
        if folded.contains(start) { folded.remove(start) } else if base.foldRegions[start] != nil { folded.insert(start) }
    }

    private func command(_ command: JSONTextView.FoldCommand, _ line: Int) {
        let at = baseLine(line)
        let regions = base.foldRegions
        switch command {
        case .fold:
            // The innermost object or array around the caret that is not folded yet.
            if let start = regions.filter({ $0.key <= at && at <= $0.value && !folded.contains($0.key) }).max(by: { $0.key < $1.key })?.key {
                folded.insert(start)
            }
        case .unfold:
            if folded.contains(at) { folded.remove(at) }
            else if let start = folded.filter({ start in regions[start].map { end in start <= at && at <= end } ?? false }).max() { folded.remove(start) }
        case .foldAll:
            // Everything inside the top level, so its members stay listed.
            folded = Set(regions.keys.filter { $0 != 0 })
        case .unfoldAll:
            folded = []
        }
    }

    private func rebuild() async {
        let document = base
        let folds = folded
        if folds.isEmpty { shown = nil; return }
        let result = await Task.detached(priority: .userInitiated) { document.folding(folds) }.value
        if document.id == base.id { shown = result }
    }

    // MARK: Filter

    private func runFilter() async {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { filter = nil; folded = []; await rebuild(); return }
        let compiled: JSONQuery
        do {
            compiled = try JSONQuery(text)
        } catch {
            // Typed throws: `error` is a JSONQueryError (message, character offset from 0).
            filter = FilterResult(document: nil, error: String(localized: "\(error.message) (at \(error.offset + 1))"))
            return
        }
        working = true
        defer { working = false }
        if parsed == nil {
            let text = JSONDocument.strippingGhostLines(source.text)
            parsed = await Task.detached(priority: .userInitiated) { try? JSONNode.parseJSON(text) }.value
        }
        guard let parsed else {
            filter = FilterResult(error: String(localized: "The body is not JSON"))
            return
        }
        let notes = notes
        let result = await Task.detached(priority: .userInitiated) { Self.filtered(parsed, compiled, notes: notes) }.value
        guard query.trimmingCharacters(in: .whitespaces) == text else { return }
        filter = result
        folded = []
        await rebuild()
    }

    /// The matches one after another, each under a `// $['path']` line, with the spec's
    /// findings inside a match marked on their lines. At most 2,000 matches are shown.
    nonisolated static func filtered(_ root: JSONNode, _ query: JSONQuery, notes: [PointerNote]) -> FilterResult {
        let matches = query.matches(in: root)
        let limit = 2_000
        var lines: [String] = []
        var annotations: [LineAnnotation] = []
        for match in matches.prefix(limit) {
            lines.append("// " + match.path)
            let offset = lines.count
            let pretty = PrettyJSON(match.value)
            lines += pretty.text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
            for note in notes where note.pointer == match.pointer || note.pointer.hasPrefix(match.pointer + "/") {
                let relative = String(note.pointer.dropFirst(match.pointer.count))
                if let line = pretty.line(for: relative) {
                    annotations.append(LineAnnotation(line: offset + line, kind: note.kind, note: note.note))
                }
            }
        }
        if matches.count > limit {
            lines.append("// " + String(localized: "\(matches.count - limit) more matches not shown"))
        }
        return FilterResult(document: JSONDocument(text: lines.joined(separator: "\n") + "\n", annotations: annotations), count: matches.count)
    }
}

/// `JSONView` with the fold and filter hooks.
private struct JSONViewer: NSViewRepresentable {
    let document: JSONDocument
    var revealLine: Int?
    let foldMark: (Int) -> JSONTextView.FoldMark
    let toggle: (Int) -> Void
    let command: (JSONTextView.FoldCommand, Int) -> Void
    let filterShortcut: () -> Void
    var saveAsVariable: ((String) -> Void)?

    func makeNSView(context: Context) -> NSScrollView { JSONTextView.makeScrollView() }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? JSONTextView else { return }
        textView.foldMark = foldMark
        textView.onToggleFold = toggle
        textView.onFoldCommand = command
        textView.onFilterShortcut = filterShortcut
        textView.onSaveAsVariable = saveAsVariable
        let isNew = textView.document?.id != document.id
        textView.show(document)
        scroll.verticalRulerView?.needsDisplay = true
        if isNew, let revealLine { textView.reveal(line: revealLine) }
    }
}
