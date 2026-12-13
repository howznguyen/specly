import Foundation
import SpeclyOpenAPI

/// Pretty-prints a `JSONNode` (key order kept) and records which line each JSON pointer starts
/// on, so validator findings (`/0/category/id`) can be highlighted in the viewer.
///
/// Missing required properties get a ghost line inside their parent object:
/// `// "avatar" missing (required by spec)`. The viewer colours `//` lines as comments; copy
/// strips them (owner, 2026-11-27), see `JSONDocument.strippingGhostLines`.
struct PrettyJSON: Sendable {
    let text: String
    /// Zero-based line of each pointer (`""` is the root). Ghost lines are recorded under the
    /// pointer of the missing property.
    let lineOfPointer: [String: Int]
    /// Lines that are ghost lines.
    let ghostLines: Set<Int>

    /// - Parameter missing: parent pointer → names of required properties absent there.
    init(_ node: JSONNode, missing: [String: [String]] = [:], indent: Int = 2) {
        var writer = Writer(missing: missing, unit: String(repeating: " ", count: indent))
        writer.write(node, pointer: "", depth: 0, prefix: "", comma: false)
        self.text = writer.lines.joined(separator: "\n") + "\n"
        self.lineOfPointer = writer.lineOfPointer
        self.ghostLines = writer.ghostLines
    }

    /// The line for a pointer, or for its nearest ancestor that has one.
    func line(for pointer: String) -> Int? {
        var current = pointer
        while true {
            if let line = lineOfPointer[current] { return line }
            guard let slash = current.lastIndex(of: "/") else { return lineOfPointer[""] }
            current = String(current[..<slash])
        }
    }

    /// Compact single-line JSON, for query values and examples.
    static func compact(_ node: JSONNode) -> String {
        node.jsonText()
    }

    static func quote(_ string: String) -> String {
        JSONNode.string(string).jsonText()
    }

    private struct Writer {
        let missing: [String: [String]]
        let unit: String
        var lines: [String] = []
        var lineOfPointer: [String: Int] = [:]
        var ghostLines: Set<Int> = []

        mutating func write(_ node: JSONNode, pointer: String, depth: Int, prefix: String, comma: Bool) {
            let pad = String(repeating: unit, count: depth)
            let tail = comma ? "," : ""
            lineOfPointer[pointer] = lines.count
            switch node {
            case let .object(object):
                let ghosts = missing[pointer] ?? []
                if object.isEmpty && ghosts.isEmpty {
                    lines.append(pad + prefix + "{}" + tail)
                    return
                }
                lines.append(pad + prefix + "{")
                let members = object.members
                for (index, member) in members.enumerated() {
                    write(member.value, pointer: pointer + "/" + Pointer.escape(member.key), depth: depth + 1,
                          prefix: PrettyJSON.quote(member.key) + ": ", comma: index < members.count - 1)
                }
                for key in ghosts {
                    lineOfPointer[pointer + "/" + Pointer.escape(key)] = lines.count
                    ghostLines.insert(lines.count)
                    lines.append(pad + unit + "// \(PrettyJSON.quote(key)) " + String(localized: "missing (required by spec)"))
                }
                lines.append(pad + "}" + tail)
            case let .array(items):
                if items.isEmpty {
                    lines.append(pad + prefix + "[]" + tail)
                    return
                }
                lines.append(pad + prefix + "[")
                for (index, item) in items.enumerated() {
                    write(item, pointer: pointer + "/\(index)", depth: depth + 1, prefix: "", comma: index < items.count - 1)
                }
                lines.append(pad + "]" + tail)
            default:
                lines.append(pad + prefix + PrettyJSON.compact(node) + tail)
            }
        }
    }
}
