import SpeclyCore
import SwiftUI

/// Split GraphQL editor for the Body tab: Query editor (with multi-operation picker),
/// Variables JSON editor (with inline validity indicator), Fetch Schema action, and
/// collapsible Schema Explorer drawer.
struct GraphQLBodyView: View {
    @Bindable var model: AppModel
    let draft: RequestDraft

    @SwiftUI.Environment(Theme.self) private var theme
    @State private var schemaCache = GraphQLSchemaCache.shared
    @State private var showSchemaExplorer = false
    @State private var variablesFormatTicket = 0

    private var endpointURL: String {
        model.graphqlEndpointURL(for: draft)
    }

    private var cachedEntry: GraphQLSchemaCache.Entry? {
        schemaCache.entry(for: endpointURL)
    }

    private var isFetchingSchema: Bool {
        schemaCache.isLoading(for: endpointURL)
    }

    private var schemaError: String? {
        schemaCache.error(for: endpointURL)
    }

    private var namedOperations: [String] {
        GraphQLOperationParser.operationNames(in: draft.graphqlQuery)
    }

    private var variablesValidation: VariablesValidation {
        VariablesValidation.check(draft.graphqlVariables)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            toolbarBar

            if let schemaError {
                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 10))
                        .accessibilityHidden(true)
                    Text(verbatim: schemaError)
                        .lineLimit(2)
                }
                .font(Typo.caption.weight(.medium))
                .foregroundStyle(Palette.bad.color)
            }

            querySection
            variablesSection

            if showSchemaExplorer, let schema = cachedEntry?.schema {
                GraphQLSchemaBrowserView(schema: schema) { field, rootKind in
                    insertOperation(field: field, rootKind: rootKind, schema: schema)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .motion(Motion.base, value: showSchemaExplorer)
        .onChange(of: namedOperations) { _, names in
            syncOperationSelection(names: names)
        }
        .onReceive(NotificationCenter.default.publisher(for: .demoShowGraphQLSchema)) { _ in
            withMotion(Motion.fast) { showSchemaExplorer = true }
        }
    }

    // MARK: - Toolbar

    private var toolbarBar: some View {
        HStack(spacing: Space.s) {
            if namedOperations.count > 1 {
                operationPicker
            }

            Button {
                schemaCache.fetch(model: model, draft: draft)
            } label: {
                HStack(spacing: Space.xs) {
                    if isFetchingSchema {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 11, weight: .medium))
                    }
                    Text(cachedEntry == nil ? String(localized: "Fetch Schema") : String(localized: "Refresh Schema"))
                }
            }
            .buttonStyle(.specly(.secondary, size: .small))
            .fixedSize(horizontal: true, vertical: false)
            .disabled(isFetchingSchema || endpointURL.isEmpty)
            .help("Send a GraphQL introspection query to the current endpoint")

            if let entry = cachedEntry {
                schemaStatusPill(entry.schema)
                    .fixedSize(horizontal: true, vertical: false)
            }

            Spacer(minLength: 0)

            if cachedEntry != nil {
                Button {
                    withMotion(Motion.fast) {
                        showSchemaExplorer.toggle()
                    }
                } label: {
                    Label(
                        showSchemaExplorer ? String(localized: "Hide Schema") : String(localized: "Schema"),
                        systemImage: showSchemaExplorer ? "sidebar.right" : "doc.text.magnifyingglass"
                    )
                    .foregroundStyle(showSchemaExplorer ? theme.accent.base.color : Palette.ink.color)
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .fixedSize(horizontal: true, vertical: false)
                .help(showSchemaExplorer ? String(localized: "Hide GraphQL Schema Explorer") : String(localized: "Browse queries, mutations, subscriptions, and types from the introspected schema"))
            }
        }
    }

    private var operationPicker: some View {
        let activeName = effectiveOperationName
        return Menu {
            ForEach(namedOperations, id: \.self) { name in
                Button {
                    update { $0.graphqlOperationName = name }
                } label: {
                    Text(verbatim: name + (name == activeName ? "  ✓" : ""))
                }
            }
        } label: {
            HStack(spacing: Space.xs) {
                Text(String(localized: "Operation"))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.muted.color)
                Text(verbatim: activeName ?? namedOperations.first ?? "")
                    .font(Typo.codeSmall.weight(.medium))
                    .foregroundStyle(Palette.ink.color)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Palette.faint.color)
            }
            .padding(.horizontal, Space.s)
            .frame(height: 24)
            .speclyCard(fill: Palette.raised.color, stroke: Palette.line.color, radius: Radius.s)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel(String(localized: "GraphQL operation name"))
    }

    private func schemaStatusPill(_ schema: GraphQLSchema) -> some View {
        let typeCount = schema.userTypes.count
        let queryCount = schema.queries.count
        let mutationCount = schema.mutations.count
        var parts = ["\(typeCount) types", "\(queryCount) queries"]
        if mutationCount > 0 { parts.append("\(mutationCount) mutations") }

        return HStack(spacing: Space.xs) {
            Circle()
                .fill(Palette.ok.color)
                .frame(width: 6, height: 6)
            Text(verbatim: parts.joined(separator: " · "))
                .font(Typo.digits(11, weight: .medium))
                .foregroundStyle(Palette.muted.color)
                .lineLimit(1)
        }
        .padding(.horizontal, Space.s)
        .frame(height: 22)
        .background(Palette.okSoft.color.opacity(0.65), in: Capsule())
    }

    // MARK: - Query Editor

    private var querySection: some View {
        let declaredVars = GraphQLOperationParser.variableNames(in: draft.graphqlQuery, operationName: effectiveOperationName)
        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                Text(String(localized: "Query"))
                    .font(Typo.captionStrong)
                    .foregroundStyle(Palette.muted.color)
                if !declaredVars.isEmpty {
                    Text(verbatim: declaredVars.map { "$\($0)" }.joined(separator: ", "))
                        .font(Typo.codeSmall)
                        .foregroundStyle(Palette.faint.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }

            TemplateField(
                text: Binding(
                    get: { model.currentDraft?.graphqlQuery ?? "" },
                    set: { value in update { $0.graphqlQuery = value } }
                ),
                placeholder: "query {\n  ...\n}",
                json: false,
                multiline: true,
                variables: true,
                fontSize: 13,
                lookup: { model.variableInfo($0) },
                accessibilityLabel: String(localized: "GraphQL query")
            )
            .padding(Space.xs)
            .frame(minHeight: 190)
            .speclyCard(fill: Palette.codeBackground.color, stroke: Palette.line.color)
        }
    }

    // MARK: - Variables Editor

    private var variablesSection: some View {
        let validation = variablesValidation
        let strokeColor: Color = switch validation {
        case .invalid: Palette.bad.color.opacity(0.55)
        case .valid, .empty: Palette.line.color
        }

        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.s) {
                Text(String(localized: "Variables (JSON)"))
                    .font(Typo.captionStrong)
                    .foregroundStyle(Palette.muted.color)

                switch validation {
                case .empty:
                    Text(String(localized: "Optional"))
                        .font(Typo.caption)
                        .foregroundStyle(Palette.faint.color)
                case .valid:
                    Label(String(localized: "Valid JSON"), systemImage: "checkmark.circle.fill")
                        .font(Typo.caption.weight(.medium))
                        .foregroundStyle(Palette.ok.color)
                case let .invalid(message, line, column):
                    let prefix = line.map { colLine in
                        column.map { "Line \(colLine), column \($0): " } ?? "Line \(colLine): "
                    } ?? ""
                    Label(prefix + message, systemImage: "exclamationmark.triangle.fill")
                        .font(Typo.caption.weight(.medium))
                        .foregroundStyle(Palette.bad.color)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 0)

                if !draft.graphqlVariables.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button(String(localized: "Format")) { variablesFormatTicket += 1 }
                        .buttonStyle(.specly(.secondary, size: .small))
                        .help("Format variables JSON (⇧⌘F)")
                }
            }

            TemplateField(
                text: Binding(
                    get: { model.currentDraft?.graphqlVariables ?? "" },
                    set: { value in update { $0.graphqlVariables = value } }
                ),
                placeholder: "{\n  \"id\": \"1\"\n}",
                json: true,
                multiline: true,
                variables: true,
                fontSize: 13,
                lookup: { model.variableInfo($0) },
                accessibilityLabel: String(localized: "GraphQL variables JSON"),
                formatTicket: variablesFormatTicket,
                formatter: { JSONText.format($0, indent: 2) },
                onFormatShortcut: { variablesFormatTicket += 1 },
                errorLine: validation.errorLine.map { max(0, $0 - 1) }
            )
            .padding(Space.xs)
            .frame(minHeight: 110)
            .speclyCard(fill: Palette.codeBackground.color, stroke: strokeColor)
        }
    }

    // MARK: - Helpers

    private var effectiveOperationName: String? {
        if let selected = draft.graphqlOperationName, namedOperations.contains(selected) {
            return selected
        }
        return namedOperations.first
    }

    private func syncOperationSelection(names: [String]) {
        if names.count <= 1 {
            if draft.graphqlOperationName != nil {
                update { $0.graphqlOperationName = nil }
            }
        } else if let current = draft.graphqlOperationName, !names.contains(current) {
            update { $0.graphqlOperationName = names.first }
        } else if draft.graphqlOperationName == nil {
            update { $0.graphqlOperationName = names.first }
        }
    }

    private func insertOperation(field: GraphQLField, rootKind: GraphQLOperationKind, schema: GraphQLSchema) {
        let generated = GraphQLIntrospection.starterOperation(for: field, rootKind: rootKind, in: schema)
        update { draft in
            let existing = draft.graphqlQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if existing.isEmpty {
                draft.graphqlQuery = generated.query
            } else {
                draft.graphqlQuery = existing + "\n\n" + generated.query
            }

            let names = GraphQLOperationParser.operationNames(in: draft.graphqlQuery)
            if names.count > 1, let insertedName = GraphQLOperationParser.operationNames(in: generated.query).first {
                draft.graphqlOperationName = insertedName
            }

            if let starterVars = generated.variablesJSON,
               draft.graphqlVariables.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                draft.graphqlVariables = starterVars
            }
        }
    }

    private func update(_ change: (inout RequestDraft) -> Void) {
        guard var current = model.currentDraft else { return }
        change(&current)
        model.currentDraft = current
    }
}

// MARK: - Variables JSON Validation

private enum VariablesValidation: Equatable {
    case empty
    case valid
    case invalid(message: String, line: Int?, column: Int?)

    var errorLine: Int? {
        if case let .invalid(_, line, _) = self { return line }
        return nil
    }

    static func check(_ text: String) -> VariablesValidation {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .empty }
        var blanked = text
        while let range = blanked.range(of: #"\{\{[^{}]*\}\}"#, options: .regularExpression) {
            blanked.replaceSubrange(range, with: "0" + String(repeating: " ", count: blanked[range].count - 1))
        }
        do {
            let node = try JSONNode.parseJSON(blanked)
            guard case .object = node else {
                return .invalid(message: String(localized: "Must be a JSON object"), line: 1, column: 1)
            }
            return .valid
        } catch {
            var message = error.message
            if let colon = message.range(of: #"^Invalid JSON at line \d+, column \d+: "#, options: .regularExpression) {
                message.removeSubrange(colon)
            }
            return .invalid(message: message, line: error.line ?? 1, column: error.column ?? 1)
        }
    }
}
