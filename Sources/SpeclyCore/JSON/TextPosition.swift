import Foundation

/// A place in UTF-8 text: 1-based line, 1-based column in characters, 0-based UTF-8 byte offset.
/// Lines end at `\n` (a `\r\n` pair counts as one line end).
package struct TextPosition: Equatable, Sendable {
    package var line: Int
    package var column: Int
    package var offset: Int

    /// The position of a byte offset.
    package init(bytes: [UInt8], offset: Int) {
        let end = min(max(offset, 0), bytes.count)
        var line = 1
        var lineStart = 0
        for i in 0..<end where bytes[i] == UInt8(ascii: "\n") {
            line += 1
            lineStart = i + 1
        }
        var prefix = bytes[lineStart..<end]
        if lineStart == 0, prefix.starts(with: [0xEF, 0xBB, 0xBF]) { prefix = prefix.dropFirst(3) }
        // A cut in the middle of a character still counts that character as started.
        let text = String(decoding: prefix, as: UTF8.self)
        self.line = line
        self.column = text.count + 1
        self.offset = end
    }

    /// The position of a 1-based line and a 1-based column counted in Unicode scalars (as libYAML reports them).
    package init?(text: String, line: Int, scalarColumn: Int) {
        guard line >= 1, scalarColumn >= 1 else { return nil }
        var offset = 0
        var current = 1
        var rest = Substring(text)
        while current < line {
            guard let newline = rest.firstIndex(of: "\n") else { return nil }
            offset += rest[...newline].utf8.count
            rest = rest[rest.index(after: newline)...]
            current += 1
        }
        let lineText = rest.prefix { $0 != "\n" }
        let scalars = lineText.unicodeScalars.prefix(scalarColumn - 1)
        let prefix = String(String.UnicodeScalarView(scalars))
        self.line = line
        self.column = prefix.count + 1
        self.offset = offset + prefix.utf8.count
    }
}
