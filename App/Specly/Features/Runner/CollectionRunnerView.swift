import AppKit
import SpeclyRunner
import SwiftUI

/// Native macOS Collection Runner screen: configuration bar, live KPI summary strip,
/// streaming results list, and detail inspector with OpenAPI findings, script test details,
/// redacted response preview, and Copy for AI / JUnit / JSON / Markdown export.
struct CollectionRunnerView: View {
    @Bindable var model: CollectionRunnerModel
    @Environment(Theme.self) private var theme

    var body: some View {
        VStack(spacing: 0) {
            configurationBar
            hairline
            kpiStrip
            hairline
            if let errorMessage = model.errorMessage {
                errorBanner(errorMessage)
                hairline
            }
            contentSplit
        }
        .background(Palette.window.color)
        .frame(minWidth: 720, minHeight: 500)
    }

    // MARK: - Configuration Bar

    private var configurationBar: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            // Row 1: Scope, Environment, Identity, Export menu, and single prominent primary CTA
            HStack(spacing: Space.s) {
                HStack(spacing: Space.xs) {
                    Text("Scope")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.muted.color)
                    FieldMenuPicker(
                        selection: $model.selectedFolder,
                        options: model.folderOptions.map { ($0.id, $0.label) },
                        accessibilityLabel: String(localized: "Target scope")
                    )
                    .disabled(model.isRunning)
                }

                if !model.environmentOptions.isEmpty {
                    HStack(spacing: Space.xs) {
                        Text("Env")
                            .font(Typo.caption)
                            .foregroundStyle(Palette.muted.color)
                        FieldMenuPicker(
                            selection: $model.selectedEnvironment,
                            options: model.environmentOptions.map { ($0, shortEnvLabel($0)) },
                            accessibilityLabel: String(localized: "Environment")
                        )
                        .disabled(model.isRunning)
                    }
                }

                if !model.identityOptions.isEmpty {
                    HStack(spacing: Space.xs) {
                        Text("As")
                            .font(Typo.caption)
                            .foregroundStyle(Palette.muted.color)
                        FieldMenuPicker(
                            selection: $model.selectedIdentity,
                            options: [("", String(localized: "Default"))] + model.identityOptions.map { ($0, $0) },
                            accessibilityLabel: String(localized: "Identity")
                        )
                        .disabled(model.isRunning)
                    }
                }

                Spacer(minLength: Space.s)

                if let notice = model.copiedNotice {
                    Text(verbatim: notice)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.ok.color)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }

                exportMenu

                Button {
                    model.toggleRun()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: model.isRunning ? "stop.fill" : "play.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text(model.isRunning ? "Stop" : "Run")
                    }
                }
                .buttonStyle(.specly(model.isRunning ? .destructive : .primary, size: .regular))
                .disabled(!model.hasRunnableWorkspace)
                .keyboardShortcut(.return, modifiers: .command)
                .help(model.isRunning ? String(localized: "Stop the running collection") : String(localized: "Run collection (⌘↩)"))
            }

            // Row 2: Iterations stepper, CSV/JSON data file picker, Stop on failure toggle
            HStack(spacing: Space.m) {
                HStack(spacing: Space.xs) {
                    Text("Iterations")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.muted.color)
                    Text(verbatim: "\(model.iterations)")
                        .font(Typo.digits(12, weight: .semibold))
                        .foregroundStyle(Palette.ink.color)
                        .frame(minWidth: 22, alignment: .trailing)
                    Stepper("", value: $model.iterations, in: 1...100)
                        .labelsHidden()
                        .controlSize(.small)
                        .disabled(model.isRunning)
                        .accessibilityLabel(String(localized: "Iterations"))
                }

                dataFileControl

                Toggle("Stop on failure", isOn: $model.stopOnFailure)
                    .toggleStyle(.checkbox)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.ink.color)
                    .disabled(model.isRunning)

                if model.isProductionEnvironment {
                    Toggle("Allow prod writes", isOn: $model.allowProductionWrites)
                        .toggleStyle(.checkbox)
                        .font(Typo.callout)
                        .foregroundStyle(Palette.warn.color)
                        .disabled(model.isRunning)
                        .help(String(localized: "Allow POST, PUT, PATCH, and DELETE requests against production"))
                }

                Spacer(minLength: 0)

                if !model.currentStatusText.isEmpty {
                    Text(verbatim: model.currentStatusText)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.muted.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            if let dataError = model.dataFileError {
                Text(verbatim: dataError)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.bad.color)
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.m)
        .background(Palette.pane.color)
    }

    private var dataFileControl: some View {
        HStack(spacing: Space.xs) {
            if let url = model.dataFileURL {
                HStack(spacing: Space.xs) {
                    Image(systemName: "tablecells")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(theme.accent.base.color)
                    Text(verbatim: url.lastPathComponent)
                        .font(Typo.callout)
                        .foregroundStyle(Palette.ink.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(verbatim: "\(model.dataRows.count) rows")
                        .font(Typo.digits(11, weight: .medium))
                        .foregroundStyle(Palette.muted.color)
                    Button {
                        model.clearDataFile()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted.color)
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isRunning)
                    .help(String(localized: "Remove data file"))
                    .accessibilityLabel(String(localized: "Remove data file"))
                }
                .padding(.horizontal, Space.s)
                .frame(height: 24)
                .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                        .strokeBorder(Palette.line.color, lineWidth: 1)
                )
            } else {
                Button {
                    model.chooseDataFile()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "doc.badge.plus")
                            .font(.system(size: 11))
                        Text("Data File…")
                    }
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .disabled(model.isRunning)
                .help(String(localized: "Load CSV or JSON array file for data-driven iterations"))
            }
        }
    }

    private var exportMenu: some View {
        Menu {
            Button {
                model.copyMarkdownSummary()
            } label: {
                Label("Copy Markdown Summary", systemImage: "doc.on.doc")
            }
            Divider()
            Button {
                model.exportJUnitXML()
            } label: {
                Label("Export JUnit XML…", systemImage: "square.and.arrow.up")
            }
            Button {
                model.exportJSON()
            } label: {
                Label("Export JSON…", systemImage: "curlybraces")
            }
        } label: {
            HStack(spacing: Space.xs) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 11, weight: .medium))
                Text("Export")
                    .font(Typo.body.weight(.medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Palette.muted.color)
            }
            .foregroundStyle(model.canExport ? Palette.ink.color : Palette.faint.color)
            .padding(.horizontal, Space.m)
            .frame(height: 28)
            .background(Palette.raised.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                    .strokeBorder(Palette.line.color, lineWidth: 1)
            )
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!model.canExport)
        .help(String(localized: "Copy Markdown or export JUnit XML and JSON reports"))
    }

    // MARK: - Summary KPI Strip

    private var kpiStrip: some View {
        VStack(spacing: 0) {
            // Slim progress bar
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle()
                        .fill(Palette.selection.color)
                    Rectangle()
                        .fill(model.failedCount > 0 ? Palette.bad.color : theme.accent.base.color)
                        .frame(width: geo.size.width * model.progressFraction)
                        .animation(.easeOut(duration: 0.16), value: model.progressFraction)
                }
            }
            .frame(height: 3)

            HStack(spacing: 0) {
                kpiCell(
                    label: String(localized: "Passed"),
                    value: "\(model.passedCount)",
                    tone: model.passedCount > 0 ? .ok : .neutral
                )
                verticalHairline
                kpiCell(
                    label: String(localized: "Failed"),
                    value: "\(model.failedCount)",
                    tone: model.failedCount > 0 ? .bad : .neutral
                )
                verticalHairline
                kpiCell(
                    label: String(localized: "OpenAPI Mismatches"),
                    value: "\(model.specMismatchCount)",
                    tone: model.specMismatchCount > 0 ? .warn : .neutral
                )
                verticalHairline
                kpiCell(
                    label: String(localized: "Script Tests"),
                    value: "\(model.scriptTestsPassed)/\(model.scriptTestsTotal)",
                    tone: model.scriptTestsTotal == 0
                        ? .neutral
                        : (model.scriptTestsPassed == model.scriptTestsTotal ? .ok : .bad)
                )
                verticalHairline
                kpiCell(
                    label: String(localized: "Duration"),
                    value: Self.formatDuration(model.durationMs),
                    tone: .neutral
                )
            }
            .frame(height: 52)
            .background(Palette.window.color)
        }
    }

    private func kpiCell(label: String, value: String, tone: Tone) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: label)
                .font(Typo.caption)
                .foregroundStyle(Palette.muted.color)
                .lineLimit(1)
            Text(verbatim: value)
                .font(Typo.digits(15, weight: .semibold))
                .foregroundStyle(tone == .neutral ? Palette.ink.color : tone.foreground)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Space.m)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Error Banner

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.bad.color)
            Text(verbatim: message)
                .font(Typo.callout)
                .foregroundStyle(Palette.bad.color)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
        .background(Palette.badSoft.color)
    }

    // MARK: - Results List + Detail Inspector Split

    private var contentSplit: some View {
        HSplitView {
            resultsListPane
                .frame(minWidth: 330, idealWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            detailInspectorPane
                .frame(minWidth: 320, idealWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var resultsListPane: some View {
        Group {
            if model.results.isEmpty {
                VStack(spacing: Space.s) {
                    Spacer()
                    Image(systemName: model.isRunning ? "bolt.horizontal.circle" : "play.rectangle.on.rectangle")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(Palette.faint.color)
                    Text(model.isRunning ? "Running collection…" : "Ready to run \(model.collectionTitle)")
                        .font(Typo.heading)
                        .foregroundStyle(Palette.ink.color)
                    Text(model.isRunning
                        ? "Results will stream in as each request finishes."
                        : "Pick a scope, environment, and iterations above, then press Run.")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 260)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.pane.color)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.results) { result in
                            RunnerResultRow(
                                result: result,
                                showIteration: model.iterations > 1 || (model.finalReport?.summary.totalIterations ?? 1) > 1,
                                selected: model.selectedResultID == result.id
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                model.selectedResultID = result.id
                            }
                            Divider().overlay(Palette.line.color.opacity(0.6))
                        }
                    }
                }
                .background(Palette.pane.color)
            }
        }
    }

    private var detailInspectorPane: some View {
        Group {
            if let result = model.selectedResult {
                VStack(spacing: 0) {
                    inspectorHeader(result)
                    hairline
                    inspectorTabBar(result)
                    hairline
                    inspectorBody(result)
                }
                .background(Palette.pane.color)
            } else {
                VStack(spacing: Space.s) {
                    Spacer()
                    Text("Select a result to inspect")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.window.color)
            }
        }
    }

    private func inspectorHeader(_ result: RequestRunResult) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                MethodBadge(method: HTTPMethod(rawValue: result.method.uppercased()) ?? .OTHER, width: nil)
                Text(verbatim: result.endpoint)
                    .font(Typo.heading)
                    .foregroundStyle(Palette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: Space.xs)
                Button {
                    model.copyForAI(result)
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("Copy for AI")
                    }
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .help(String(localized: "Copy redacted Markdown report for AI coding agents"))
            }

            HStack(spacing: Space.s) {
                if let status = result.status {
                    StatusPill(
                        tone: StatusCodeTone.tone(status),
                        text: "\(status)\(result.reason.map { $0.isEmpty ? "" : " \($0)" } ?? "")",
                        showsDot: false,
                        monospacedDigits: true
                    )
                } else {
                    StatusPill(tone: .bad, text: String(localized: "Error"), showsDot: false)
                }

                Text(verbatim: Self.formatDuration(result.durationMs))
                    .font(Typo.digits(11.5, weight: .medium))
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: true, vertical: false)

                if result.bodyBytes > 0 {
                    Text(verbatim: Self.formatBytes(result.bodyBytes))
                        .font(Typo.digits(11.5))
                        .foregroundStyle(Palette.muted.color)
                        .fixedSize(horizontal: true, vertical: false)
                }

                Spacer(minLength: 0)
            }

            Text(verbatim: result.url)
                .font(Typo.caption.monospaced())
                .foregroundStyle(Palette.muted.color)
                .lineLimit(2)
                .textSelection(.enabled)
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s + 2)
        .background(Palette.window.color)
    }

    private func inspectorTabBar(_ result: RequestRunResult) -> some View {
        let issueCount = (result.specValidation?.findings.count ?? 0)
            + (result.scripts?.failedCount ?? 0)
            + (result.error == nil ? 0 : 1)
        let checksTone: Tone = issueCount > 0 ? .bad : .ok
        let headerCount = result.responseHeaders.count + result.requestHeaders.count

        return HStack {
            SpeclySegmented(
                selection: $model.inspectorTab,
                items: [
                    .init(
                        value: .checks,
                        title: CollectionRunnerModel.InspectorTab.checks.title,
                        count: issueCount > 0 ? issueCount : nil,
                        tone: checksTone
                    ),
                    .init(
                        value: .response,
                        title: CollectionRunnerModel.InspectorTab.response.title
                    ),
                    .init(
                        value: .headers,
                        title: CollectionRunnerModel.InspectorTab.headers.title,
                        count: headerCount > 0 ? headerCount : nil
                    ),
                ],
                compact: true
            )
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
        .background(Palette.pane.color)
    }

    @ViewBuilder
    private func inspectorBody(_ result: RequestRunResult) -> some View {
        switch model.inspectorTab {
        case .checks:
            checksInspector(result)
        case .response:
            responseInspector(result)
        case .headers:
            headersInspector(result)
        }
    }

    private func checksInspector(_ result: RequestRunResult) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                if let error = result.error, !error.isEmpty {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        SectionLabel(text: String(localized: "Execution Error"))
                        Text(verbatim: error)
                            .font(Typo.callout)
                            .foregroundStyle(Palette.bad.color)
                            .textSelection(.enabled)
                            .padding(Space.s)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.badSoft.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                    }
                }

                // OpenAPI Validation section
                VStack(alignment: .leading, spacing: Space.xs) {
                    SectionLabel(text: String(localized: "OpenAPI Validation"))
                    if let spec = result.specValidation {
                        HStack(spacing: Space.xs) {
                            Image(systemName: spec.matchesSpec ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(spec.matchesSpec ? Palette.ok.color : Palette.warn.color)
                            Text(spec.matchesSpec
                                ? String(localized: "Matches \(spec.operation)")
                                : String(localized: "\(spec.findings.count) finding\(spec.findings.count == 1 ? "" : "s") against \(spec.operation)"))
                                .font(Typo.callout.weight(.medium))
                                .foregroundStyle(Palette.ink.color)
                        }
                        if !spec.findings.isEmpty {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                ForEach(spec.findings) { finding in
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: Space.xs) {
                                            Text(verbatim: finding.pointer)
                                                .font(Typo.caption.monospaced().weight(.semibold))
                                                .foregroundStyle(Palette.warn.color)
                                            TagBadge(text: finding.rule.uppercased(), tone: .warn)
                                        }
                                        Text(verbatim: finding.message)
                                            .font(Typo.callout)
                                            .foregroundStyle(Palette.ink.color)
                                            .textSelection(.enabled)
                                    }
                                    .padding(Space.s)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                                            .strokeBorder(Palette.line.color, lineWidth: 1)
                                    )
                                }
                            }
                        }
                    } else {
                        Text("No OpenAPI operation matched this request.")
                            .font(Typo.callout)
                            .foregroundStyle(Palette.muted.color)
                    }
                }

                // Script Tests section
                VStack(alignment: .leading, spacing: Space.xs) {
                    SectionLabel(text: String(localized: "Script Tests"))
                    if let scripts = result.scripts {
                        if let scriptError = scripts.scriptError, !scriptError.isEmpty {
                            Text(verbatim: scriptError)
                                .font(Typo.codeSmall)
                                .foregroundStyle(Palette.bad.color)
                                .textSelection(.enabled)
                                .padding(Space.s)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Palette.badSoft.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                        }
                        if scripts.tests.isEmpty && scripts.scriptError == nil {
                            Text("Scripts ran with no pm.test assertions.")
                                .font(Typo.callout)
                                .foregroundStyle(Palette.muted.color)
                        } else {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                ForEach(scripts.tests) { test in
                                    HStack(alignment: .top, spacing: Space.s) {
                                        Image(systemName: test.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(test.passed ? Palette.ok.color : Palette.bad.color)
                                            .padding(.top, 1)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(verbatim: test.name)
                                                .font(Typo.callout.weight(.medium))
                                                .foregroundStyle(Palette.ink.color)
                                            if let err = test.error, !err.isEmpty {
                                                Text(verbatim: err)
                                                    .font(Typo.caption.monospaced())
                                                    .foregroundStyle(Palette.bad.color)
                                                    .textSelection(.enabled)
                                            }
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.vertical, 3)
                                }
                            }
                        }
                        if !scripts.logs.isEmpty {
                            SectionLabel(text: String(localized: "Console Output"))
                                .padding(.top, Space.xs)
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(scripts.logs.enumerated()), id: \.offset) { _, log in
                                    Text(verbatim: "[\(log.level)] \(log.message)")
                                        .font(Typo.caption.monospaced())
                                        .foregroundStyle(Palette.muted.color)
                                        .textSelection(.enabled)
                                }
                            }
                            .padding(Space.s)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                                    .strokeBorder(Palette.line.color, lineWidth: 1)
                            )
                        }
                    } else {
                        Text("No scripts executed for this request.")
                            .font(Typo.callout)
                            .foregroundStyle(Palette.muted.color)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.m)
        }
    }

    private func responseInspector(_ result: RequestRunResult) -> some View {
        ScrollView([.vertical, .horizontal]) {
            if result.responseBodyPreview.isEmpty {
                Text("Empty response body.")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .padding(Space.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text(verbatim: result.responseBodyPreview)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.ink.color)
                    .textSelection(.enabled)
                    .padding(Space.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Palette.codeBackground.color)
    }

    private func headersInspector(_ result: RequestRunResult) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                headerSection(title: String(localized: "Response Headers"), headers: result.responseHeaders)
                headerSection(title: String(localized: "Request Headers (Redacted)"), headers: result.requestHeaders)
            }
            .padding(Space.m)
        }
    }

    private func headerSection(title: String, headers: [RedactedHeader]) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            SectionLabel(text: title)
            if headers.isEmpty {
                Text("None")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(headers.enumerated()), id: \.offset) { idx, header in
                        HStack(alignment: .top, spacing: Space.s) {
                            Text(verbatim: header.name)
                                .font(Typo.caption.monospaced().weight(.semibold))
                                .foregroundStyle(Palette.muted.color)
                                .frame(width: 128, alignment: .leading)
                            Text(verbatim: header.value)
                                .font(Typo.caption.monospaced())
                                .foregroundStyle(Palette.ink.color)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, Space.s)
                        .padding(.vertical, 5)
                        if idx < headers.count - 1 {
                            Divider().overlay(Palette.line.color.opacity(0.6))
                        }
                    }
                }
                .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                        .strokeBorder(Palette.line.color, lineWidth: 1)
                )
            }
        }
    }

    // MARK: - Helpers

    private var hairline: some View {
        Rectangle()
            .fill(Palette.line.color)
            .frame(height: 1)
    }

    private var verticalHairline: some View {
        Rectangle()
            .fill(Palette.line.color)
            .frame(width: 1)
            .padding(.vertical, Space.s)
    }

    private func shortEnvLabel(_ raw: String) -> String {
        raw.replacingOccurrences(of: "https://", with: "")
            .replacingOccurrences(of: "http://", with: "")
    }

    static func formatDuration(_ ms: Int) -> String {
        if ms >= 1000 {
            return String(format: "%.2f s", Double(ms) / 1000.0)
        }
        return "\(max(0, ms)) ms"
    }

    static func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        return String(format: "%.2f MB", kb / 1024.0)
    }
}

/// One live row in the Collection Runner results list.
private struct RunnerResultRow: View {
    let result: RequestRunResult
    let showIteration: Bool
    let selected: Bool
    @Environment(Theme.self) private var theme

    var body: some View {
        HStack(spacing: Space.s) {
            MethodBadge(method: HTTPMethod(rawValue: result.method.uppercased()) ?? .OTHER, width: 44)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.xs) {
                    if showIteration {
                        Text(verbatim: "#\(result.iteration)")
                            .font(Typo.digits(10.5, weight: .semibold))
                            .foregroundStyle(Palette.muted.color)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Text(verbatim: result.endpoint)
                        .font(Typo.callout.weight(.medium))
                        .foregroundStyle(Palette.ink.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                HStack(spacing: Space.s) {
                    if let scripts = result.scripts, !scripts.tests.isEmpty || scripts.scriptError != nil {
                        let ok = scripts.allPassed
                        HStack(spacing: 3) {
                            Image(systemName: ok ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text(scripts.scriptError != nil
                                ? String(localized: "Script err")
                                : "\(scripts.passedCount)/\(scripts.tests.count) tests")
                                .font(Typo.digits(10.5, weight: .medium))
                        }
                        .foregroundStyle(ok ? Palette.ok.color : Palette.bad.color)
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    if let spec = result.specValidation {
                        let ok = spec.matchesSpec
                        HStack(spacing: 3) {
                            Image(systemName: ok ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text(ok ? String(localized: "Spec ok") : String(localized: "\(spec.findings.count) drift"))
                                .font(Typo.digits(10.5, weight: .medium))
                        }
                        .foregroundStyle(ok ? Palette.ok.color : Palette.warn.color)
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }

            Spacer(minLength: Space.xs)

            if let status = result.status {
                Text(verbatim: "\(status)")
                    .font(Typo.digits(11, weight: .semibold))
                    .foregroundStyle(StatusCodeTone.tone(status).foreground)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(StatusCodeTone.tone(status).soft, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
                    .fixedSize(horizontal: true, vertical: false)
            } else {
                Text("ERR")
                    .font(Typo.badge)
                    .foregroundStyle(Palette.bad.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Palette.badSoft.color, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
                    .fixedSize(horizontal: true, vertical: false)
            }

            Text(verbatim: CollectionRunnerView.formatDuration(result.durationMs))
                .font(Typo.digits(11))
                .foregroundStyle(Palette.muted.color)
                .frame(minWidth: 46, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
        .background {
            if selected {
                ZStack(alignment: .leading) {
                    Palette.sidebarSelection.color
                    Rectangle()
                        .fill(theme.accent.base.color)
                        .frame(width: 2)
                }
            } else {
                Color.clear
            }
        }
    }
}
