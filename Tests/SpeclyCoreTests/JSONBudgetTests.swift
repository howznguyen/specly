import Foundation
import Testing
@testable import SpeclyCore

/// A generated 5 MB response body: format, minify, parse and query (`$..id`) each stay within a budget.
///
/// Budgets are for a debug build (`swift test`), with about 3x headroom over the slowest run measured on
/// 2026-11-28 (5.2 MB, 69,930 ids):
/// - macOS (Apple M-series, debug): format 1.35 s, minify 0.48 s, parse 0.46 s, query 0.93 s.
/// - Linux (x86_64, swift:6.4-bookworm, debug): format 0.69 s, minify 0.25 s, parse 0.35 s, query 0.53 s.
/// A budget breaks only on a real slowdown, not on noise.
@Test func jsonFiveMegabyteBudget() throws {
    let text = generatedBody(targetBytes: 5 * 1024 * 1024)
    #expect(text.utf8.count >= 5 * 1024 * 1024)

    let (formatted, formatTime) = measure { JSONText.format(text) }
    let (minified, minifyTime) = measure { JSONText.minify(formatted) }
    let (node, parseTime) = measure { try? JSONNode.parseJSON(text) }
    let query = try JSONQuery("$..id")
    let (ids, queryTime) = measure { node.map { query.matches(in: $0) } ?? [] }
    print("[json budget] \(text.utf8.count) bytes: format \(formatTime) s, minify \(minifyTime) s, parse \(parseTime) s, query \(queryTime) s, \(ids.count) ids")

    #expect(minified == text, "minify gives the generated (minified) text back")
    #expect(ids.count == 2 * itemCount(text))
    #expect(formatTime < Budget.format)
    #expect(minifyTime < Budget.minify)
    #expect(parseTime < Budget.parse)
    #expect(queryTime < Budget.query)
}

/// Seconds.
private enum Budget {
    static let format = 4.0
    static let minify = 4.0
    static let parse = 3.0
    static let query = 4.0
}

private func measure<T>(_ body: () throws -> T) rethrows -> (T, Double) {
    let start = DispatchTime.now().uptimeNanoseconds
    let value = try body()
    return (value, Double(DispatchTime.now().uptimeNanoseconds - start) / 1e9)
}

/// Items like a list endpoint returns: ids, text, numbers as written (`1.50`), nested objects and arrays.
private func generatedBody(targetBytes: Int) -> String {
    var out = "{\"total\":0,\"items\":["
    var index = 0
    while out.utf8.count < targetBytes {
        if index > 0 { out += "," }
        out += "{\"id\":\(index),\"name\":\"Item \(index) é\",\"price\":\(index % 100).50,\"tags\":[\"a\",\"b\",\"c\"],"
        out += "\"owner\":{\"id\":\(100_000 + index),\"email\":\"user\(index)@example.com\",\"active\":true},\"note\":null}"
        index += 1
    }
    out += "]}"
    return out
}

private func itemCount(_ text: String) -> Int {
    text.components(separatedBy: "\"name\":").count - 1
}
