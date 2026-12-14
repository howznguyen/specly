import Foundation

/// A redacted point-in-time capture of an HTTP response for comparison across runs or environments.
///
/// Cross-platform (`Foundation` only). All stored values should already be scrubbed of secrets
/// via ``redacted(id:endpointKey:label:environment:identity:timestamp:statusCode:statusText:durationMs:byteCount:headers:contentType:bodyText:secrets:)``.
public struct ResponseSnapshot: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: UUID
    public var endpointKey: String
    public var label: String
    public var environment: String?
    public var identity: String?
    public var timestamp: Date
    public var statusCode: Int
    public var statusText: String
    public var durationMs: Double
    public var byteCount: Int
    public var headers: [HTTPHeader]
    public var contentType: String?
    public var bodyText: String?

    public init(
        id: UUID = UUID(),
        endpointKey: String,
        label: String,
        environment: String? = nil,
        identity: String? = nil,
        timestamp: Date = Date(),
        statusCode: Int,
        statusText: String = "",
        durationMs: Double,
        byteCount: Int,
        headers: [HTTPHeader] = [],
        contentType: String? = nil,
        bodyText: String? = nil
    ) {
        self.id = id
        self.endpointKey = endpointKey
        self.label = label
        self.environment = environment
        self.identity = identity
        self.timestamp = timestamp
        self.statusCode = statusCode
        self.statusText = statusText
        self.durationMs = durationMs
        self.byteCount = byteCount
        self.headers = headers
        self.contentType = contentType ?? headers.first(named: "content-type")
        self.bodyText = bodyText
    }

    /// Creates a snapshot after redacting sensitive headers, explicit secret values, and secret
    /// JSON string fields from the response body.
    public static func redacted(
        id: UUID = UUID(),
        endpointKey: String,
        label: String,
        environment: String? = nil,
        identity: String? = nil,
        timestamp: Date = Date(),
        statusCode: Int,
        statusText: String = "",
        durationMs: Double,
        byteCount: Int,
        headers: [HTTPHeader],
        contentType: String? = nil,
        bodyText: String?,
        secrets: [BugReportExport.SecretEntry] = []
    ) -> ResponseSnapshot {
        let sortedSecrets = normalizedSecrets(secrets)
        let redactedHeaders = headers.map { BugReportExport.redactHeader($0, secrets: sortedSecrets) }
        let redactedBody = bodyText.map { raw in
            scrubSecrets(redactSensitiveJSONFields(raw), secrets: sortedSecrets)
        }
        return ResponseSnapshot(
            id: id,
            endpointKey: endpointKey,
            label: label,
            environment: environment,
            identity: identity,
            timestamp: timestamp,
            statusCode: statusCode,
            statusText: statusText,
            durationMs: durationMs,
            byteCount: byteCount,
            headers: redactedHeaders,
            contentType: contentType ?? redactedHeaders.first(named: "content-type"),
            bodyText: redactedBody
        )
    }

    private static func normalizedSecrets(_ entries: [BugReportExport.SecretEntry]) -> [BugReportExport.SecretEntry] {
        var seen: Set<String> = []
        var filtered: [BugReportExport.SecretEntry] = []
        for entry in entries where !entry.value.isEmpty {
            if seen.insert(entry.value).inserted {
                filtered.append(entry)
            }
        }
        return filtered.sorted { $0.value.utf8.count > $1.value.utf8.count }
    }

    private static func scrubSecrets(_ text: String, secrets: [BugReportExport.SecretEntry]) -> String {
        guard !secrets.isEmpty, !text.isEmpty else { return text }
        var out = text
        for entry in secrets where out.contains(entry.value) {
            out = out.replacingOccurrences(of: entry.value, with: entry.replacement)
        }
        return out
    }

    /// Redacts well-known credential string values in JSON bodies without touching structural keys
    /// or non-secret fields like `token_type` or `token_count`.
    private static func redactSensitiveJSONFields(_ body: String) -> String {
        guard body.contains("\"") else { return body }
        let pattern = #"("(?:password|passwd|secret|client_?secret|access_?token|refresh_?token|id_?token|api_?key|private_?key|session_?token|auth_?token|bearer_?token)"\s*:\s*")((?:[^"\\]|\\.)*)(")"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return body
        }
        var result = body
        let ns = result as NSString
        let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
        for match in matches.reversed() {
            let value = ns.substring(with: match.range(at: 2))
            if value.isEmpty || BugReportExport.isOnlyTemplates(value) { continue }
            result = (result as NSString).replacingCharacters(
                in: match.range(at: 2),
                with: BugReportExport.redactedToken
            )
        }
        return result
    }
}

// MARK: - Diff Report Models

/// Status code comparison between baseline (left) and current (right) responses.
public struct StatusDiff: Codable, Equatable, Hashable, Sendable {
    public var leftStatus: Int
    public var rightStatus: Int

    public var changed: Bool { leftStatus != rightStatus }

    public init(leftStatus: Int, rightStatus: Int) {
        self.leftStatus = leftStatus
        self.rightStatus = rightStatus
    }
}

/// Latency delta between baseline (left) and current (right) responses.
public struct TimingDiff: Codable, Equatable, Hashable, Sendable {
    public var leftDurationMs: Double
    public var rightDurationMs: Double
    /// `rightDurationMs - leftDurationMs` (positive means slower, negative means faster).
    public var deltaMs: Double

    public var percentChange: Double? {
        guard leftDurationMs > 0 else { return nil }
        return (deltaMs / leftDurationMs) * 100.0
    }

    public init(leftDurationMs: Double, rightDurationMs: Double) {
        self.leftDurationMs = leftDurationMs
        self.rightDurationMs = rightDurationMs
        self.deltaMs = rightDurationMs - leftDurationMs
    }
}

/// Payload byte-size delta between baseline (left) and current (right) responses.
public struct SizeDiff: Codable, Equatable, Hashable, Sendable {
    public var leftByteCount: Int
    public var rightByteCount: Int
    /// `rightByteCount - leftByteCount`.
    public var deltaBytes: Int

    public init(leftByteCount: Int, rightByteCount: Int) {
        self.leftByteCount = leftByteCount
        self.rightByteCount = rightByteCount
        self.deltaBytes = rightByteCount - leftByteCount
    }
}

/// One header comparison row, matched case-insensitively by header name.
public struct HeaderDiff: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Equatable, Hashable, Sendable {
        case added
        case removed
        case changed
        case unchanged
    }

    public var id: String
    public var name: String
    public var kind: Kind
    public var leftValue: String?
    public var rightValue: String?

    public init(id: String? = nil, name: String, kind: Kind, leftValue: String?, rightValue: String?) {
        self.id = id ?? "\(name.lowercased())|\(kind.rawValue)|\(leftValue ?? "")|\(rightValue ?? "")"
        self.name = name
        self.kind = kind
        self.leftValue = leftValue
        self.rightValue = rightValue
    }
}

/// One semantic JSON difference located by JSONPath (for example `$.user.role` or `$.items[2].price`).
public enum JSONDiffChange: Codable, Equatable, Hashable, Sendable, Identifiable {
    case added(path: String, newValue: String)
    case removed(path: String, oldValue: String)
    case changed(path: String, oldValue: String, newValue: String)
    case typeChanged(path: String, oldType: String, newType: String, oldValue: String, newValue: String)

    public var path: String {
        switch self {
        case .added(let path, _),
             .removed(let path, _),
             .changed(let path, _, _),
             .typeChanged(let path, _, _, _, _):
            path
        }
    }

    public var oldValue: String? {
        switch self {
        case .added: nil
        case .removed(_, let oldValue): oldValue
        case .changed(_, let oldValue, _): oldValue
        case .typeChanged(_, _, _, let oldValue, _): oldValue
        }
    }

    public var newValue: String? {
        switch self {
        case .added(_, let newValue): newValue
        case .removed: nil
        case .changed(_, _, let newValue): newValue
        case .typeChanged(_, _, _, _, let newValue): newValue
        }
    }

    public var id: String {
        switch self {
        case .added(let path, let newValue): "+\(path)=\(newValue)"
        case .removed(let path, let oldValue): "-\(path)=\(oldValue)"
        case .changed(let path, let oldValue, let newValue): "~\(path):\(oldValue)->\(newValue)"
        case .typeChanged(let path, let oldType, let newType, _, _): "!\(path):\(oldType)->\(newType)"
        }
    }
}

/// One line in a unified line-by-line body diff.
public struct DiffLine: Codable, Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Codable, Equatable, Hashable, Sendable {
        case context
        case added
        case removed
    }

    public var id: String
    public var kind: Kind
    public var leftLineNumber: Int?
    public var rightLineNumber: Int?
    public var text: String

    public init(kind: Kind, leftLineNumber: Int?, rightLineNumber: Int?, text: String) {
        self.kind = kind
        self.leftLineNumber = leftLineNumber
        self.rightLineNumber = rightLineNumber
        self.text = text
        self.id = "\(kind.rawValue)|\(leftLineNumber ?? -1)|\(rightLineNumber ?? -1)|\(text.hashValue)"
    }
}

/// Complete comparison between two ``ResponseSnapshot`` values.
public struct ResponseDiffReport: Codable, Equatable, Sendable {
    public var left: ResponseSnapshot
    public var right: ResponseSnapshot
    public var status: StatusDiff
    public var timing: TimingDiff
    public var size: SizeDiff
    public var headers: [HeaderDiff]
    /// Semantic JSON differences when both bodies parse as valid JSON; `nil` otherwise.
    public var jsonChanges: [JSONDiffChange]?
    public var lines: [DiffLine]

    public init(
        left: ResponseSnapshot,
        right: ResponseSnapshot,
        status: StatusDiff,
        timing: TimingDiff,
        size: SizeDiff,
        headers: [HeaderDiff],
        jsonChanges: [JSONDiffChange]?,
        lines: [DiffLine]
    ) {
        self.left = left
        self.right = right
        self.status = status
        self.timing = timing
        self.size = size
        self.headers = headers
        self.jsonChanges = jsonChanges
        self.lines = lines
    }

    public var changedHeaders: [HeaderDiff] {
        headers.filter { $0.kind != .unchanged }
    }

    public var addedLineCount: Int {
        lines.reduce(0) { $0 + ($1.kind == .added ? 1 : 0) }
    }

    public var removedLineCount: Int {
        lines.reduce(0) { $0 + ($1.kind == .removed ? 1 : 0) }
    }

    public var hasBodyChanges: Bool {
        if let jsonChanges {
            return !jsonChanges.isEmpty
        }
        return addedLineCount > 0 || removedLineCount > 0
    }

    public var bodyChangeCount: Int {
        if let jsonChanges {
            return jsonChanges.count
        }
        return addedLineCount + removedLineCount
    }

    public var isIdentical: Bool {
        !status.changed && changedHeaders.isEmpty && !hasBodyChanges
    }

    /// Formats a crisp, paste-ready Markdown summary suitable for PR comments or AI coding agents.
    public func markdown(maxDiffLines: Int = 200) -> String {
        let endpointTitle = right.endpointKey.isEmpty ? left.endpointKey : right.endpointKey
        let heading = endpointTitle.isEmpty
            ? "### Response Diff"
            : "### Response Diff: \(endpointTitle)"

        var sections: [String] = []

        // Summary
        var summary: [String] = [heading, ""]
        summary.append("- **Baseline:** `\(left.label)`")
        summary.append("- **Current:** `\(right.label)`")
        if status.changed {
            summary.append("- **Status:** `\(status.leftStatus) -> \(status.rightStatus)`")
        } else {
            summary.append("- **Status:** `\(status.rightStatus)` (unchanged)")
        }
        summary.append("- **Latency:** `\(Self.formatDuration(timing.leftDurationMs)) -> \(Self.formatDuration(timing.rightDurationMs)) (\(Self.formatSignedDuration(timing.deltaMs)))`")
        summary.append("- **Size:** `\(Self.formatBytes(size.leftByteCount)) -> \(Self.formatBytes(size.rightByteCount)) (\(Self.formatSignedBytes(size.deltaBytes)))`")
        sections.append(summary.joined(separator: "\n"))

        if isIdentical {
            sections.append("_No differences in status, headers, or body._")
            return sections.joined(separator: "\n\n") + "\n"
        }

        // Header differences
        let headerChanges = changedHeaders
        if !headerChanges.isEmpty {
            var headerLines = ["#### Header Changes (\(headerChanges.count))"]
            for change in headerChanges {
                switch change.kind {
                case .added:
                    headerLines.append("- `+` `\(change.name)`: `\(change.rightValue ?? "")`")
                case .removed:
                    headerLines.append("- `-` `\(change.name)`: `\(change.leftValue ?? "")`")
                case .changed:
                    headerLines.append("- `~` `\(change.name)`: `\(change.leftValue ?? "")` -> `\(change.rightValue ?? "")`")
                case .unchanged:
                    break
                }
            }
            sections.append(headerLines.joined(separator: "\n"))
        }

        // Semantic JSON differences
        if let jsonChanges, !jsonChanges.isEmpty {
            var jsonLines = ["#### Semantic JSON Changes (\(jsonChanges.count))"]
            for change in jsonChanges {
                switch change {
                case .added(let path, let newValue):
                    jsonLines.append("- `+` `\(path)`: `\(newValue)`")
                case .removed(let path, let oldValue):
                    jsonLines.append("- `-` `\(path)`: `\(oldValue)`")
                case .changed(let path, let oldValue, let newValue):
                    jsonLines.append("- `~` `\(path)`: `\(oldValue)` -> `\(newValue)`")
                case .typeChanged(let path, let oldType, let newType, let oldValue, let newValue):
                    jsonLines.append("- `!` `\(path)` (`\(oldType)` -> `\(newType)`): `\(oldValue)` -> `\(newValue)`")
                }
            }
            sections.append(jsonLines.joined(separator: "\n"))
        }

        // Unified diff snippet
        let changedLinesOnly = lines.contains { $0.kind != .context }
        if changedLinesOnly {
            let hunked = Self.compactHunks(lines: lines, context: 2)
            let cap = max(1, maxDiffLines)
            let shown = hunked.prefix(cap)
            var bodyLines: [String] = []
            for entry in shown {
                switch entry {
                case .separator(let skipped):
                    bodyLines.append("@@ ... \(skipped) unchanged line\(skipped == 1 ? "" : "s") ... @@")
                case .line(let line):
                    let prefix = switch line.kind {
                    case .context: " "
                    case .added: "+"
                    case .removed: "-"
                    }
                    bodyLines.append(prefix + line.text)
                }
            }
            if hunked.count > cap {
                bodyLines.append("... (\(hunked.count - cap) more diff lines omitted)")
            }
            let diffText = bodyLines.joined(separator: "\n")
            var fence = "```"
            while diffText.contains(fence) { fence += "`" }
            sections.append("#### Body Diff (+\(addedLineCount) / -\(removedLineCount))\n\(fence)diff\n\(diffText)\n\(fence)")
        }

        return sections.joined(separator: "\n\n") + "\n"
    }

    // MARK: Compact Hunk Grouping

    public enum HunkRow: Equatable, Hashable, Sendable, Identifiable {
        case line(DiffLine)
        case separator(skippedCount: Int)

        public var id: String {
            switch self {
            case .line(let line): "L|\(line.id)"
            case .separator(let skipped): "S|\(skipped)"
            }
        }
    }

    /// Collapses runs of unchanged context lines outside `context` lines around any change.
    public static func compactHunks(lines: [DiffLine], context: Int = 2) -> [HunkRow] {
        guard !lines.isEmpty else { return [] }
        let changedIndices = lines.indices.filter { lines[$0].kind != .context }
        guard !changedIndices.isEmpty else { return [] }

        var keep = Array(repeating: false, count: lines.count)
        let radius = max(0, context)
        for idx in changedIndices {
            let lower = max(0, idx - radius)
            let upper = min(lines.count - 1, idx + radius)
            for i in lower...upper {
                keep[i] = true
            }
        }

        var rows: [HunkRow] = []
        var skipped = 0
        for idx in lines.indices {
            if keep[idx] {
                if skipped > 0 {
                    rows.append(.separator(skippedCount: skipped))
                    skipped = 0
                }
                rows.append(.line(lines[idx]))
            } else {
                skipped += 1
            }
        }
        if skipped > 0 {
            rows.append(.separator(skippedCount: skipped))
        }
        return rows
    }

    // MARK: Formatting helpers

    public static func formatDuration(_ ms: Double) -> String {
        let clamped = max(0, ms)
        if clamped > 0, clamped < 1 { return "<1 ms" }
        if clamped >= 1000 {
            return String(format: "%.2f s", clamped / 1000.0)
        }
        return "\(Int(clamped.rounded())) ms"
    }

    public static func formatSignedDuration(_ deltaMs: Double) -> String {
        let rounded = Int(deltaMs.rounded())
        if rounded == 0 { return "0 ms" }
        let sign = deltaMs > 0 ? "+" : "-"
        let magnitude = abs(deltaMs)
        if magnitude >= 1000 {
            return String(format: "%@%.2f s", sign, magnitude / 1000.0)
        }
        return "\(sign)\(Int(magnitude.rounded())) ms"
    }

    public static func formatBytes(_ bytes: Int) -> String {
        let value = max(0, bytes)
        if value < 1024 { return "\(value) B" }
        let kb = Double(value) / 1024.0
        if kb < 1024.0 {
            return String(format: "%.1f KB", kb)
        }
        return String(format: "%.2f MB", kb / 1024.0)
    }

    public static func formatSignedBytes(_ deltaBytes: Int) -> String {
        if deltaBytes == 0 { return "0 B" }
        let sign = deltaBytes > 0 ? "+" : "-"
        return "\(sign)\(formatBytes(abs(deltaBytes)))"
    }
}

// MARK: - Diff Engine

/// Cross-platform response diff engine producing status, timing, size, header, semantic JSON,
/// and line-by-line Myers/LCS diffs.
public enum ResponseDiffEngine {
    /// Maximum Myers edit distance before falling back to a fast linear prefix/suffix diff so
    /// huge unrelated payloads never stall the UI or exhaust memory.
    private static let maxMyersDistance = 1_200

    /// Compares `left` (baseline) against `right` (current).
    public static func diff(_ left: ResponseSnapshot, _ right: ResponseSnapshot) -> ResponseDiffReport {
        let status = StatusDiff(leftStatus: left.statusCode, rightStatus: right.statusCode)
        let timing = TimingDiff(leftDurationMs: left.durationMs, rightDurationMs: right.durationMs)
        let size = SizeDiff(leftByteCount: left.byteCount, rightByteCount: right.byteCount)
        let headerDiffs = diffHeaders(left.headers, right.headers)

        let leftNode = parseJSONIfPresent(left.bodyText)
        let rightNode = parseJSONIfPresent(right.bodyText)

        let jsonChanges: [JSONDiffChange]?
        let leftLines: [String]
        let rightLines: [String]

        if let leftNode, let rightNode {
            var changes: [JSONDiffChange] = []
            diffJSON(left: leftNode, right: rightNode, path: "$", into: &changes)
            jsonChanges = changes
            leftLines = splitLines(leftNode.jsonText(pretty: true))
            rightLines = splitLines(rightNode.jsonText(pretty: true))
        } else {
            jsonChanges = nil
            leftLines = splitLines(left.bodyText ?? "")
            rightLines = splitLines(right.bodyText ?? "")
        }

        let lines = diffLines(leftLines, rightLines)

        return ResponseDiffReport(
            left: left,
            right: right,
            status: status,
            timing: timing,
            size: size,
            headers: headerDiffs,
            jsonChanges: jsonChanges,
            lines: lines
        )
    }

    // MARK: Header Diff

    /// Case-insensitive header matching, sorted deterministically by lowercased header name.
    public static func diffHeaders(_ left: [HTTPHeader], _ right: [HTTPHeader]) -> [HeaderDiff] {
        var leftGroups: [String: (displayName: String, values: [String])] = [:]
        for header in left {
            let key = header.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            var entry = leftGroups[key] ?? (header.name, [])
            entry.values.append(header.value)
            leftGroups[key] = entry
        }

        var rightGroups: [String: (displayName: String, values: [String])] = [:]
        for header in right {
            let key = header.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            var entry = rightGroups[key] ?? (header.name, [])
            entry.values.append(header.value)
            rightGroups[key] = entry
        }

        let allKeys = Set(leftGroups.keys).union(rightGroups.keys).sorted()
        var result: [HeaderDiff] = []

        for key in allKeys {
            let leftGroup = leftGroups[key]
            let rightGroup = rightGroups[key]
            let displayName = rightGroup?.displayName ?? leftGroup?.displayName ?? key
            let leftValues = leftGroup?.values ?? []
            let rightValues = rightGroup?.values ?? []
            let maxCount = max(leftValues.count, rightValues.count)

            for idx in 0..<maxCount {
                let lVal = idx < leftValues.count ? leftValues[idx] : nil
                let rVal = idx < rightValues.count ? rightValues[idx] : nil
                let rowID = "\(key)#\(idx)"
                switch (lVal, rVal) {
                case (nil, let r?):
                    result.append(HeaderDiff(id: rowID, name: displayName, kind: .added, leftValue: nil, rightValue: r))
                case (let l?, nil):
                    result.append(HeaderDiff(id: rowID, name: displayName, kind: .removed, leftValue: l, rightValue: nil))
                case (let l?, let r?):
                    let kind: HeaderDiff.Kind = (l == r) ? .unchanged : .changed
                    result.append(HeaderDiff(id: rowID, name: displayName, kind: kind, leftValue: l, rightValue: r))
                case (nil, nil):
                    break
                }
            }
        }

        return result
    }

    // MARK: Semantic JSON Diff

    /// Compares two JSON documents recursively by JSONPath.
    public static func diffJSON(_ left: JSONNode, _ right: JSONNode) -> [JSONDiffChange] {
        var changes: [JSONDiffChange] = []
        diffJSON(left: left, right: right, path: "$", into: &changes)
        return changes
    }

    private static func parseJSONIfPresent(_ bodyText: String?) -> JSONNode? {
        guard let bodyText else { return nil }
        let trimmed = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try? JSONNode.parseJSON(trimmed)
    }

    private static func diffJSON(left: JSONNode, right: JSONNode, path: String, into out: inout [JSONDiffChange]) {
        if left == right { return }

        let leftType = canonicalTypeName(left)
        let rightType = canonicalTypeName(right)
        if leftType != rightType {
            out.append(.typeChanged(
                path: path,
                oldType: leftType,
                newType: rightType,
                oldValue: left.jsonText(pretty: false),
                newValue: right.jsonText(pretty: false)
            ))
            return
        }

        switch (left, right) {
        case (.object(let leftObj), .object(let rightObj)):
            var orderedKeys = leftObj.keys
            let leftKeySet = Set(leftObj.keys)
            for key in rightObj.keys where !leftKeySet.contains(key) {
                orderedKeys.append(key)
            }
            for key in orderedKeys {
                let childPath = appendProperty(key, to: path)
                switch (leftObj[key], rightObj[key]) {
                case (let lVal?, let rVal?):
                    diffJSON(left: lVal, right: rVal, path: childPath, into: &out)
                case (nil, let rVal?):
                    out.append(.added(path: childPath, newValue: rVal.jsonText(pretty: false)))
                case (let lVal?, nil):
                    out.append(.removed(path: childPath, oldValue: lVal.jsonText(pretty: false)))
                case (nil, nil):
                    break
                }
            }

        case (.array(let leftItems), .array(let rightItems)):
            let maxCount = max(leftItems.count, rightItems.count)
            for index in 0..<maxCount {
                let itemPath = "\(path)[\(index)]"
                if index < leftItems.count && index < rightItems.count {
                    diffJSON(left: leftItems[index], right: rightItems[index], path: itemPath, into: &out)
                } else if index >= leftItems.count {
                    out.append(.added(path: itemPath, newValue: rightItems[index].jsonText(pretty: false)))
                } else {
                    out.append(.removed(path: itemPath, oldValue: leftItems[index].jsonText(pretty: false)))
                }
            }

        default:
            out.append(.changed(
                path: path,
                oldValue: left.jsonText(pretty: false),
                newValue: right.jsonText(pretty: false)
            ))
        }
    }

    private static func canonicalTypeName(_ node: JSONNode) -> String {
        switch node {
        case .null: "null"
        case .bool: "boolean"
        case .int, .double: "number"
        case .string: "string"
        case .array: "array"
        case .object: "object"
        }
    }

    private static func appendProperty(_ key: String, to path: String) -> String {
        if isSimpleIdentifier(key) {
            return "\(path).\(key)"
        }
        let escaped = key
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        return "\(path)['\(escaped)']"
    }

    private static func isSimpleIdentifier(_ key: String) -> Bool {
        guard let first = key.unicodeScalars.first else { return false }
        let isFirstValid = (first >= "a" && first <= "z")
            || (first >= "A" && first <= "Z")
            || first == "_"
        guard isFirstValid else { return false }
        return key.unicodeScalars.dropFirst().allSatisfy { scalar in
            (scalar >= "a" && scalar <= "z")
                || (scalar >= "A" && scalar <= "Z")
                || (scalar >= "0" && scalar <= "9")
                || scalar == "_"
        }
    }

    // MARK: Line-by-line Myers Diff

    /// Computes a minimal line-by-line diff using Myers' O(ND) algorithm with common prefix/suffix
    /// trimming and a safe linear fallback for very large unrelated payloads.
    public static func diffLines(_ left: [String], _ right: [String]) -> [DiffLine] {
        if left.isEmpty && right.isEmpty { return [] }
        if left == right {
            return left.enumerated().map { idx, text in
                DiffLine(kind: .context, leftLineNumber: idx + 1, rightLineNumber: idx + 1, text: text)
            }
        }

        // Trim identical prefix and suffix to shrink the Myers grid dramatically.
        var prefixCount = 0
        let minCount = min(left.count, right.count)
        while prefixCount < minCount && left[prefixCount] == right[prefixCount] {
            prefixCount += 1
        }

        var suffixCount = 0
        while suffixCount < (minCount - prefixCount)
            && left[left.count - 1 - suffixCount] == right[right.count - 1 - suffixCount]
        {
            suffixCount += 1
        }

        var output: [DiffLine] = []
        output.reserveCapacity(max(left.count, right.count))

        for i in 0..<prefixCount {
            output.append(DiffLine(kind: .context, leftLineNumber: i + 1, rightLineNumber: i + 1, text: left[i]))
        }

        let leftMid = Array(left[prefixCount..<(left.count - suffixCount)])
        let rightMid = Array(right[prefixCount..<(right.count - suffixCount)])

        if !leftMid.isEmpty || !rightMid.isEmpty {
            let middle = myersDiff(
                left: leftMid,
                right: rightMid,
                leftOffset: prefixCount,
                rightOffset: prefixCount
            )
            output.append(contentsOf: middle)
        }

        let leftSuffixStart = left.count - suffixCount
        let rightSuffixStart = right.count - suffixCount
        for i in 0..<suffixCount {
            output.append(DiffLine(
                kind: .context,
                leftLineNumber: leftSuffixStart + i + 1,
                rightLineNumber: rightSuffixStart + i + 1,
                text: left[leftSuffixStart + i]
            ))
        }

        return output
    }

    private static func myersDiff(
        left: [String],
        right: [String],
        leftOffset: Int,
        rightOffset: Int
    ) -> [DiffLine] {
        let n = left.count
        let m = right.count

        if n == 0 {
            return right.enumerated().map { idx, line in
                DiffLine(kind: .added, leftLineNumber: nil, rightLineNumber: rightOffset + idx + 1, text: line)
            }
        }
        if m == 0 {
            return left.enumerated().map { idx, line in
                DiffLine(kind: .removed, leftLineNumber: leftOffset + idx + 1, rightLineNumber: nil, text: line)
            }
        }

        let maxD = min(n + m, maxMyersDistance)
        let offset = maxD
        var v = Array(repeating: 0, count: 2 * maxD + 1)
        var trace: [[Int]] = []
        trace.reserveCapacity(min(maxD + 1, 128))

        var solvedD: Int?
        outer: for d in 0...maxD {
            trace.append(v)
            var k = -d
            while k <= d {
                let goDown: Bool
                if k == -d {
                    goDown = true
                } else if k == d {
                    goDown = false
                } else {
                    goDown = v[offset + k - 1] < v[offset + k + 1]
                }

                var x = goDown ? v[offset + k + 1] : v[offset + k - 1] + 1
                var y = x - k

                while x < n && y < m && left[x] == right[y] {
                    x += 1
                    y += 1
                }

                v[offset + k] = x
                if x >= n && y >= m {
                    solvedD = d
                    break outer
                }
                k += 2
            }
        }

        guard let finalD = solvedD else {
            // Exceeded Myers distance budget: emit removals followed by additions cleanly.
            var fallback: [DiffLine] = []
            fallback.reserveCapacity(n + m)
            for (idx, line) in left.enumerated() {
                fallback.append(DiffLine(kind: .removed, leftLineNumber: leftOffset + idx + 1, rightLineNumber: nil, text: line))
            }
            for (idx, line) in right.enumerated() {
                fallback.append(DiffLine(kind: .added, leftLineNumber: nil, rightLineNumber: rightOffset + idx + 1, text: line))
            }
            return fallback
        }

        // Backtrack through Myers trace to reconstruct the shortest edit script.
        var reversed: [DiffLine] = []
        reversed.reserveCapacity(n + m)
        var x = n
        var y = m

        for d in stride(from: finalD, through: 1, by: -1) {
            let prevV = trace[d]
            let k = x - y
            let goDown: Bool
            if k == -d {
                goDown = true
            } else if k == d {
                goDown = false
            } else {
                goDown = prevV[offset + k - 1] < prevV[offset + k + 1]
            }
            let prevK = goDown ? (k + 1) : (k - 1)
            let prevX = prevV[offset + prevK]
            let prevY = prevX - prevK

            while x > prevX && y > prevY {
                x -= 1
                y -= 1
                reversed.append(DiffLine(
                    kind: .context,
                    leftLineNumber: leftOffset + x + 1,
                    rightLineNumber: rightOffset + y + 1,
                    text: left[x]
                ))
            }

            if x == prevX {
                y -= 1
                reversed.append(DiffLine(
                    kind: .added,
                    leftLineNumber: nil,
                    rightLineNumber: rightOffset + y + 1,
                    text: right[y]
                ))
            } else {
                x -= 1
                reversed.append(DiffLine(
                    kind: .removed,
                    leftLineNumber: leftOffset + x + 1,
                    rightLineNumber: nil,
                    text: left[x]
                ))
            }
        }

        while x > 0 && y > 0 {
            x -= 1
            y -= 1
            reversed.append(DiffLine(
                kind: .context,
                leftLineNumber: leftOffset + x + 1,
                rightLineNumber: rightOffset + y + 1,
                text: left[x]
            ))
        }

        reversed.reverse()
        return reversed
    }

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n")
        var lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.last == "" && normalized.hasSuffix("\n") {
            lines.removeLast()
        }
        return lines
    }
}
