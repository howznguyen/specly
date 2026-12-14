import AppKit
import SpeclyCore
import SwiftUI

/// Native macOS sheet for comparing two recorded ``ResponseSnapshot`` responses side by side:
/// status/latency/size KPIs, semantic JSONPath diff, unified monospace line diff, header diff,
/// and Markdown export.
struct ResponseDiffSheet: View {
    enum DiffMode: String, Hashable {
        case semanticJSON
        case unifiedDiff
        case headers
    }

    enum VisibilityFilter: String, Hashable {
        case changesOnly
        case showContext
    }

    let snapshots: [ResponseSnapshot]
    let pinnedBaselineID: UUID?
    let initialLeftID: UUID
    let initialRightID: UUID
    let onClose: () -> Void

    @State private var leftID: UUID
    @State private var rightID: UUID
    @State private var mode: DiffMode
    @State private var visibility: VisibilityFilter = .changesOnly
    @State private var toasts = StateToastCenter()

    init(
        snapshots: [ResponseSnapshot],
        pinnedBaselineID: UUID?,
        initialLeftID: UUID,
        initialRightID: UUID,
        onClose: @escaping () -> Void
    ) {
        self.snapshots = snapshots
        self.pinnedBaselineID = pinnedBaselineID
        self.initialLeftID = initialLeftID
        self.initialRightID = initialRightID
        self.onClose = onClose
        _leftID = State(initialValue: initialLeftID)
        _rightID = State(initialValue: initialRightID)

        let left = snapshots.first(where: { $0.id == initialLeftID }) ?? snapshots.first
        let right = snapshots.first(where: { $0.id == initialRightID }) ?? snapshots.last
        if let left, let right, ResponseDiffEngine.diff(left, right).jsonChanges != nil {
            _mode = State(initialValue: .semanticJSON)
        } else {
            _mode = State(initialValue: .unifiedDiff)
        }
    }

    private var leftSnapshot: ResponseSnapshot? {
        snapshots.first(where: { $0.id == leftID }) ?? snapshots.first
    }

    private var rightSnapshot: ResponseSnapshot? {
        snapshots.first(where: { $0.id == rightID }) ?? snapshots.last
    }

    private var report: ResponseDiffReport? {
        guard let leftSnapshot, let rightSnapshot else { return nil }
        return ResponseDiffEngine.diff(leftSnapshot, rightSnapshot)
    }

    private var pickerOptions: [(value: UUID, label: String)] {
        snapshots.map { snap in
            let isPinned = snap.id == pinnedBaselineID
            let prefix = isPinned ? "[Baseline] " : ""
            let endpointTag = snap.endpointKey.isEmpty ? "" : " · \(snap.endpointKey)"
            let label = "\(prefix)\(snap.label) · \(snap.statusCode)\(endpointTag)"
            return (snap.id, label)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider().overlay(Palette.line.color)

            if let report {
                kpiStrip(report)
                Divider().overlay(Palette.line.color)
                modeBar(report)
                Divider().overlay(Palette.line.color)
                diffContent(report)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Palette.pane.color)
            } else {
                emptyState(
                    symbol: "arrow.left.arrow.right",
                    title: String(localized: "Select two responses to compare"),
                    detail: String(localized: "Send at least two requests to compare their status, headers, and bodies.")
                )
            }
        }
        .frame(minWidth: 820, idealWidth: 960, maxWidth: 1200, minHeight: 560, idealHeight: 680)
        .background(Palette.window.color)
        .overlay(alignment: .bottomTrailing) {
            StateToastStack(center: toasts)
        }
        .onChange(of: leftID) { _, _ in syncModeForCurrentReport() }
        .onChange(of: rightID) { _, _ in syncModeForCurrentReport() }
    }

    private func syncModeForCurrentReport() {
        guard let report else { return }
        if mode == .semanticJSON && report.jsonChanges == nil {
            mode = .unifiedDiff
        }
    }

    // MARK: Header & Snapshot Pickers

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(alignment: .center, spacing: Space.m) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text("Compare Responses")
                        .font(Typo.title)
                        .foregroundStyle(Palette.ink.color)
                    if let endpoint = rightSnapshot?.endpointKey ?? leftSnapshot?.endpointKey, !endpoint.isEmpty {
                        Text(verbatim: endpoint)
                            .font(Typo.codeSmall)
                            .foregroundStyle(Palette.muted.color)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                Spacer(minLength: Space.s)
                if let report {
                    CopyActionButton(
                        title: String(localized: "Copy Diff"),
                        copiedTitle: String(localized: "Copied"),
                        symbol: "doc.on.doc",
                        kind: .secondary,
                        size: .small,
                        helpText: String(localized: "Copy Markdown diff summary for PR comments or AI coding agents"),
                        accessibilityLabel: String(localized: "Copy Markdown diff"),
                        copiedAnnouncement: String(localized: "Copied Markdown diff")
                    ) {
                        let md = report.markdown()
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(md, forType: .string)
                        toasts.push(
                            String(localized: "Copied Markdown diff"),
                            symbol: "doc.on.doc",
                            tone: .ok,
                            key: "copy-diff-md"
                        )
                        return true
                    }
                }
                Button(String(localized: "Done"), action: onClose)
                    .buttonStyle(.specly(.primary, size: .small))
                    .keyboardShortcut(.cancelAction)
            }

            HStack(spacing: Space.s) {
                HStack(spacing: Space.xs) {
                    Text("Baseline")
                        .font(Typo.captionStrong)
                        .foregroundStyle(Palette.muted.color)
                    FieldMenuPicker(
                        selection: $leftID,
                        options: pickerOptions,
                        height: 26,
                        font: Typo.digits(12),
                        accessibilityLabel: String(localized: "Baseline snapshot")
                    )
                }

                Button {
                    let prevLeft = leftID
                    leftID = rightID
                    rightID = prevLeft
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.system(size: 11, weight: .semibold))
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .help(String(localized: "Swap baseline and current responses"))
                .accessibilityLabel(String(localized: "Swap baseline and current"))

                HStack(spacing: Space.xs) {
                    Text("Current")
                        .font(Typo.captionStrong)
                        .foregroundStyle(Palette.muted.color)
                    FieldMenuPicker(
                        selection: $rightID,
                        options: pickerOptions,
                        height: 26,
                        font: Typo.digits(12),
                        accessibilityLabel: String(localized: "Current snapshot")
                    )
                }

                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.m)
        .background(Palette.window.color)
    }

    // MARK: KPI Delta Strip

    private func kpiStrip(_ report: ResponseDiffReport) -> some View {
        let statusTone: Tone = report.status.changed
            ? (report.status.rightStatus >= 400 ? .bad : .warn)
            : (report.status.rightStatus < 300 ? .ok : report.status.rightStatus < 500 ? .warn : .bad)
        let statusText = report.status.changed
            ? "\(report.status.leftStatus) -> \(report.status.rightStatus)"
            : "\(report.status.leftStatus) -> \(report.status.rightStatus)"

        let timingDeltaRounded = Int(report.timing.deltaMs.rounded())
        let timingTone: Tone = timingDeltaRounded == 0 ? .neutral : (timingDeltaRounded < 0 ? .ok : .warn)
        let timingText = "\(ResponseDiffReport.formatDuration(report.timing.leftDurationMs)) -> \(ResponseDiffReport.formatDuration(report.timing.rightDurationMs)) (\(ResponseDiffReport.formatSignedDuration(report.timing.deltaMs)))"

        let sizeTone: Tone = report.size.deltaBytes == 0 ? .neutral : .accent
        let sizeText = "\(ResponseDiffReport.formatBytes(report.size.leftByteCount)) -> \(ResponseDiffReport.formatBytes(report.size.rightByteCount)) (\(ResponseDiffReport.formatSignedBytes(report.size.deltaBytes)))"

        let bodyCount = report.bodyChangeCount
        let headerCount = report.changedHeaders.count

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.l) {
                kpiMetric(label: String(localized: "STATUS"), value: statusText, tone: statusTone)
                kpiDivider
                kpiMetric(label: String(localized: "LATENCY"), value: timingText, tone: timingTone)
                kpiDivider
                kpiMetric(label: String(localized: "SIZE"), value: sizeText, tone: sizeTone)
                kpiDivider
                kpiMetric(
                    label: String(localized: "BODY"),
                    value: bodyCount == 0
                        ? String(localized: "Unchanged")
                        : (bodyCount == 1 ? String(localized: "1 change") : String(localized: "\(bodyCount) changes")),
                    tone: bodyCount == 0 ? .ok : .warn
                )
                kpiDivider
                kpiMetric(
                    label: String(localized: "HEADERS"),
                    value: headerCount == 0
                        ? String(localized: "Unchanged")
                        : (headerCount == 1 ? String(localized: "1 change") : String(localized: "\(headerCount) changes")),
                    tone: headerCount == 0 ? .ok : .warn
                )
            }
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.s + 2)
        }
        .fixedSize(horizontal: false, vertical: true)
        .background(Palette.codeBackground.color)
    }

    private func kpiMetric(label: String, value: String, tone: Tone) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(Typo.badge)
                .tracking(0.5)
                .foregroundStyle(Palette.faint.color)
            Text(verbatim: value)
                .font(Typo.digits(12, weight: .semibold))
                .foregroundStyle(tone == .neutral ? Palette.ink.color : tone.foreground)
                .lineLimit(1)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    private var kpiDivider: some View {
        Rectangle()
            .fill(Palette.line.color)
            .frame(width: 1, height: 26)
            .accessibilityHidden(true)
    }

    // MARK: Mode Bar

    private func modeBar(_ report: ResponseDiffReport) -> some View {
        let hasJSON = report.jsonChanges != nil
        let jsonCount = report.jsonChanges?.count ?? 0
        let lineChangeCount = report.addedLineCount + report.removedLineCount
        let headerChangeCount = report.changedHeaders.count

        var items: [SpeclySegmented<DiffMode>.Item] = []
        if hasJSON {
            items.append(.init(
                value: .semanticJSON,
                title: String(localized: "Semantic JSON"),
                count: jsonCount > 0 ? jsonCount : nil,
                tone: jsonCount > 0 ? .warn : .neutral
            ))
        }
        items.append(.init(
            value: .unifiedDiff,
            title: String(localized: "Unified Diff"),
            count: lineChangeCount > 0 ? lineChangeCount : nil,
            tone: lineChangeCount > 0 ? .accent : .neutral
        ))
        items.append(.init(
            value: .headers,
            title: String(localized: "Headers"),
            count: headerChangeCount > 0 ? headerChangeCount : nil,
            tone: headerChangeCount > 0 ? .warn : .neutral
        ))

        return HStack(spacing: Space.m) {
            SpeclySegmented(selection: $mode, items: items, compact: true)
                .fixedSize()
            Spacer(minLength: Space.s)
            if mode != .semanticJSON {
                SpeclySegmented(selection: $visibility, items: [
                    .init(value: .changesOnly, title: String(localized: "Changes only")),
                    .init(value: .showContext, title: String(localized: "Show context")),
                ], compact: true)
                .fixedSize()
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
        .background(Palette.pane.color)
    }

    // MARK: Diff Content

    @ViewBuilder
    private func diffContent(_ report: ResponseDiffReport) -> some View {
        switch mode {
        case .semanticJSON:
            semanticJSONView(changes: report.jsonChanges ?? [])
        case .unifiedDiff:
            unifiedDiffView(report: report)
        case .headers:
            headersDiffView(headers: report.headers)
        }
    }

    // MARK: Semantic JSON View

    @ViewBuilder
    private func semanticJSONView(changes: [JSONDiffChange]) -> some View {
        if changes.isEmpty {
            emptyState(
                symbol: "checkmark.circle",
                title: String(localized: "No semantic JSON differences"),
                detail: String(localized: "Both responses parse to identical JSON structures and values.")
            )
        } else {
            VStack(spacing: 0) {
                HStack(spacing: Space.m) {
                    Text("CHANGE")
                        .frame(width: 72, alignment: .leading)
                    Text("JSONPATH")
                        .frame(width: 240, alignment: .leading)
                    Text("BASELINE")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("CURRENT")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(Typo.badge)
                .tracking(0.5)
                .foregroundStyle(Palette.faint.color)
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.s)
                .background(Palette.codeBackground.color)
                Divider().overlay(Palette.line.color)

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(changes.enumerated()), id: \.element.id) { index, change in
                            semanticJSONRow(change, striped: !index.isMultiple(of: 2))
                            if index < changes.count - 1 {
                                Divider().overlay(Palette.line.color.opacity(0.6))
                            }
                        }
                    }
                }
            }
        }
    }

    private func semanticJSONRow(_ change: JSONDiffChange, striped: Bool) -> some View {
        let badge: (symbol: String, label: String, tone: Tone) = switch change {
        case .added: ("+", String(localized: "ADD"), .ok)
        case .removed: ("-", String(localized: "DEL"), .bad)
        case .changed: ("~", String(localized: "MOD"), .warn)
        case .typeChanged: ("!", String(localized: "TYPE"), .bad)
        }

        return HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            TagBadge(text: "\(badge.symbol) \(badge.label)", tone: badge.tone)
                .fixedSize()
                .frame(width: 72, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: change.path)
                    .font(Typo.codeSmall.weight(.semibold))
                    .foregroundStyle(Palette.ink.color)
                    .textSelection(.enabled)
                if case .typeChanged(_, let oldType, let newType, _, _) = change {
                    Text(verbatim: "\(oldType) -> \(newType)")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.bad.color)
                }
            }
            .frame(width: 240, alignment: .leading)

            Group {
                if let oldVal = change.oldValue {
                    Text(verbatim: oldVal)
                        .font(Typo.codeSmall)
                        .foregroundStyle(change.newValue == nil ? Palette.bad.color : Palette.muted.color)
                        .textSelection(.enabled)
                } else {
                    Text("absent")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.faint.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if let newVal = change.newValue {
                    Text(verbatim: newVal)
                        .font(Typo.codeSmall)
                        .foregroundStyle(change.oldValue == nil ? Palette.ok.color : Palette.ink.color)
                        .textSelection(.enabled)
                } else {
                    Text("removed")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.faint.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
        .background(striped ? Palette.codeBackground.color.opacity(0.55) : Color.clear)
    }

    // MARK: Unified Line Diff View

    @ViewBuilder
    private func unifiedDiffView(report: ResponseDiffReport) -> some View {
        if report.left.bodyText == nil || report.right.bodyText == nil {
            emptyState(
                symbol: "doc.zipper",
                title: String(localized: "Binary response body"),
                detail: String(localized: "Baseline: \(ResponseDiffReport.formatBytes(report.size.leftByteCount)) · Current: \(ResponseDiffReport.formatBytes(report.size.rightByteCount)) (\(ResponseDiffReport.formatSignedBytes(report.size.deltaBytes)))")
            )
        } else if report.addedLineCount == 0 && report.removedLineCount == 0 && visibility == .changesOnly {
            emptyState(
                symbol: "checkmark.circle",
                title: String(localized: "Identical response bodies"),
                detail: String(localized: "Switch to Show context to inspect the full response text.")
            )
        } else {
            let rows: [ResponseDiffReport.HunkRow] = visibility == .changesOnly
                ? ResponseDiffReport.compactHunks(lines: report.lines, context: 2)
                : report.lines.map { .line($0) }

            if rows.count <= 2_000 {
                // Avoid LazyVStack inside bidirectional ScrollView([.vertical, .horizontal]) on macOS,
                // which can collapse row layout to zero height when cross-axis proposal is unbounded.
                GeometryReader { proxy in
                    ScrollView([.vertical, .horizontal]) {
                        VStack(alignment: .leading, spacing: 0) {
                            unifiedDiffRows(rows)
                        }
                        .frame(minWidth: proxy.size.width, alignment: .leading)
                        .padding(.vertical, Space.xs)
                    }
                }
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        unifiedDiffRows(rows)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, Space.xs)
                }
            }
        }
    }

    @ViewBuilder
    private func unifiedDiffRows(_ rows: [ResponseDiffReport.HunkRow]) -> some View {
        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
            switch row {
            case .separator(let skipped):
                HStack(spacing: Space.s) {
                    Text(verbatim: "... \(skipped) unchanged line\(skipped == 1 ? "" : "s") ...")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.faint.color)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.xs)
                .background(Palette.codeBackground.color)

            case .line(let line):
                unifiedDiffRow(line)
            }
        }
    }

    private func unifiedDiffRow(_ line: DiffLine) -> some View {
        let marker: String = switch line.kind {
        case .added: "+"
        case .removed: "-"
        case .context: " "
        }
        let markerColor: Color = switch line.kind {
        case .added: Palette.ok.color
        case .removed: Palette.bad.color
        case .context: Palette.faint.color
        }
        let rowBg: Color = switch line.kind {
        case .added: Palette.okSoft.color.opacity(0.65)
        case .removed: Palette.badSoft.color.opacity(0.65)
        case .context: Color.clear
        }

        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            Text(verbatim: line.leftLineNumber.map(String.init) ?? "")
                .font(Typo.digits(11))
                .foregroundStyle(Palette.faint.color)
                .frame(width: 44, alignment: .trailing)
                .padding(.trailing, Space.s)

            Text(verbatim: line.rightLineNumber.map(String.init) ?? "")
                .font(Typo.digits(11))
                .foregroundStyle(Palette.faint.color)
                .frame(width: 44, alignment: .trailing)
                .padding(.trailing, Space.s)

            Text(verbatim: marker)
                .font(Typo.codeSmall.weight(.bold))
                .foregroundStyle(markerColor)
                .frame(width: 16, alignment: .center)

            Text(verbatim: line.text.isEmpty ? " " : line.text)
                .font(Typo.codeSmall)
                .foregroundStyle(Palette.ink.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .textSelection(.enabled)
                .padding(.trailing, Space.l)

            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .background(rowBg)
    }

    // MARK: Headers Diff View

    @ViewBuilder
    private func headersDiffView(headers: [HeaderDiff]) -> some View {
        let displayed = visibility == .changesOnly
            ? headers.filter { $0.kind != .unchanged }
            : headers

        if displayed.isEmpty {
            emptyState(
                symbol: "checkmark.circle",
                title: String(localized: "No header differences"),
                detail: String(localized: "Switch to Show context to view all response headers.")
            )
        } else {
            VStack(spacing: 0) {
                HStack(spacing: Space.m) {
                    Text("CHANGE")
                        .frame(width: 66, alignment: .leading)
                    Text("HEADER")
                        .frame(width: 190, alignment: .leading)
                    Text("BASELINE")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("CURRENT")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(Typo.badge)
                .tracking(0.5)
                .foregroundStyle(Palette.faint.color)
                .padding(.horizontal, Space.l)
                .padding(.vertical, Space.s)
                .background(Palette.codeBackground.color)
                Divider().overlay(Palette.line.color)

                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(displayed.enumerated()), id: \.element.id) { index, header in
                            headerDiffRow(header, striped: !index.isMultiple(of: 2))
                            if index < displayed.count - 1 {
                                Divider().overlay(Palette.line.color.opacity(0.6))
                            }
                        }
                    }
                }
            }
        }
    }

    private func headerDiffRow(_ header: HeaderDiff, striped: Bool) -> some View {
        let badge: (text: String, tone: Tone) = switch header.kind {
        case .added: ("+ ADD", .ok)
        case .removed: ("- DEL", .bad)
        case .changed: ("~ MOD", .warn)
        case .unchanged: ("SAME", .neutral)
        }
        let rowBg: Color = switch header.kind {
        case .added: Palette.okSoft.color.opacity(0.45)
        case .removed: Palette.badSoft.color.opacity(0.45)
        case .changed: Palette.warnSoft.color.opacity(0.35)
        case .unchanged: striped ? Palette.codeBackground.color.opacity(0.55) : Color.clear
        }

        return HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            TagBadge(text: badge.text, tone: badge.tone)
                .fixedSize()
                .frame(width: 66, alignment: .leading)

            Text(verbatim: header.name)
                .font(Typo.codeSmall.weight(.semibold))
                .foregroundStyle(Palette.jsonKey.color)
                .frame(width: 190, alignment: .leading)
                .textSelection(.enabled)

            Group {
                if let leftValue = header.leftValue {
                    Text(verbatim: leftValue)
                        .font(Typo.codeSmall)
                        .foregroundStyle(header.kind == .removed ? Palette.bad.color : Palette.muted.color)
                        .textSelection(.enabled)
                } else {
                    Text("absent")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.faint.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Group {
                if let rightValue = header.rightValue {
                    Text(verbatim: rightValue)
                        .font(Typo.codeSmall)
                        .foregroundStyle(header.kind == .added ? Palette.ok.color : Palette.ink.color)
                        .textSelection(.enabled)
                } else {
                    Text("removed")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.faint.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
        .background(rowBg)
    }

    // MARK: Empty State

    private func emptyState(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: Space.s) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(Palette.faint.color)
                .accessibilityHidden(true)
            Text(verbatim: title)
                .font(Typo.heading)
                .foregroundStyle(Palette.ink.color)
            Text(verbatim: detail)
                .font(Typo.callout)
                .foregroundStyle(Palette.muted.color)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 380)
        }
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
