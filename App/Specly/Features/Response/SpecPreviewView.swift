import AppKit
import SpeclyCore
import SpeclyOpenAPI
import SwiftUI

/// Clean, native macOS OpenAPI endpoint contract preview shown in `ResponsePane` before sending
/// and inside the `Spec` tab (`Contract` mode) after a response is loaded.
///
/// Visual & motion rules (`kn-visual`, `kn-motion`):
/// - Neutral `Palette` surfaces (`pane`, `raised`, `codeBackground`, `line`), 1pt hairlines,
///   no shadows on content, no decorative backgrounds, no raw colors, no `.bold()`.
/// - All user-facing strings go through `String(localized:)` / `Text("...")`; schema names,
///   types, paths, status codes and JSON use `Text(verbatim:)`.
/// - Zero-CLS header and controls: switching modes or status codes never jumps neighboring controls.
/// - Every animation uses `Motion.*` through `withMotion` / `.motion`, respecting Reduce Motion.
struct SpecPreviewView: View {
    enum ViewMode: Hashable {
        case overview
        case raw
    }

    enum PayloadMode: Hashable {
        case fields
        case example
    }

    let contract: OperationContract
    let operationPointer: String
    /// Provided in `.idle` state so the user can send right from the contract preview.
    var onSend: (() -> Void)? = nil
    /// Non-nil when Send is blocked (e.g. missing required parameters).
    var sendDisabledReason: String? = nil
    /// Optional callback invoked after copying JSON so `ResponsePane` can show a transient toast.
    var onCopy: ((String) -> Void)? = nil

    @State private var viewMode: ViewMode = .overview
    @State private var requestBodyMode: PayloadMode = .fields
    @State private var responseBodyMode: PayloadMode = .fields
    @State private var selectedRequestMediaType: String = ""
    @State private var selectedResponseStatus: String = ""
    @State private var selectedResponseMediaType: String = ""

    @SwiftUI.Environment(\.colorSchemeContrast) private var contrast

    init(
        live: LiveAPI,
        operation: APIOperation,
        onSend: (() -> Void)? = nil,
        sendDisabledReason: String? = nil,
        onCopy: ((String) -> Void)? = nil
    ) {
        self.contract = OperationContract.extract(
            from: live.parsed,
            operation: operation,
            generator: live.generator
        )
        self.operationPointer = operation.pointer
        self.onSend = onSend
        self.sendDisabledReason = sendDisabledReason
        self.onCopy = onCopy
    }

    init(
        contract: OperationContract,
        operationPointer: String = "",
        onSend: (() -> Void)? = nil,
        sendDisabledReason: String? = nil,
        onCopy: ((String) -> Void)? = nil
    ) {
        self.contract = contract
        self.operationPointer = operationPointer
        self.onSend = onSend
        self.sendDisabledReason = sendDisabledReason
        self.onCopy = onCopy
    }

    private var operationIdentity: String {
        "\(contract.method.rawValue) \(contract.path) \(operationPointer)"
    }

    private var activeResponse: OperationContract.ResponseEntry? {
        contract.responses.first { $0.status == selectedResponseStatus } ?? contract.responses.first
    }

    private func activeMedia(
        in list: [OperationContract.MediaContent],
        preferred: String
    ) -> OperationContract.MediaContent? {
        list.first { $0.mediaType == preferred }
            ?? list.first { MediaTypeInfo.isJSON($0.mediaType) }
            ?? list.first
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Palette.line.color)
            if viewMode == .raw {
                rawJSONSection
            } else {
                overviewSection
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.pane.color)
        .onChange(of: operationIdentity) { _, _ in
            resetSelectionForCurrentContract()
        }
        .onAppear {
            syncInitialSelectionIfNeeded()
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                MethodBadge(method: HTTPMethod(core: contract.method), width: nil)
                    .fixedSize()
                Text(verbatim: contract.path)
                    .font(Typo.code.weight(.medium))
                    .foregroundStyle(Palette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(contract.path)
                Spacer(minLength: Space.s)
                SpeclySegmented(selection: $viewMode, items: [
                    .init(value: .overview, title: String(localized: "Overview")),
                    .init(value: .raw, title: String(localized: "Raw JSON")),
                ], compact: true)
                .fixedSize()
                if let onSend {
                    Button(action: onSend) {
                        HStack(spacing: Space.xs + Space.xxs) {
                            Text("Send")
                            Text(verbatim: "⌘↩")
                                .font(Typo.caption)
                                .foregroundStyle(Palette.muted.color)
                        }
                    }
                    .buttonStyle(.specly(.secondary, size: .small))
                    .disabled(sendDisabledReason != nil)
                    .fixedSize()
                    .help(sendDisabledReason ?? String(localized: "Send request (⌘↩)"))
                    .accessibilityLabel(String(localized: "Send request"))
                }
            }

            HStack(spacing: Space.s) {
                authChip
                    .fixedSize()
                if contract.deprecated {
                    TagBadge(text: String(localized: "DEPRECATED"), tone: .bad)
                        .fixedSize()
                }
                if let summary = contract.summary {
                    Text(verbatim: summary)
                        .font(Typo.heading)
                        .foregroundStyle(Palette.ink.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(summary)
                }
                Spacer(minLength: 0)
            }

            if let sendDisabledReason, onSend != nil {
                Text(verbatim: sendDisabledReason)
                    .font(Typo.caption)
                    .foregroundStyle(Palette.muted.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.m)
    }

    private var authChip: some View {
        let info = authBadgeInfo
        return HStack(spacing: Space.xs) {
            Image(systemName: info.symbol)
                .font(.system(size: 10, weight: .semibold))
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            Text(verbatim: info.label)
                .font(Typo.caption.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(info.tone.foreground)
        .padding(.horizontal, Space.xs + Space.xxs)
        .frame(height: 20)
        .background(info.tone.soft, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(info.accessibilityLabel)
    }

    private var authBadgeInfo: (label: String, symbol: String, tone: Tone, accessibilityLabel: String) {
        switch contract.auth.requirement {
        case .nonePublic:
            return (
                String(localized: "Public"),
                "lock.open",
                .ok,
                String(localized: "Authentication: Public, no credentials required")
            )
        case .optionalAnonymous:
            return (
                String(localized: "Auth optional"),
                "person.crop.circle",
                .neutral,
                String(localized: "Authentication optional")
            )
        case .required:
            let schemeList = contract.auth.schemeNames.joined(separator: ", ")
            let label = schemeList.isEmpty
                ? String(localized: "Auth required")
                : String(localized: "Auth: \(schemeList)")
            return (
                label,
                "lock.fill",
                .warn,
                String(localized: "Requires authentication: \(schemeList.isEmpty ? String(localized: "required") : schemeList)")
            )
        }
    }

    // MARK: Overview

    private var overviewSection: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                if let description = contract.description, description != contract.summary {
                    Text(verbatim: description)
                        .font(Typo.body)
                        .foregroundStyle(Palette.muted.color)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !contract.parameters.isEmpty {
                    parametersSection
                }

                if let requestBody = contract.requestBody {
                    requestBodySection(requestBody)
                }

                if !contract.responses.isEmpty {
                    responsesSection
                }

                if contract.description == nil
                    && contract.parameters.isEmpty
                    && contract.requestBody == nil
                    && contract.responses.isEmpty
                {
                    Text("No additional contract details declared for this operation.")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                }
            }
            .padding(Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: Parameters

    private var parametersSection: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                SectionLabel(text: String(localized: "Parameters"))
                Text(verbatim: "\(contract.parameters.count)")
                    .font(Typo.digits(11, weight: .medium))
                    .foregroundStyle(Palette.faint.color)
                Spacer()
            }

            VStack(spacing: 0) {
                ForEach(Array(contract.parameters.enumerated()), id: \.element.id) { index, param in
                    parameterRow(param)
                    if index < contract.parameters.count - 1 {
                        Divider().overlay(Palette.line.color)
                    }
                }
            }
            .speclyCard()
        }
    }

    private func parameterRow(_ param: OperationContract.ParameterEntry) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                Text(verbatim: param.name)
                    .font(Typo.codeSmall.weight(.semibold))
                    .foregroundStyle(Palette.ink.color)
                    .lineLimit(1)
                    .textSelection(.enabled)
                TagBadge(text: param.location.rawValue.uppercased(), tone: .neutral)
                    .fixedSize()
                if param.required {
                    TagBadge(text: String(localized: "REQUIRED"), tone: .warn)
                        .fixedSize()
                }
                if param.deprecated {
                    TagBadge(text: String(localized: "DEPRECATED"), tone: .bad)
                        .fixedSize()
                }
                Spacer(minLength: Space.s)
                Text(verbatim: param.typeLabel)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.muted.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            if let description = param.description {
                Text(verbatim: description)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !param.enumValues.isEmpty || param.defaultValue != nil {
                HStack(spacing: Space.m) {
                    if !param.enumValues.isEmpty {
                        HStack(spacing: Space.xs) {
                            Text("Allowed:")
                                .font(Typo.caption)
                                .foregroundStyle(Palette.faint.color)
                            Text(verbatim: param.enumValues.joined(separator: ", "))
                                .font(Typo.codeSmall)
                                .foregroundStyle(Palette.muted.color)
                                .lineLimit(2)
                        }
                    }
                    if let defaultValue = param.defaultValue {
                        HStack(spacing: Space.xs) {
                            Text("Default:")
                                .font(Typo.caption)
                                .foregroundStyle(Palette.faint.color)
                            Text(verbatim: defaultValue)
                                .font(Typo.codeSmall)
                                .foregroundStyle(Palette.muted.color)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s + Space.xxs)
    }

    // MARK: Request Body

    private func requestBodySection(_ body: OperationContract.BodySection) -> some View {
        let media = activeMedia(in: body.mediaTypes, preferred: selectedRequestMediaType)
        let hasFields = !(media?.fields.isEmpty ?? true)
        let hasExample = media?.exampleJSON != nil
        let effectiveMode: PayloadMode = hasFields && hasExample
            ? requestBodyMode
            : (hasFields ? .fields : .example)

        return VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                SectionLabel(text: String(localized: "Request Body"))
                if body.required {
                    TagBadge(text: String(localized: "REQUIRED"), tone: .warn)
                        .fixedSize()
                }
                Spacer(minLength: Space.s)
                if hasFields && hasExample {
                    SpeclySegmented(selection: $requestBodyMode, items: [
                        .init(value: .fields, title: String(localized: "Fields")),
                        .init(value: .example, title: String(localized: "Example")),
                    ], compact: true)
                    .fixedSize()
                }
                if effectiveMode == .example, let exampleJSON = media?.exampleJSON {
                    copyButton(
                        text: exampleJSON,
                        help: String(localized: "Copy example request JSON"),
                        accessibilityLabel: String(localized: "Copy example request JSON"),
                        toastTitle: String(localized: "Copied request example")
                    )
                }
            }

            if let description = body.description {
                Text(verbatim: description)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let media {
                mediaCard(
                    media: media,
                    allMediaTypes: body.mediaTypes,
                    selectedMediaType: $selectedRequestMediaType,
                    mode: effectiveMode
                )
            }
        }
    }

    // MARK: Responses

    private var responsesSection: some View {
        let selected = activeResponse
        let media = selected.flatMap { activeMedia(in: $0.mediaTypes, preferred: selectedResponseMediaType) }
        let hasFields = !(media?.fields.isEmpty ?? true)
        let hasExample = media?.exampleJSON != nil
        let effectiveMode: PayloadMode = hasFields && hasExample
            ? responseBodyMode
            : (hasFields ? .fields : .example)

        return VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                SectionLabel(text: String(localized: "Responses"))
                Spacer(minLength: Space.s)
                if hasFields && hasExample {
                    SpeclySegmented(selection: $responseBodyMode, items: [
                        .init(value: .fields, title: String(localized: "Fields")),
                        .init(value: .example, title: String(localized: "Example")),
                    ], compact: true)
                    .fixedSize()
                }
                if effectiveMode == .example, let exampleJSON = media?.exampleJSON {
                    copyButton(
                        text: exampleJSON,
                        help: String(localized: "Copy example response JSON"),
                        accessibilityLabel: String(localized: "Copy example response JSON"),
                        toastTitle: String(localized: "Copied response example")
                    )
                }
            }

            // Status code picker bar (only rendered as a selector bar; single status stays clean and compact).
            if contract.responses.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Space.xs + Space.xxs) {
                        ForEach(contract.responses) { entry in
                            responseStatusButton(entry, isSelected: entry.status == selected?.status)
                        }
                    }
                    .padding(.vertical, Space.xxs)
                }
            }

            if let selected {
                responseDetailCard(
                    entry: selected,
                    media: media,
                    mode: effectiveMode
                )
            }
        }
    }

    private func responseStatusButton(_ entry: OperationContract.ResponseEntry, isSelected: Bool) -> some View {
        let tone = statusTone(for: entry)
        let shape = RoundedRectangle(cornerRadius: Radius.s, style: .continuous)
        return Button {
            withMotion(Motion.fast) {
                selectedResponseStatus = entry.status
                selectedResponseMediaType = ""
            }
        } label: {
            HStack(spacing: Space.xs + Space.xxs) {
                Circle()
                    .fill(tone.foreground)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(verbatim: entry.status)
                    .font(Typo.digits(12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? tone.foreground : Palette.muted.color)
                    .lineLimit(1)
            }
            .padding(.horizontal, Space.s + Space.xxs)
            .frame(height: 24)
            .background(isSelected ? tone.soft : Palette.raised.color, in: shape)
            .overlay {
                shape.strokeBorder(
                    isSelected ? tone.foreground.opacity(contrast == .increased ? 0.8 : 0.35) : Palette.line.color,
                    lineWidth: contrast == .increased ? 1.5 : 1
                )
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(statusAccessibilityLabel(for: entry))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func responseDetailCard(
        entry: OperationContract.ResponseEntry,
        media: OperationContract.MediaContent?,
        mode: PayloadMode
    ) -> some View {
        let tone = statusTone(for: entry)
        let hasBodyContent = media != nil && (!(media?.fields.isEmpty ?? true) || media?.exampleJSON != nil || (media?.rootTypeLabel != nil && media?.rootTypeLabel != "any"))

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                StatusPill(tone: tone, text: entry.status, showsDot: false, monospacedDigits: true)
                    .fixedSize()
                if let description = entry.description {
                    Text(verbatim: description)
                        .font(Typo.body)
                        .foregroundStyle(Palette.ink.color)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("No description")
                        .font(Typo.callout)
                        .foregroundStyle(Palette.muted.color)
                }
                Spacer(minLength: Space.s)
                if let media {
                    mediaTypeLabelOrPicker(
                        current: media,
                        allMediaTypes: entry.mediaTypes,
                        selection: $selectedResponseMediaType
                    )
                }
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s + Space.xxs)

            if !entry.headers.isEmpty {
                Divider().overlay(Palette.line.color)
                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                    Text("Headers:")
                        .font(Typo.caption.weight(.medium))
                        .foregroundStyle(Palette.faint.color)
                    Text(verbatim: entry.headers.joined(separator: ", "))
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.muted.color)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Space.m)
                .padding(.vertical, Space.s)
            }

            if let media, hasBodyContent {
                Divider().overlay(Palette.line.color)
                mediaPayloadBody(media: media, mode: mode)
            }
        }
        .speclyCard()
    }

    // MARK: Shared media & schema views

    private func mediaCard(
        media: OperationContract.MediaContent,
        allMediaTypes: [OperationContract.MediaContent],
        selectedMediaType: Binding<String>,
        mode: PayloadMode
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.s) {
                mediaTypeLabelOrPicker(
                    current: media,
                    allMediaTypes: allMediaTypes,
                    selection: selectedMediaType
                )
                if let title = media.schemaTitle, title != media.rootTypeLabel {
                    Text(verbatim: title)
                        .font(Typo.codeSmall.weight(.medium))
                        .foregroundStyle(Palette.ink.color)
                        .lineLimit(1)
                }
                Text(verbatim: media.rootTypeLabel)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.muted.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)

            Divider().overlay(Palette.line.color)
            mediaPayloadBody(media: media, mode: mode)
        }
        .speclyCard()
    }

    @ViewBuilder
    private func mediaTypeLabelOrPicker(
        current: OperationContract.MediaContent,
        allMediaTypes: [OperationContract.MediaContent],
        selection: Binding<String>
    ) -> some View {
        if allMediaTypes.count > 1 {
            Menu {
                ForEach(allMediaTypes) { item in
                    Button(item.mediaType) {
                        withMotion(Motion.fast) { selection.wrappedValue = item.mediaType }
                    }
                }
            } label: {
                HStack(spacing: Space.xs) {
                    Text(verbatim: current.mediaType)
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.muted.color)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Palette.faint.color)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .accessibilityLabel(String(localized: "Content type \(current.mediaType)"))
        } else {
            Text(verbatim: current.mediaType)
                .font(Typo.codeSmall)
                .foregroundStyle(Palette.muted.color)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func mediaPayloadBody(
        media: OperationContract.MediaContent,
        mode: PayloadMode
    ) -> some View {
        if mode == .example, let exampleJSON = media.exampleJSON {
            codeBlock(exampleJSON)
        } else if !media.fields.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if let schemaHeader = schemaHeaderSummary(for: media) {
                    HStack(spacing: Space.s) {
                        Text(verbatim: schemaHeader)
                            .font(Typo.codeSmall.weight(.medium))
                            .foregroundStyle(Palette.muted.color)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, Space.xs + Space.xxs)
                    .background(Palette.codeBackground.color)
                    Divider().overlay(Palette.line.color)
                }
                SchemaFieldsList(fields: media.fields, depth: 0)
            }
        } else if let exampleJSON = media.exampleJSON {
            codeBlock(exampleJSON)
        } else {
            HStack(spacing: Space.s) {
                Text("Schema:")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.faint.color)
                Text(verbatim: media.rootTypeLabel)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.muted.color)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s + Space.xxs)
        }
    }

    private func schemaHeaderSummary(for media: OperationContract.MediaContent) -> String? {
        if media.rootTypeLabel.hasPrefix("[") {
            return String(localized: "Array of \(media.rootTypeLabel)")
        }
        if let title = media.schemaTitle, !title.isEmpty {
            return title
        }
        return nil
    }

    // MARK: Raw OpenAPI JSON

    private var rawJSONSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Space.s) {
                SectionLabel(text: String(localized: "Raw OpenAPI"))
                if !operationPointer.isEmpty {
                    Text(verbatim: operationPointer)
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.faint.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: Space.s)
                copyButton(
                    text: contract.rawJSON,
                    help: String(localized: "Copy raw OpenAPI operation JSON"),
                    accessibilityLabel: String(localized: "Copy raw OpenAPI JSON"),
                    toastTitle: String(localized: "Copied OpenAPI JSON")
                )
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, Space.s)

            Divider().overlay(Palette.line.color)

            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: contract.rawJSON)
                    .font(Typo.codeSmall)
                    .foregroundStyle(Palette.ink.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Space.m)
            }
            .background(Palette.codeBackground.color)
        }
    }

    private func codeBlock(_ text: String) -> some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Text(verbatim: text)
                .font(Typo.codeSmall)
                .foregroundStyle(Palette.ink.color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(Space.m)
        }
        .background(Palette.codeBackground.color)
    }

    private func copyButton(
        text: String,
        help: String,
        accessibilityLabel: String,
        toastTitle: String
    ) -> some View {
        CopyActionButton(
            title: String(localized: "Copy"),
            copiedTitle: String(localized: "Copied"),
            symbol: "doc.on.doc",
            kind: .secondary,
            size: .small,
            helpText: help,
            accessibilityLabel: accessibilityLabel,
            copiedAnnouncement: toastTitle
        ) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            onCopy?(toastTitle)
            return true
        }
    }

    // MARK: Helpers

    private func statusTone(for entry: OperationContract.ResponseEntry) -> Tone {
        switch entry.statusBand {
        case 2: .ok
        case 3: .accent
        case 4: .warn
        case 5: .bad
        default: .neutral
        }
    }

    private func statusAccessibilityLabel(for entry: OperationContract.ResponseEntry) -> String {
        if let description = entry.description {
            return String(localized: "Status \(entry.status): \(description)")
        }
        return String(localized: "Status \(entry.status)")
    }

    private func syncInitialSelectionIfNeeded() {
        if selectedResponseStatus.isEmpty, let first = contract.responses.first {
            selectedResponseStatus = first.status
        }
    }

    private func resetSelectionForCurrentContract() {
        selectedResponseStatus = contract.responses.first?.status ?? ""
        selectedRequestMediaType = ""
        selectedResponseMediaType = ""
        requestBodyMode = .fields
        responseBodyMode = .fields
    }
}

// MARK: - Recursive schema fields tree

/// Renders decoded `OperationContract.SchemaField` rows with calm hairline indentation.
private struct SchemaFieldsList: View {
    let fields: [OperationContract.SchemaField]
    let depth: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                SchemaFieldRow(field: field, depth: depth)
                if !field.children.isEmpty {
                    SchemaFieldsList(fields: field.children, depth: depth + 1)
                }
                if depth == 0 && index < fields.count - 1 {
                    Divider().overlay(Palette.line.color)
                }
            }
        }
    }
}

private struct SchemaFieldRow: View {
    let field: OperationContract.SchemaField
    let depth: Int

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if depth > 0 {
                HStack(spacing: Space.m - 1) {
                    ForEach(0..<depth, id: \.self) { _ in
                        Rectangle()
                            .fill(Palette.line.color)
                            .frame(width: 1)
                            .padding(.vertical, Space.xxs)
                    }
                }
                .padding(.leading, Space.m)
                .padding(.trailing, Space.s)
            }

            VStack(alignment: .leading, spacing: Space.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                    Text(verbatim: field.name)
                        .font(Typo.codeSmall.weight(depth == 0 ? .semibold : .medium))
                        .foregroundStyle(Palette.ink.color)
                        .lineLimit(1)
                        .textSelection(.enabled)
                    if field.required {
                        TagBadge(text: String(localized: "REQUIRED"), tone: .warn)
                            .fixedSize()
                    }
                    if field.deprecated {
                        TagBadge(text: String(localized: "DEPRECATED"), tone: .bad)
                            .fixedSize()
                    }
                    if field.readOnly {
                        TagBadge(text: String(localized: "READ-ONLY"), tone: .neutral)
                            .fixedSize()
                    }
                    if field.writeOnly {
                        TagBadge(text: String(localized: "WRITE-ONLY"), tone: .neutral)
                            .fixedSize()
                    }
                    if field.isCycle {
                        TagBadge(text: String(localized: "RECURSIVE"), tone: .neutral)
                            .fixedSize()
                    }
                    Spacer(minLength: Space.s)
                    Text(verbatim: field.typeLabel)
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.muted.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if let description = field.description {
                    Text(verbatim: description)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.muted.color)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !field.enumValues.isEmpty {
                    HStack(spacing: Space.xs) {
                        Text("Enum:")
                            .font(Typo.caption)
                            .foregroundStyle(Palette.faint.color)
                        Text(verbatim: field.enumValues.joined(separator: ", "))
                            .font(Typo.codeSmall)
                            .foregroundStyle(Palette.muted.color)
                            .lineLimit(2)
                    }
                }
            }
            .padding(.leading, depth == 0 ? Space.m : 0)
            .padding(.trailing, Space.m)
            .padding(.vertical, depth == 0 ? Space.s + Space.xxs : Space.xs + Space.xxs)
        }
    }
}
