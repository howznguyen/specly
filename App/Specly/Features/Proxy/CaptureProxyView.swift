import AppKit
import struct SpeclyCore.HTTPHeader
import SpeclyProxy
import SwiftUI

/// Native macOS Local HTTP/HTTPS Capture Proxy window:
/// top control bar, filter & KPI strip, live traffic list, and detail inspector
/// with live OpenAPI drift findings, Map Local rules, and 1-click Save to Collection.
struct CaptureProxyView: View {
    @Bindable var model: CaptureProxyModel
    @Environment(Theme.self) private var theme

    var body: some View {
        VStack(spacing: 0) {
            topControlBar
            hairline
            filterAndKPIStrip
            hairline
            if let errorMessage = model.errorMessage {
                errorBanner(errorMessage)
                hairline
            }
            contentSplit
        }
        .background(Palette.window.color)
        .frame(minWidth: 820, minHeight: 520)
        .sheet(isPresented: $model.showingTrustCASheet) {
            TrustRootCASheet(model: model)
                .speclyTheme()
        }
        .sheet(isPresented: $model.showingMapLocalSheet) {
            MapLocalRulesSheet(model: model)
                .speclyTheme()
        }
    }

    // MARK: - Top Control Bar

    private var topControlBar: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            // Row 1: Primary Start/Stop CTA, live status pill, port field, and HTTPS decryption toggle
            HStack(spacing: Space.s) {
                Button {
                    model.toggleRunning()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: model.isRunning ? "stop.fill" : "play.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text(model.isRunning ? String(localized: "Stop Proxy") : String(localized: "Start Proxy"))
                    }
                }
                .buttonStyle(.specly(model.isRunning ? .destructive : .primary, size: .regular))
                .keyboardShortcut(.return, modifiers: .command)
                .help(model.isRunning ? String(localized: "Stop local capture proxy (⌘↩)") : String(localized: "Start local capture proxy (⌘↩)"))

                StatusPill(
                    tone: model.isRunning ? .ok : .neutral,
                    text: model.isRunning
                        ? String(localized: "Listening on 127.0.0.1:\(String(model.effectivePort))")
                        : String(localized: "Stopped"),
                    systemImage: model.isRunning ? "antenna.radiowaves.left.and.right" : "pause.circle",
                    showsDot: false,
                    monospacedDigits: true
                )

                HStack(spacing: Space.xs) {
                    Text("Port")
                        .font(Typo.caption)
                        .foregroundStyle(Palette.muted.color)
                    TextField("8888", text: $model.portText)
                        .textFieldStyle(.plain)
                        .font(Typo.digits(12, weight: .medium))
                        .foregroundStyle(Palette.ink.color)
                        .frame(width: 58)
                        .padding(.horizontal, Space.s)
                        .frame(height: 24)
                        .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                                .strokeBorder(Palette.line.color, lineWidth: 1)
                        )
                        .disabled(model.isRunning)
                        .accessibilityLabel(String(localized: "Proxy listen port"))
                }

                Toggle("HTTPS Decryption", isOn: $model.sslDecryptionEnabled)
                    .toggleStyle(.checkbox)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.ink.color)
                    .help(String(localized: "Decrypt HTTPS traffic using the local Specly Root CA"))

                Spacer(minLength: Space.s)

                if let notice = model.statusNotice {
                    Text(verbatim: notice)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.ok.color)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            // Row 2: Secondary utilities (Trust Root CA, Copy Shell Env, Map Local, Clear)
            HStack(spacing: Space.s) {
                Button {
                    model.showingTrustCASheet = true
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "lock.shield")
                            .font(.system(size: 11, weight: .medium))
                        Text("Trust Root CA…")
                    }
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .help(String(localized: "Export the local Root CA PEM or copy Keychain trust instructions"))

                Button {
                    model.copyShellEnv()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "terminal")
                            .font(.system(size: 11, weight: .medium))
                        Text("Copy Shell Env")
                    }
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .help(String(localized: "Copy HTTP_PROXY, HTTPS_PROXY, and NODE_EXTRA_CA_CERTS exports"))

                Button {
                    model.showingMapLocalSheet = true
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.system(size: 11, weight: .medium))
                        Text("Map Local…")
                        if model.activeMapLocalRuleCount > 0 {
                            Text(verbatim: "\(model.activeMapLocalRuleCount)")
                                .font(Typo.digits(10, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .foregroundStyle(theme.accent.base.color)
                                .background(theme.accent.soft.color, in: Capsule())
                        }
                    }
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .help(String(localized: "Configure local mock responses for matching hosts and paths"))

                if let specTitle = model.attachedSpecTitle {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(theme.accent.base.color)
                        Text("OpenAPI: \(specTitle)")
                            .font(Typo.caption)
                            .foregroundStyle(Palette.muted.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.horizontal, Space.s)
                    .frame(height: 24)
                    .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                            .strokeBorder(Palette.line.color, lineWidth: 1)
                    )
                }

                Spacer(minLength: Space.s)

                Button {
                    model.clearTraffic()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "trash")
                            .font(.system(size: 11, weight: .medium))
                        Text("Clear")
                    }
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .disabled(model.exchanges.isEmpty)
                .help(String(localized: "Clear all captured traffic"))
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.m)
        .background(Palette.pane.color)
    }

    // MARK: - Filter Strip & KPI Counters

    private var filterAndKPIStrip: some View {
        HStack(spacing: Space.m) {
            // Search field
            HStack(spacing: Space.xs) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Palette.muted.color)
                TextField("Filter host or path", text: $model.searchQuery)
                    .textFieldStyle(.plain)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.ink.color)
                if !model.searchQuery.isEmpty {
                    Button {
                        model.searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted.color)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Clear search filter"))
                    .accessibilityLabel(String(localized: "Clear search filter"))
                }
            }
            .padding(.horizontal, Space.s)
            .frame(minWidth: 180, maxWidth: 260, minHeight: 24, maxHeight: 24)
            .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                    .strokeBorder(Palette.line.color, lineWidth: 1)
            )

            FieldMenuPicker(
                selection: $model.methodFilter,
                options: CaptureProxyModel.methodFilterOptions.map { ($0, $0) },
                accessibilityLabel: String(localized: "Filter by HTTP method")
            )

            Toggle("Drift Only", isOn: $model.driftOnly)
                .toggleStyle(.checkbox)
                .font(Typo.callout)
                .foregroundStyle(model.driftOnly ? Palette.warn.color : Palette.ink.color)
                .help(String(localized: "Show only captured requests that failed live OpenAPI validation"))

            Spacer(minLength: Space.s)

            // Live KPI counters
            HStack(spacing: Space.m) {
                kpiCounter(label: String(localized: "Captured"), value: model.capturedCount, tone: .neutral)
                verticalHairline
                kpiCounter(
                    label: String(localized: "OpenAPI Drift"),
                    value: model.driftCount,
                    tone: model.driftCount > 0 ? .warn : .neutral
                )
                verticalHairline
                kpiCounter(
                    label: String(localized: "Mapped Local"),
                    value: model.mappedLocalCount,
                    tone: model.mappedLocalCount > 0 ? .accent : .neutral
                )
            }
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
        .background(Palette.window.color)
    }

    private func kpiCounter(label: String, value: Int, tone: Tone) -> some View {
        HStack(spacing: Space.xs) {
            Text(label)
                .font(Typo.caption)
                .foregroundStyle(Palette.muted.color)
                .fixedSize(horizontal: true, vertical: false)
            Text(verbatim: "\(value)")
                .font(Typo.digits(12, weight: .semibold))
                .foregroundStyle(tone == .neutral ? Palette.ink.color : tone.foreground)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.bad.color)
            Text(verbatim: message)
                .font(Typo.callout)
                .foregroundStyle(Palette.bad.color)
                .textSelection(.enabled)
            Spacer(minLength: 0)
            Button {
                model.errorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.bad.color)
            }
            .buttonStyle(.plain)
            .help(String(localized: "Dismiss error"))
            .accessibilityLabel(String(localized: "Dismiss error"))
        }
        .padding(.horizontal, Space.l)
        .padding(.vertical, Space.s)
        .background(Palette.badSoft.color)
    }

    // MARK: - Split Content (Traffic List + Inspector)

    private var contentSplit: some View {
        HSplitView {
            trafficListPane
                .frame(minWidth: 340, idealWidth: 400, maxWidth: 540, maxHeight: .infinity)
            detailInspectorPane
                .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var trafficListPane: some View {
        Group {
            if model.filteredExchanges.isEmpty {
                emptyTrafficState
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.filteredExchanges) { exchange in
                            CaptureTrafficRow(
                                exchange: exchange,
                                selected: model.selectedExchange?.id == exchange.id
                            )
                            .contentShape(Rectangle())
                            .onTapGesture {
                                model.selectedExchangeID = exchange.id
                            }
                            Divider().overlay(Palette.line.color.opacity(0.6))
                        }
                    }
                }
            }
        }
        .background(Palette.pane.color)
    }

    private var emptyTrafficState: some View {
        VStack(spacing: Space.m) {
            Image(systemName: model.isRunning ? "antenna.radiowaves.left.and.right" : "network")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(Palette.faint.color)
            VStack(spacing: Space.xs) {
                Text(model.exchanges.isEmpty
                     ? (model.isRunning ? String(localized: "Listening for traffic") : String(localized: "Proxy is stopped"))
                     : String(localized: "No matching requests"))
                    .font(Typo.heading)
                    .foregroundStyle(Palette.ink.color)
                Text(model.exchanges.isEmpty
                     ? String(localized: "Start the proxy and point curl, Node, or your simulator at 127.0.0.1:\(model.effectivePort).")
                     : String(localized: "Adjust your search query, method filter, or Drift Only toggle."))
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 280)
            }
            if model.exchanges.isEmpty {
                Button {
                    model.copyShellEnv()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                        Text("Copy Shell Env")
                    }
                }
                .buttonStyle(.specly(.secondary, size: .small))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(Space.xl)
    }

    // MARK: - Detail Inspector

    private var detailInspectorPane: some View {
        Group {
            if let exchange = model.selectedExchange {
                VStack(spacing: 0) {
                    inspectorHeader(exchange)
                    hairline
                    inspectorTabs(exchange)
                    hairline
                    inspectorBody(exchange)
                }
            } else {
                VStack(spacing: Space.s) {
                    Image(systemName: "sidebar.right")
                        .font(.system(size: 24, weight: .light))
                        .foregroundStyle(Palette.faint.color)
                    Text("Select a captured exchange to inspect headers, body, and live OpenAPI checks.")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 300)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Palette.window.color)
    }

    private func inspectorHeader(_ exchange: CapturedExchange) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                MethodBadge(method: HTTPMethod(rawValue: exchange.method.uppercased()) ?? .OTHER, width: nil)
                Text(verbatim: exchange.fullURL)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.ink.color)
                    .lineLimit(2)
                    .textSelection(.enabled)
                Spacer(minLength: Space.xs)
            }

            HStack(spacing: Space.s) {
                if let status = exchange.statusCode {
                    StatusPill(
                        tone: StatusCodeTone.tone(status),
                        text: exchange.statusReason.map { "\($0.isEmpty ? "\(status)" : "\(status) \($0)")" } ?? "\(status)",
                        showsDot: false,
                        monospacedDigits: true
                    )
                } else if exchange.error != nil {
                    StatusPill(tone: .bad, text: String(localized: "Error"), systemImage: "xmark.circle.fill", showsDot: false)
                }

                if exchange.mappedLocally {
                    TagBadge(text: String(localized: "MAP LOCAL"), tone: .accent)
                } else if exchange.isTunnelOnly {
                    TagBadge(text: String(localized: "TUNNEL"), tone: .neutral)
                }

                Text(verbatim: CaptureProxyModel.formatDuration(exchange.durationMs))
                    .font(Typo.digits(11.5))
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: true, vertical: false)

                Text(verbatim: CaptureProxyModel.formatBytes(exchange.responseBodyBytes))
                    .font(Typo.digits(11.5))
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: true, vertical: false)

                Spacer(minLength: Space.s)

                Button {
                    model.saveSelectedToCollection()
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.system(size: 10.5, weight: .medium))
                        Text("Save")
                            .lineLimit(1)
                    }
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .fixedSize()
                .disabled(exchange.isTunnelOnly)
                .help(model.canSaveToCollection
                      ? String(localized: "Save this request into the open disk collection with secrets redacted")
                      : String(localized: "No disk collection open; copies as redacted cURL"))

                Button {
                    model.copySelectedAsCurl()
                } label: {
                    Text("cURL")
                        .lineLimit(1)
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .fixedSize()
                .disabled(exchange.isTunnelOnly)
                .help(String(localized: "Copy redacted cURL command"))

                Button {
                    model.copySelectedForAI()
                } label: {
                    Text("Copy for AI")
                        .lineLimit(1)
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .fixedSize()
                .help(String(localized: "Copy redacted Markdown report including OpenAPI drift findings"))
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.m)
        .background(Palette.pane.color)
    }

    private func inspectorTabs(_ exchange: CapturedExchange) -> some View {
        let driftCount = exchange.specValidation?.findings.count ?? 0
        let specTone: Tone = {
            guard let spec = exchange.specValidation else { return .neutral }
            return spec.matchesSpec ? .ok : .warn
        }()
        return HStack {
            SpeclySegmented(
                selection: $model.inspectorTab,
                items: [
                    .init(value: .response, title: CaptureProxyModel.InspectorTab.response.title),
                    .init(value: .request, title: CaptureProxyModel.InspectorTab.request.title),
                    .init(
                        value: .headers,
                        title: CaptureProxyModel.InspectorTab.headers.title,
                        count: exchange.requestHeaders.count + exchange.responseHeaders.count
                    ),
                    .init(
                        value: .openAPI,
                        title: CaptureProxyModel.InspectorTab.openAPI.title,
                        count: driftCount > 0 ? driftCount : nil,
                        tone: specTone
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
    private func inspectorBody(_ exchange: CapturedExchange) -> some View {
        switch model.inspectorTab {
        case .response:
            bodyInspector(
                preview: exchange.responseBodyPreview,
                byteCount: exchange.responseBodyBytes,
                contentType: exchange.responseHeaders.first(named: "Content-Type"),
                emptyLabel: exchange.isTunnelOnly
                    ? String(localized: "Encrypted HTTPS passthrough tunnel. Enable HTTPS Decryption to inspect payloads.")
                    : (exchange.error ?? String(localized: "Empty response body."))
            )
        case .request:
            bodyInspector(
                preview: exchange.requestBodyPreview,
                byteCount: exchange.requestBodyBytes,
                contentType: exchange.requestHeaders.first(named: "Content-Type"),
                emptyLabel: String(localized: "No request body.")
            )
        case .headers:
            headersInspector(exchange)
        case .openAPI:
            openAPIInspector(exchange)
        }
    }

    private func bodyInspector(preview: String, byteCount: Int, contentType: String?, emptyLabel: String) -> some View {
        let formatted = CaptureProxyModel.formattedBody(preview, contentType: contentType)
        return VStack(spacing: 0) {
            if !formatted.isEmpty {
                HStack {
                    if let contentType, !contentType.isEmpty {
                        Text(verbatim: contentType)
                            .font(Typo.caption.monospaced())
                            .foregroundStyle(Palette.muted.color)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Text(verbatim: CaptureProxyModel.formatBytes(byteCount))
                        .font(Typo.digits(11))
                        .foregroundStyle(Palette.muted.color)
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(formatted, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted.color)
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Copy body"))
                    .accessibilityLabel(String(localized: "Copy body"))
                }
                .padding(.horizontal, Space.m)
                .padding(.vertical, 6)
                .background(Palette.codeBackground.color)
                hairline
            }

            ScrollView([.vertical, .horizontal]) {
                if formatted.isEmpty {
                    Text(verbatim: emptyLabel)
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                        .padding(Space.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    Text(verbatim: formatted)
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.ink.color)
                        .textSelection(.enabled)
                        .padding(Space.m)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(Palette.codeBackground.color)
        }
    }

    private func headersInspector(_ exchange: CapturedExchange) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                headerSection(title: String(localized: "Response Headers"), headers: exchange.responseHeaders)
                headerSection(title: String(localized: "Request Headers"), headers: exchange.requestHeaders)
            }
            .padding(Space.m)
        }
    }

    private func headerSection(title: String, headers: [HTTPHeader]) -> some View {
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
                                .frame(width: 144, alignment: .leading)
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

    private func openAPIInspector(_ exchange: CapturedExchange) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.m) {
                if let spec = exchange.specValidation {
                    HStack(spacing: Space.s) {
                        Image(systemName: spec.matchesSpec ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(spec.matchesSpec ? Palette.ok.color : Palette.warn.color)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: "\(spec.operationMethod) \(spec.operationPath)")
                                .font(Typo.codeSmall.weight(.semibold))
                                .foregroundStyle(Palette.ink.color)
                            if let summary = spec.summary, !summary.isEmpty {
                                Text(verbatim: summary)
                                    .font(Typo.caption)
                                    .foregroundStyle(Palette.muted.color)
                            }
                        }
                        Spacer(minLength: 0)
                        StatusPill(
                            tone: spec.matchesSpec ? .ok : .warn,
                            text: spec.matchesSpec
                                ? String(localized: "Matches spec")
                                : String(localized: "\(spec.findings.count) drift"),
                            showsDot: false,
                            monospacedDigits: true
                        )
                    }
                    .padding(Space.m)
                    .background(
                        spec.matchesSpec ? Palette.okSoft.color : Palette.warnSoft.color,
                        in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                    )

                    if let schemaPtr = spec.schemaPointer {
                        HStack(spacing: Space.xs) {
                            Text("Schema:")
                                .font(Typo.caption)
                                .foregroundStyle(Palette.muted.color)
                            Text(verbatim: schemaPtr)
                                .font(Typo.caption.monospaced())
                                .foregroundStyle(Palette.ink.color)
                                .textSelection(.enabled)
                        }
                    }

                    if spec.findings.isEmpty {
                        Text("Response status, media type, and JSON payload conform to the attached OpenAPI contract.")
                            .font(Typo.callout)
                            .foregroundStyle(Palette.muted.color)
                    } else {
                        SectionLabel(text: String(localized: "Schema Findings"))
                        VStack(spacing: 0) {
                            ForEach(Array(spec.findings.enumerated()), id: \.offset) { idx, finding in
                                VStack(alignment: .leading, spacing: Space.xs) {
                                    HStack(spacing: Space.s) {
                                        Text(verbatim: finding.pointer.isEmpty ? "(response)" : finding.pointer)
                                            .font(Typo.codeSmall.weight(.semibold))
                                            .foregroundStyle(Palette.ink.color)
                                            .textSelection(.enabled)
                                        TagBadge(text: finding.rule.uppercased(), tone: .warn)
                                        Spacer(minLength: 0)
                                    }
                                    Text(verbatim: finding.message)
                                        .font(Typo.callout)
                                        .foregroundStyle(Palette.muted.color)
                                        .textSelection(.enabled)
                                }
                                .padding(Space.s)
                                if idx < spec.findings.count - 1 {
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
                } else if model.attachedSpecTitle != nil {
                    Text("No matching operation found in the attached OpenAPI spec (\(model.attachedSpecTitle ?? "")) for \(exchange.method) \(exchange.path).")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                } else {
                    Text("No OpenAPI spec is currently open. Open a server or spec in the main Specly window to enable live contract validation on captured traffic.")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(Space.m)
        }
    }

    // MARK: - Hairlines

    private var hairline: some View {
        Rectangle()
            .fill(Palette.line.color)
            .frame(height: 1)
    }

    private var verticalHairline: some View {
        Rectangle()
            .fill(Palette.line.color)
            .frame(width: 1, height: 14)
    }
}

// MARK: - Traffic List Row

private struct CaptureTrafficRow: View {
    let exchange: CapturedExchange
    let selected: Bool
    @Environment(Theme.self) private var theme

    var body: some View {
        HStack(spacing: Space.s) {
            MethodBadge(method: HTTPMethod(rawValue: exchange.method.uppercased()) ?? .OTHER, width: 44)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: Space.xs) {
                    Text(verbatim: exchange.host)
                        .font(Typo.callout.weight(.semibold))
                        .foregroundStyle(Palette.ink.color)
                        .lineLimit(1)
                    if !exchange.isTunnelOnly {
                        Text(verbatim: exchange.path)
                            .font(Typo.codeSmall)
                            .foregroundStyle(Palette.muted.color)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                HStack(spacing: Space.s) {
                    if exchange.mappedLocally {
                        TagBadge(text: String(localized: "Mock"), tone: .accent)
                    }

                    if exchange.isTunnelOnly {
                        TagBadge(text: String(localized: "Tunnel"), tone: .neutral)
                    }

                    if let spec = exchange.specValidation {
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

            if let status = exchange.statusCode {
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

            Text(verbatim: CaptureProxyModel.formatDuration(exchange.durationMs))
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

// MARK: - Trust Root CA Sheet

private struct TrustRootCASheet: View {
    @Bindable var model: CaptureProxyModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Specly Local Proxy CA")
                        .font(Typo.title)
                        .foregroundStyle(Palette.ink.color)
                    Text("Trust this locally generated ECDSA Root CA once to decrypt HTTPS traffic.")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                }
                Spacer()
                StatusPill(
                    tone: model.caError == nil ? .ok : .bad,
                    text: model.caError == nil ? String(localized: "CA Ready") : String(localized: "Error"),
                    systemImage: model.caError == nil ? "checkmark.shield.fill" : "xmark.circle.fill",
                    showsDot: false
                )
            }

            if let path = model.caCertificatePath?.path {
                VStack(alignment: .leading, spacing: Space.xs) {
                    SectionLabel(text: String(localized: "Certificate Path"))
                    Text(verbatim: path)
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.ink.color)
                        .textSelection(.enabled)
                        .padding(Space.s)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                                .strokeBorder(Palette.line.color, lineWidth: 1)
                        )
                }
            }

            VStack(alignment: .leading, spacing: Space.xs) {
                SectionLabel(text: String(localized: "macOS System Keychain"))
                Text(verbatim: model.caTrustCommand)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.ink.color)
                    .textSelection(.enabled)
                    .padding(Space.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                            .strokeBorder(Palette.line.color, lineWidth: 1)
                    )
                HStack(spacing: Space.s) {
                    Button("Copy Trust Command") {
                        model.copyTrustCommand()
                    }
                    .buttonStyle(.specly(.secondary, size: .small))

                    Button("Export .pem…") {
                        model.exportCACertificatePEM()
                    }
                    .buttonStyle(.specly(.secondary, size: .small))
                }
            }

            VStack(alignment: .leading, spacing: Space.xs) {
                SectionLabel(text: String(localized: "Terminal & iOS Simulator"))
                Text("1. Terminal (Node, Python, curl): click Copy Shell Env and paste into your terminal before running your client.\n2. iOS Simulator: drag the exported .pem file onto the Simulator window, then enable full trust in Settings > General > About > Certificate Trust Settings.")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().overlay(Palette.line.color)

            HStack {
                if let notice = model.statusNotice {
                    Text(verbatim: notice)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.ok.color)
                }
                Spacer()
                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.specly(.primary, size: .regular))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.l)
        .frame(width: 560)
        .background(Palette.window.color)
    }
}

// MARK: - Map Local Rules Sheet

private struct MapLocalRulesSheet: View {
    @Bindable var model: CaptureProxyModel
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var method = "Any"
    @State private var hostPattern = ""
    @State private var pathPrefix = "/api/"
    @State private var statusCodeText = "200"
    @State private var contentType = "application/json"
    @State private var useFileSource = false
    @State private var inlineBody = "{\n  \"mocked\": true\n}"
    @State private var filePath = ""

    private let methodOptions = ["Any", "GET", "POST", "PUT", "PATCH", "DELETE"]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Map Local Rules")
                        .font(Typo.title)
                        .foregroundStyle(Palette.ink.color)
                    Text("Respond immediately with a local payload without contacting the upstream server.")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                }
                Spacer()
            }

            // Existing rules list
            if model.mapLocalRules.isEmpty {
                Text("No Map Local rules configured yet.")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .padding(.vertical, Space.s)
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(model.mapLocalRules.enumerated()), id: \.element.id) { idx, rule in
                            HStack(spacing: Space.s) {
                                Toggle("", isOn: Binding(
                                    get: { rule.enabled },
                                    set: { _ in model.toggleMapLocalRule(id: rule.id) }
                                ))
                                .labelsHidden()
                                .toggleStyle(.checkbox)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: Space.xs) {
                                        Text(verbatim: rule.name)
                                            .font(Typo.callout.weight(.semibold))
                                            .foregroundStyle(Palette.ink.color)
                                        TagBadge(text: "\(rule.statusCode)", tone: StatusCodeTone.tone(rule.statusCode))
                                        if let m = rule.method, !m.isEmpty {
                                            TagBadge(text: m.uppercased(), tone: .neutral)
                                        }
                                    }
                                    Text(verbatim: "\(rule.hostPattern.isEmpty ? "*" : rule.hostPattern)\(rule.pathPrefix)")
                                        .font(Typo.caption.monospaced())
                                        .foregroundStyle(Palette.muted.color)
                                }

                                Spacer()

                                Button {
                                    model.deleteMapLocalRule(id: rule.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 11))
                                        .foregroundStyle(Palette.bad.color)
                                }
                                .buttonStyle(.plain)
                                .help(String(localized: "Delete rule"))
                                .accessibilityLabel(String(localized: "Delete rule"))
                            }
                            .padding(.horizontal, Space.s)
                            .padding(.vertical, Space.s)
                            if idx < model.mapLocalRules.count - 1 {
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
                .frame(maxHeight: 150)
            }

            Divider().overlay(Palette.line.color)

            // Add new rule form
            SectionLabel(text: String(localized: "Add Rule"))
            VStack(alignment: .leading, spacing: Space.s) {
                HStack(spacing: Space.s) {
                    labeledField(title: String(localized: "Name"), placeholder: "Mock Users", text: $name)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Method").font(Typo.caption).foregroundStyle(Palette.muted.color)
                        FieldMenuPicker(
                            selection: $method,
                            options: methodOptions.map { ($0, $0) },
                            accessibilityLabel: String(localized: "Rule HTTP method")
                        )
                    }
                    labeledField(title: String(localized: "Status"), placeholder: "200", text: $statusCodeText)
                        .frame(width: 72)
                }

                HStack(spacing: Space.s) {
                    labeledField(title: String(localized: "Host Pattern (optional)"), placeholder: "*.api.example.com", text: $hostPattern)
                    labeledField(title: String(localized: "Path Prefix"), placeholder: "/api/v1/users", text: $pathPrefix)
                    labeledField(title: String(localized: "Content-Type"), placeholder: "application/json", text: $contentType)
                }

                HStack(spacing: Space.m) {
                    Toggle("Read response body from file", isOn: $useFileSource)
                        .toggleStyle(.checkbox)
                        .font(Typo.callout)
                    Spacer()
                }

                if useFileSource {
                    HStack(spacing: Space.s) {
                        TextField("/path/to/mock.json", text: $filePath)
                            .textFieldStyle(.plain)
                            .font(Typo.codeSmall)
                            .padding(.horizontal, Space.s)
                            .frame(height: 26)
                            .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                                    .strokeBorder(Palette.line.color, lineWidth: 1)
                            )
                        Button("Browse…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = false
                            if panel.runModal() == .OK, let url = panel.url {
                                filePath = url.path
                            }
                        }
                        .buttonStyle(.specly(.secondary, size: .small))
                    }
                } else {
                    TextEditor(text: $inlineBody)
                        .font(Typo.codeSmall)
                        .scrollContentBackground(.hidden)
                        .padding(Space.xs)
                        .frame(height: 96)
                        .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                                .strokeBorder(Palette.line.color, lineWidth: 1)
                        )
                }
            }

            HStack {
                Button("Add Rule") {
                    let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let code = Int(statusCodeText.trimmingCharacters(in: .whitespaces)) ?? 200
                    let bodySource: ProxyMapLocalRule.BodySource = useFileSource
                        ? .file(path: filePath.trimmingCharacters(in: .whitespacesAndNewlines))
                        : .inline(inlineBody)
                    let rule = ProxyMapLocalRule(
                        name: cleanName.isEmpty ? "Rule \(model.mapLocalRules.count + 1)" : cleanName,
                        enabled: true,
                        hostPattern: hostPattern.trimmingCharacters(in: .whitespacesAndNewlines),
                        pathPrefix: pathPrefix.trimmingCharacters(in: .whitespacesAndNewlines),
                        method: method == "Any" ? nil : method,
                        statusCode: (100...599).contains(code) ? code : 200,
                        contentType: contentType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            ? "application/json"
                            : contentType.trimmingCharacters(in: .whitespacesAndNewlines),
                        bodySource: bodySource
                    )
                    model.addMapLocalRule(rule)
                    name = ""
                }
                .buttonStyle(.specly(.secondary, size: .regular))
                .disabled(useFileSource && filePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Spacer()

                Button("Done") {
                    dismiss()
                }
                .buttonStyle(.specly(.primary, size: .regular))
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Space.l)
        .frame(width: 600)
        .background(Palette.window.color)
    }

    private func labeledField(title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(Typo.caption)
                .foregroundStyle(Palette.muted.color)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(Typo.callout)
                .foregroundStyle(Palette.ink.color)
                .padding(.horizontal, Space.s)
                .frame(height: 24)
                .background(Palette.codeBackground.color, in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
                        .strokeBorder(Palette.line.color, lineWidth: 1)
                )
        }
    }
}
