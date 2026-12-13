import SpeclyCore
import SpeclyOpenAPI
import SwiftUI

/// The tables of the live request: rows from the draft, spec findings and completions.
extension AppModel {
    /// The draft's params at `location` as table rows, with spec findings and header checks.
    func rows(_ location: ParameterLocation) -> [KVRow] {
        guard let draft = currentDraft else { return [] }
        let checker = live?.parameterChecker
        return draft.params.filter { $0.location == location }.map { param in
            var row = KVRow(id: param.uid, enabled: param.enabled, name: param.name, value: param.value,
                            fromSpec: param.fromSpec, locked: location == .path && param.fromSpec,
                            required: param.required, typeText: param.typeText, description: param.description,
                            placeholder: Self.placeholder(param))
            if let spec = specParameter(param), let checker, param.enabled {
                // Templates are checked once sent; a value left empty is the "Required" line.
                if !param.value.isEmpty, !param.value.contains("{{") {
                    row.findings = checker.check(param.value, for: spec).map(\.message)
                }
            }
            if location == .header, let issue = headerSendIssues[param.name.lowercased()] {
                // The transport refused this header before connecting.
                row.findings.append(issue)
            }
            if location == .header, param.enabled {
                row.findings += HeaderValidation.issues(name: param.name, value: param.value).map(\.message)
                if let control = HeaderRules.transportControl(for: param.name) {
                    // The transport's own note: what a row of this name does (it is sent).
                    row.findings.append(control.note)
                }
            }
            return row
        }
    }

    /// Writes table rows back into the draft, keeping the other locations as they are.
    func setRows(_ rows: [KVRow], _ location: ParameterLocation) {
        guard var draft = currentDraft else { return }
        let existing = Dictionary(uniqueKeysWithValues: draft.params.map { ($0.uid, $0) })
        let updated: [DraftParam] = rows.map { row in
            if var param = existing[row.id] {
                param.name = row.fromSpec ? param.name : row.name
                param.value = row.value
                param.enabled = row.locked || row.enabled
                return param
            }
            // The table's id is kept: the row just added from the ghost row keeps the focus.
            return DraftParam.user(row.name, row.value, enabled: row.enabled, location: location, id: row.id)
        }
        // This location's rows take the place of the old ones, in the table's order.
        var params: [DraftParam] = []
        var placed = false
        for param in draft.params {
            if param.location == location {
                if !placed { params += updated; placed = true }
            } else {
                params.append(param)
            }
        }
        if !placed { params += updated }
        draft.params = params
        currentDraft = draft
    }

    /// The table binding for a location.
    func rowsBinding(_ location: ParameterLocation) -> Binding<[KVRow]> {
        Binding(get: { self.rows(location) }, set: { self.setRows($0, location) })
    }

    func specParameter(_ param: DraftParam) -> APIParameter? {
        guard param.fromSpec else { return nil }
        return currentOperation?.parameters.first { $0.name == param.name && $0.location == param.location }
    }

    /// Typing, completion and paste behaviour of a table.
    func tableOptions(_ location: ParameterLocation) -> KVTableOptions {
        let noun: String = switch location {
        case .header: String(localized: "header")
        case .path: String(localized: "path parameter")
        default: String(localized: "parameter")
        }
        return KVTableOptions(
            noun: noun,
            nameCompletions: { [weak self] typed in self?.nameCompletions(typed, location) ?? [] },
            valueCompletions: { [weak self] name, typed in self?.valueCompletions(name: name, typed: typed, location) ?? [] },
            parsePaste: { text in Self.parsePaste(text, location) },
            lookup: { [weak self] in self?.variableInfo($0) ?? .runtime("") },
            editable: location != .path, valuesEditable: true)
    }

    private func nameCompletions(_ typed: String, _ location: ParameterLocation) -> [String] {
        let present = Set(currentDraft?.params.filter { $0.location == location }.map { $0.name.lowercased() } ?? [])
        var names = currentOperation?.parameters.filter { $0.location == location }.map(\.name) ?? []
        if location == .header { names += CommonHeaders.names }
        return Self.matching(names.filter { !present.contains($0.lowercased()) }, typed)
    }

    private func valueCompletions(name: String, typed: String, _ location: ParameterLocation) -> [String] {
        var values: [String] = []
        if let spec = currentOperation?.parameters.first(where: { $0.name == name && $0.location == location }),
           let checker = live?.parameterChecker {
            let suggestions = checker.suggestions(for: spec)
            values += suggestions.enumValues + (suggestions.defaultValue.map { [$0] } ?? []) + suggestions.examples
        }
        if location == .header { values += CommonHeaders.values(for: name) }
        return Self.matching(values, typed)
    }

    /// Prefix matches first, then other matches, case-insensitive, without duplicates.
    static func matching(_ candidates: [String], _ typed: String) -> [String] {
        var seen = Set<String>()
        let unique = candidates.filter { seen.insert($0).inserted }
        guard !typed.isEmpty else { return [] }
        let lower = typed.lowercased()
        let prefix = unique.filter { $0.lowercased().hasPrefix(lower) && $0.count > typed.count }
        return Array(prefix.prefix(12))
    }

    /// A pasted query string (`a=1&b=2`, `?a=1`, a whole URL), header block or curl `-H` lines.
    static func parsePaste(_ text: String, _ location: ParameterLocation) -> [SpeclyCore.Parameter] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.split(whereSeparator: \.isNewline)
        let curl = trimmed.contains("-H ") || trimmed.contains("--header")
        if location == .header || curl || lines.count > 1 && lines.allSatisfy({ $0.contains(":") }) {
            let rows = BulkEdit.parseHeaderBlock(trimmed)
            return rows.count >= 1 && (lines.count > 1 || curl || trimmed.contains(": ")) ? rows : []
        }
        if location == .query, trimmed.contains("="), trimmed.contains("&") || trimmed.hasPrefix("?") || trimmed.contains("://") {
            return BulkEdit.parseQueryString(trimmed)
        }
        return []
    }

    private static func placeholder(_ param: DraftParam) -> String {
        // The spec's example first: it shows what to type without being sent.
        if !param.example.isEmpty { return param.example }
        var parts: [String] = []
        if !param.typeText.isEmpty { parts.append(param.typeText) }
        if param.required || param.location == .path { parts.append(String(localized: "required")) }
        return parts.isEmpty ? String(localized: "value") : parts.joined(separator: " · ")
    }
}

/// Header names and values offered while typing.
enum CommonHeaders {
    static let names = [
        "Accept", "Accept-Encoding", "Accept-Language", "Authorization", "Cache-Control", "Content-Type",
        "Cookie", "If-Match", "If-None-Match", "If-Modified-Since", "Idempotency-Key", "Origin", "Prefer",
        "Range", "Referer", "User-Agent", "X-Request-ID", "X-API-Key", "X-Correlation-ID", "X-Forwarded-For",
    ]

    static func values(for name: String) -> [String] {
        switch name.lowercased() {
        case "content-type", "accept":
            ["application/json", "application/x-www-form-urlencoded", "multipart/form-data", "text/plain",
             "application/xml", "application/octet-stream", "*/*"]
        case "cache-control": ["no-cache", "no-store", "max-age=0", "must-revalidate"]
        case "accept-encoding": ["gzip, deflate, br", "gzip", "identity"]
        case "prefer": ["return=representation", "return=minimal", "respond-async"]
        default: []
        }
    }
}

// MARK: URL sync

extension AppModel {
    /// The URL bar's text while editing: the path with its values, then the enabled query rows.
    var urlEditText: String {
        guard let draft = currentDraft else { return "" }
        let items = draft.params
            .filter { $0.location == .query && $0.enabled && !$0.name.isEmpty }
            .map { QueryItem(name: $0.name, value: $0.value, enabled: true, rawName: $0.rawName, rawValue: $0.rawValue) }
        if let overrideBase = draft.urlOverride, !overrideBase.isEmpty {
            return URLQuery.join(URLParts(base: overrideBase, items: items, fragment: nil))
        }
        var path = draft.pathTemplate
        for param in draft.params where param.location == .path && !param.value.isEmpty {
            path = path.replacingOccurrences(of: "{\(param.name)}", with: param.value)
        }
        // The spelling that is really sent, so the bar never differs from the wire.
        return URLQuery.join(URLParts(base: path, items: items, fragment: nil))
    }

    /// Applies an edited URL: query rows follow the text (preserving raw percent-encoding for
    /// presigned URLs), and pasting a full `http://`, `https://`, or `{{var}}` URL stores it as
    /// an explicit `urlOverride` instead of stripping the host.
    @discardableResult
    func applyURLEdit(_ text: String) -> Bool {
        guard var draft = currentDraft else { return true }
        let edited = text.trimmingCharacters(in: .whitespaces)
        let parts = URLQuery.split(edited)
        let isAbsoluteOrTemplate = parts.base.contains("://") || parts.base.hasPrefix("{{")

        let previous = draft.params.filter { $0.location == .query }
        let previousItems = previous.map {
            QueryItem(name: $0.name, value: $0.value, enabled: $0.enabled && !$0.name.isEmpty, rawName: $0.rawName, rawValue: $0.rawValue)
        }
        let merged = URLQuery.merge(parsed: parts.items, previous: previousItems)

        var unused = previous
        var query: [DraftParam] = []
        for item in merged {
            if !item.enabled, let index = unused.firstIndex(where: { !$0.enabled && $0.name == item.name }) {
                query.append(unused.remove(at: index)); continue
            }
            if let index = unused.firstIndex(where: { $0.name == item.name }) {
                var param = unused.remove(at: index)
                param.value = item.value ?? ""
                param.rawName = item.rawName
                param.rawValue = item.rawValue
                param.enabled = true
                query.append(param)
            } else {
                query.append(.user(item.name, item.value ?? "", enabled: true, location: .query, rawName: item.rawName, rawValue: item.rawValue))
            }
        }
        // Spec rows the text left out stay, turned off; user rows go.
        for var param in unused where param.fromSpec { param.enabled = false; query.append(param) }

        var matched = true
        if isAbsoluteOrTemplate {
            draft.urlOverride = parts.base
            if draft.isDiskRequest { draft.diskURLTemplate = parts.base }
        } else {
            draft.urlOverride = nil
            if let values = Self.pathValues(parts.base, template: draft.pathTemplate) {
                for index in draft.params.indices where draft.params[index].location == .path {
                    if let value = values[draft.params[index].name] { draft.params[index].value = value }
                }
            } else {
                matched = false
            }
        }
        var params: [DraftParam] = []
        var placed = false
        for param in draft.params {
            if param.location == .query {
                if !placed { params += query; placed = true }
            } else {
                params.append(param)
            }
        }
        if !placed { params += query }
        draft.params = params
        currentDraft = draft
        return matched
    }

    /// `{name}` values when `path` fits `template` (`/pet/{petId}` and `/pet/12` → petId 12).
    static func pathValues(_ path: String, template: String) -> [String: String]? {
        let pathParts = path.split(separator: "/", omittingEmptySubsequences: false)
        let templateParts = template.split(separator: "/", omittingEmptySubsequences: false)
        guard pathParts.count == templateParts.count else { return nil }
        var values: [String: String] = [:]
        for (segment, pattern) in zip(pathParts, templateParts) {
            if pattern.hasPrefix("{"), pattern.hasSuffix("}") {
                values[String(pattern.dropFirst().dropLast())] = String(segment).removingPercentEncoding ?? String(segment)
            } else if segment != pattern {
                return nil
            }
        }
        return values
    }
}
