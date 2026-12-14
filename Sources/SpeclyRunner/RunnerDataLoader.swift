import Foundation
import SpeclyCore

/// Errors produced when loading CSV or JSON data-driven iteration files.
public enum RunnerDataError: Error, LocalizedError, Equatable, Sendable {
    case unreadableFile(String)
    case unsupportedFormat(String)
    case invalidJSON(String)
    case invalidCSV(String)
    case emptyData(String)

    public var errorDescription: String? {
        switch self {
        case .unreadableFile(let msg): msg
        case .unsupportedFormat(let msg): msg
        case .invalidJSON(let msg): msg
        case .invalidCSV(let msg): msg
        case .emptyData(let msg): msg
        }
    }
}

/// Parses CSV or JSON array data files into per-iteration variable dictionaries (`[[String: String]]`).
public enum RunnerDataLoader: Sendable {
    public enum Format: String, Codable, Equatable, Sendable {
        case csv
        case json
    }

    /// Loads data rows from a local `.csv` or `.json` file.
    public static func load(from url: URL) throws -> [[String: String]] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw RunnerDataError.unreadableFile("Could not read data file '\(url.path)': \(error.localizedDescription)")
        }
        let ext = url.pathExtension.lowercased()
        let format: Format
        if ext == "json" {
            format = .json
        } else if ext == "csv" {
            format = .csv
        } else {
            let trimmed = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("[") {
                format = .json
            } else {
                format = .csv
            }
        }
        return try parse(data: data, format: format)
    }

    /// Parses raw UTF-8 `Data` in CSV or JSON format into per-iteration variable rows.
    public static func parse(data: Data, format: Format) throws -> [[String: String]] {
        switch format {
        case .json:
            return try parseJSON(data)
        case .csv:
            guard let text = String(data: data, encoding: .utf8) else {
                throw RunnerDataError.invalidCSV("CSV data file is not valid UTF-8.")
            }
            return try parseCSV(text)
        }
    }

    /// Parses a JSON array of objects (e.g. `[{"userId": 1, "name": "Ada"}]`).
    public static func parseJSON(_ data: Data) throws -> [[String: String]] {
        let root: JSONNode
        do {
            root = try JSONNode.parseJSON(data)
        } catch {
            throw RunnerDataError.invalidJSON("Failed to parse JSON data file: \(error.localizedDescription)")
        }
        guard case .array(let elements) = root else {
            throw RunnerDataError.invalidJSON("JSON data file must be a top-level array of objects.")
        }
        guard !elements.isEmpty else {
            throw RunnerDataError.emptyData("JSON data file contains an empty array.")
        }

        var rows: [[String: String]] = []
        rows.reserveCapacity(elements.count)

        for (index, element) in elements.enumerated() {
            guard case .object(let obj) = element else {
                throw RunnerDataError.invalidJSON("JSON data row \(index + 1) must be an object.")
            }
            var row: [String: String] = [:]
            for (key, value) in obj.members {
                row[key] = stringifyJSONValue(value)
            }
            rows.append(row)
        }
        return rows
    }

    /// Parses RFC 4180 CSV text with a header row into per-iteration variable rows.
    public static func parseCSV(_ rawText: String) throws -> [[String: String]] {
        // Strip UTF-8 BOM if present.
        var text = rawText
        if text.hasPrefix("\u{FEFF}") {
            text.removeFirst()
        }
        let records = try parseCSVRecords(text)
        guard let headerRow = records.first, !headerRow.isEmpty else {
            throw RunnerDataError.emptyData("CSV data file is empty.")
        }
        let headers = headerRow.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard headers.contains(where: { !$0.isEmpty }) else {
            throw RunnerDataError.invalidCSV("CSV header row contains no column names.")
        }

        var rows: [[String: String]] = []
        for record in records.dropFirst() {
            // Skip completely blank lines.
            if record.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                continue
            }
            var row: [String: String] = [:]
            for (colIndex, header) in headers.enumerated() where !header.isEmpty {
                let value = colIndex < record.count ? record[colIndex] : ""
                row[header] = value
            }
            rows.append(row)
        }

        guard !rows.isEmpty else {
            throw RunnerDataError.emptyData("CSV data file has headers but no data rows.")
        }
        return rows
    }

    private static func parseCSVRecords(_ text: String) throws -> [[String]] {
        var records: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        var index = text.startIndex

        while index < text.endIndex {
            let ch = text[index]
            if inQuotes {
                if ch == "\"" {
                    let next = text.index(after: index)
                    if next < text.endIndex && text[next] == "\"" {
                        currentField.append("\"")
                        index = text.index(after: next)
                        continue
                    } else {
                        inQuotes = false
                        index = next
                        continue
                    }
                } else {
                    currentField.append(ch)
                    index = text.index(after: index)
                    continue
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                    index = text.index(after: index)
                    continue
                } else if ch == "," {
                    currentRow.append(currentField)
                    currentField = ""
                    index = text.index(after: index)
                    continue
                } else if ch == "\r" || ch == "\n" {
                    currentRow.append(currentField)
                    currentField = ""
                    records.append(currentRow)
                    currentRow = []
                    let next = text.index(after: index)
                    if ch == "\r" && next < text.endIndex && text[next] == "\n" {
                        index = text.index(after: next)
                    } else {
                        index = next
                    }
                    continue
                } else {
                    currentField.append(ch)
                    index = text.index(after: index)
                    continue
                }
            }
        }

        if inQuotes {
            throw RunnerDataError.invalidCSV("Unterminated quoted field in CSV data.")
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            records.append(currentRow)
        }
        return records
    }

    private static func stringifyJSONValue(_ node: JSONNode) -> String {
        switch node {
        case .string(let s): return s
        case .int(let i): return String(i)
        case .double(let d):
            if d.isFinite, d.rounded() == d, abs(d) < Double(Int64.max) {
                return String(Int64(d))
            }
            return String(d)
        case .bool(let b): return b ? "true" : "false"
        case .null: return ""
        case .array, .object:
            return node.jsonText(pretty: false)
        }
    }
}
