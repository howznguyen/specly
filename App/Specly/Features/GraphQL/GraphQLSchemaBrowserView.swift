import SpeclyCore
import SwiftUI

/// Collapsible Schema Explorer drawer for inspecting GraphQL Queries, Mutations,
/// Subscriptions, and Types, and inserting starter operations into the Query editor.
struct GraphQLSchemaBrowserView: View {
    enum Section: String, CaseIterable, Hashable {
        case queries
        case mutations
        case subscriptions
        case types
    }

    let schema: GraphQLSchema
    let onInsert: (GraphQLField, GraphQLOperationKind) -> Void

    @State private var section: Section = .queries
    @State private var searchText = ""
    @State private var expandedItemIDs: Set<String> = []

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredQueries: [GraphQLField] { filterFields(schema.queries) }
    private var filteredMutations: [GraphQLField] { filterFields(schema.mutations) }
    private var filteredSubscriptions: [GraphQLField] { filterFields(schema.subscriptions) }
    private var filteredTypes: [GraphQLType] {
        let base = schema.userTypes.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        guard !trimmedSearch.isEmpty else { return base }
        return base.filter { type in
            type.name.lowercased().contains(trimmedSearch)
                || (type.description?.lowercased().contains(trimmedSearch) ?? false)
                || (type.fields?.contains { $0.name.lowercased().contains(trimmedSearch) } ?? false)
                || (type.inputFields?.contains { $0.name.lowercased().contains(trimmedSearch) } ?? false)
        }
    }

    private var sectionItems: [SpeclySegmented<Section>.Item] {
        [
            .init(value: .queries, title: String(localized: "Queries"), count: filteredQueries.count),
            .init(value: .mutations, title: String(localized: "Mutations"), count: filteredMutations.count),
            .init(value: .subscriptions, title: String(localized: "Subscriptions"), count: filteredSubscriptions.count),
            .init(value: .types, title: String(localized: "Types"), count: filteredTypes.count),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                SectionLabel(text: String(localized: "Schema Explorer"))
                Spacer(minLength: 0)
                searchField
            }

            SpeclySegmented(selection: $section, items: sectionItems, compact: true)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    switch section {
                    case .queries:
                        fieldList(filteredQueries, kind: .query)
                    case .mutations:
                        fieldList(filteredMutations, kind: .mutation)
                    case .subscriptions:
                        fieldList(filteredSubscriptions, kind: .subscription)
                    case .types:
                        typeList(filteredTypes)
                    }
                }
            }
            .frame(minHeight: 160, maxHeight: 280)
            .speclyCard(fill: Palette.pane.color, stroke: Palette.line.color, radius: Radius.s)
        }
        .padding(Space.m)
        .speclyCard(fill: Palette.raised.color, stroke: Palette.line.color, radius: Radius.m)
    }

    // MARK: - Search Field

    private var searchField: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundStyle(Palette.faint.color)
            TextField(String(localized: "Filter schema…"), text: $searchText)
                .textFieldStyle(.plain)
                .font(Typo.callout)
                .frame(width: 170)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(Palette.faint.color)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Clear schema filter"))
            }
        }
        .padding(.horizontal, Space.s)
        .frame(height: 24)
        .speclyCard(fill: Palette.pane.color, stroke: Palette.line.color, radius: Radius.s)
    }

    // MARK: - Field List

    @ViewBuilder
    private func fieldList(_ fields: [GraphQLField], kind: GraphQLOperationKind) -> some View {
        if fields.isEmpty {
            emptyState(trimmedSearch.isEmpty
                       ? String(localized: "No \(kind.rawValue) fields in this schema.")
                       : String(localized: "No matching \(kind.rawValue) fields."))
        } else {
            ForEach(Array(fields.enumerated()), id: \.element.name) { idx, field in
                if idx > 0 { Divider().overlay(Palette.line.color) }
                fieldRow(field, kind: kind)
            }
        }
    }

    private func fieldRow(_ field: GraphQLField, kind: GraphQLOperationKind) -> some View {
        let rowID = "\(kind.rawValue).\(field.name)"
        let expanded = expandedItemIDs.contains(rowID)

        return VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .center, spacing: Space.s) {
                Button {
                    withMotion(Motion.fast) {
                        if expanded { expandedItemIDs.remove(rowID) } else { expandedItemIDs.insert(rowID) }
                    }
                } label: {
                    HStack(spacing: Space.xs) {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(Palette.faint.color)
                            .frame(width: 10)
                        Text(verbatim: field.name)
                            .font(Typo.codeSmall.weight(.semibold))
                            .foregroundStyle(field.isDeprecated ? Palette.muted.color : Palette.ink.color)
                            .strikethrough(field.isDeprecated)
                        Text(verbatim: ": \(field.type.displayName)")
                            .font(Typo.codeSmall)
                            .foregroundStyle(Theme.shared.accent.base.color)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if field.isDeprecated {
                            deprecatedBadge
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)

                if !field.args.isEmpty {
                    Text(verbatim: "\(field.args.count) \(field.args.count == 1 ? "arg" : "args")")
                        .font(Typo.digits(10.5))
                        .foregroundStyle(Palette.faint.color)
                }

                Button(String(localized: "Insert")) {
                    onInsert(field, kind)
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .help("Insert starter \(kind.rawValue) for \(field.name)")
            }

            if expanded {
                VStack(alignment: .leading, spacing: Space.xs) {
                    if let description = field.description, !description.isEmpty {
                        Text(verbatim: description)
                            .font(Typo.caption)
                            .foregroundStyle(Palette.muted.color)
                    }
                    if field.isDeprecated, let reason = field.deprecationReason, !reason.isEmpty {
                        Text(verbatim: "Deprecated: \(reason)")
                            .font(Typo.caption)
                            .foregroundStyle(Palette.warn.color)
                    }
                    if !field.args.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(String(localized: "Arguments"))
                                .font(Typo.captionStrong)
                                .foregroundStyle(Palette.faint.color)
                            ForEach(field.args, id: \.name) { arg in
                                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                                    Text(verbatim: arg.name)
                                        .font(Typo.codeSmall)
                                        .foregroundStyle(Palette.ink.color)
                                    Text(verbatim: arg.type.displayName)
                                        .font(Typo.codeSmall)
                                        .foregroundStyle(Palette.muted.color)
                                    if let def = arg.defaultValue {
                                        Text(verbatim: "= \(def)")
                                            .font(Typo.codeSmall)
                                            .foregroundStyle(Palette.faint.color)
                                    }
                                    if let desc = arg.description, !desc.isEmpty {
                                        Text(verbatim: "— \(desc)")
                                            .font(Typo.caption)
                                            .foregroundStyle(Palette.faint.color)
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.leading, Space.m + Space.xs)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
    }

    // MARK: - Type List

    @ViewBuilder
    private func typeList(_ types: [GraphQLType]) -> some View {
        if types.isEmpty {
            emptyState(String(localized: "No matching types."))
        } else {
            ForEach(Array(types.enumerated()), id: \.element.name) { idx, type in
                if idx > 0 { Divider().overlay(Palette.line.color) }
                typeRow(type)
            }
        }
    }

    private func typeRow(_ type: GraphQLType) -> some View {
        let rowID = "type.\(type.name)"
        let expanded = expandedItemIDs.contains(rowID)

        return VStack(alignment: .leading, spacing: Space.xs) {
            Button {
                withMotion(Motion.fast) {
                    if expanded { expandedItemIDs.remove(rowID) } else { expandedItemIDs.insert(rowID) }
                }
            } label: {
                HStack(spacing: Space.xs) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.faint.color)
                        .frame(width: 10)
                    Text(verbatim: type.name)
                        .font(Typo.codeSmall.weight(.semibold))
                        .foregroundStyle(Palette.ink.color)
                    Text(verbatim: type.kind.rawValue)
                        .font(Typo.badge)
                        .foregroundStyle(Palette.muted.color)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Palette.selection.color, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
                    Spacer(minLength: 0)
                    if let count = memberCount(of: type) {
                        Text(verbatim: "\(count)")
                            .font(Typo.digits(10.5))
                            .foregroundStyle(Palette.faint.color)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(alignment: .leading, spacing: Space.xs) {
                    if let description = type.description, !description.isEmpty {
                        Text(verbatim: description)
                            .font(Typo.caption)
                            .foregroundStyle(Palette.muted.color)
                    }
                    if let fields = type.fields, !fields.isEmpty {
                        ForEach(fields, id: \.name) { field in
                            HStack(spacing: Space.xs) {
                                Text(verbatim: field.name)
                                    .font(Typo.codeSmall)
                                    .foregroundStyle(Palette.ink.color)
                                Text(verbatim: ": \(field.type.displayName)")
                                    .font(Typo.codeSmall)
                                    .foregroundStyle(Palette.muted.color)
                                if field.isDeprecated { deprecatedBadge }
                            }
                        }
                    }
                    if let inputFields = type.inputFields, !inputFields.isEmpty {
                        ForEach(inputFields, id: \.name) { input in
                            HStack(spacing: Space.xs) {
                                Text(verbatim: input.name)
                                    .font(Typo.codeSmall)
                                    .foregroundStyle(Palette.ink.color)
                                Text(verbatim: ": \(input.type.displayName)")
                                    .font(Typo.codeSmall)
                                    .foregroundStyle(Palette.muted.color)
                            }
                        }
                    }
                    if let enumValues = type.enumValues, !enumValues.isEmpty {
                        ForEach(enumValues, id: \.name) { val in
                            HStack(spacing: Space.xs) {
                                Text(verbatim: val.name)
                                    .font(Typo.codeSmall)
                                    .foregroundStyle(Palette.ink.color)
                                if val.isDeprecated { deprecatedBadge }
                            }
                        }
                    }
                    if let possibleTypes = type.possibleTypes, !possibleTypes.isEmpty {
                        Text(verbatim: possibleTypes.compactMap(\.name).joined(separator: " | "))
                            .font(Typo.codeSmall)
                            .foregroundStyle(Palette.muted.color)
                    }
                }
                .padding(.leading, Space.m + Space.xs)
                .padding(.top, 2)
            }
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
    }

    // MARK: - Helpers

    private var deprecatedBadge: some View {
        Text(String(localized: "DEPRECATED"))
            .font(Typo.badge)
            .foregroundStyle(Palette.warn.color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Palette.warnSoft.color, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
    }

    private func emptyState(_ text: String) -> some View {
        Text(text)
            .font(Typo.callout)
            .foregroundStyle(Palette.muted.color)
            .frame(maxWidth: .infinity, minHeight: 56)
            .padding(.horizontal, Space.m)
    }

    private func filterFields(_ fields: [GraphQLField]) -> [GraphQLField] {
        guard !trimmedSearch.isEmpty else { return fields }
        return fields.filter { field in
            field.name.lowercased().contains(trimmedSearch)
                || field.type.displayName.lowercased().contains(trimmedSearch)
                || (field.description?.lowercased().contains(trimmedSearch) ?? false)
                || field.args.contains { $0.name.lowercased().contains(trimmedSearch) }
        }
    }

    private func memberCount(of type: GraphQLType) -> Int? {
        if let fields = type.fields { return fields.count }
        if let inputFields = type.inputFields { return inputFields.count }
        if let enumValues = type.enumValues { return enumValues.count }
        if let possibleTypes = type.possibleTypes { return possibleTypes.count }
        return nil
    }
}
