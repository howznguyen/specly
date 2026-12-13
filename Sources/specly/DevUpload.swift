import Foundation
import Crypto

/// Reads an upload body as it arrives, without keeping it: a `multipart/form-data` body is split into parts (name,
/// filename, content type, size and SHA-256 of each), any other body is measured and hashed whole.
struct DevUploadSink {
    struct Part {
        var name: String?
        var filename: String?
        var contentType: String?
        var size = 0
        var hasher = SHA256()
        var sha256 = ""
    }

    let contentType: String?
    private(set) var size = 0
    private var whole = SHA256()
    private(set) var parts: [Part] = []
    private(set) var malformed: String?

    // Multipart parsing.
    private let boundary: [UInt8]?
    private var buffer: [UInt8] = []
    private enum Phase { case preamble, headers, body, done }
    private var phase = Phase.preamble
    private var current: Part?

    init(contentType: String?) {
        self.contentType = contentType
        self.boundary = Self.boundary(in: contentType).map { Array("--\($0)".utf8) }
    }

    var isMultipart: Bool { boundary != nil }

    static func boundary(in contentType: String?) -> String? {
        guard let ct = contentType, ct.lowercased().hasPrefix("multipart/form-data") else { return nil }
        for param in ct.split(separator: ";").dropFirst() {
            let kv = param.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2, kv[0].lowercased() == "boundary" {
                let v = kv[1]
                return v.hasPrefix("\"") && v.hasSuffix("\"") && v.count >= 2 ? String(v.dropFirst().dropLast()) : v
            }
        }
        return nil
    }

    mutating func add(_ bytes: [UInt8]) {
        size += bytes.count
        whole.update(data: bytes)
        guard boundary != nil, malformed == nil, phase != .done else { return }
        buffer += bytes
        parse()
    }

    /// The JSON the endpoint answers with.
    mutating func finish() -> [String: Any] {
        var out: [String: Any] = ["contentType": contentType ?? NSNull(), "size": size,
                                  "sha256": Self.hex(whole.finalize())]
        if boundary != nil {
            if malformed == nil && phase != .done { malformed = "the body ends before the closing boundary" }
            out["parts"] = parts.map { p -> [String: Any] in
                var d: [String: Any] = ["name": p.name ?? NSNull(), "size": p.size, "sha256": p.sha256]
                if let f = p.filename { d["filename"] = f }
                if let c = p.contentType { d["contentType"] = c }
                return d
            }
            if let m = malformed { out["error"] = m }
        }
        return out
    }

    private mutating func parse() {
        guard let boundary else { return }
        while true {
            switch phase {
            case .preamble:
                // The body starts with the first boundary line (a preamble before it is skipped).
                guard let r = find(boundary + [13, 10], in: buffer) else {
                    if buffer.count > boundary.count + 2 { buffer.removeFirst(buffer.count - boundary.count - 2) }
                    return
                }
                buffer.removeFirst(r + boundary.count + 2)
                phase = .headers
            case .headers:
                guard let r = find([13, 10, 13, 10], in: buffer) else {
                    if buffer.count > 64 << 10 { malformed = "part headers longer than 64 KiB" }
                    return
                }
                current = Self.part(headers: String(decoding: buffer[0..<r], as: UTF8.self))
                buffer.removeFirst(r + 4)
                phase = .body
            case .body:
                let delimiter: [UInt8] = [13, 10] + boundary
                if let r = find(delimiter, in: buffer) {
                    feed(buffer[0..<r])
                    // After the delimiter: "--" ends the body, CRLF starts the next part.
                    guard buffer.count >= r + delimiter.count + 2 else {
                        // Keep the delimiter until the two bytes after it arrive.
                        buffer.removeFirst(r)
                        return
                    }
                    let after = Array(buffer[(r + delimiter.count)..<(r + delimiter.count + 2)])
                    closePart()
                    buffer.removeFirst(r + delimiter.count + 2)
                    if after == [45, 45] { phase = .done; buffer.removeAll(); return }
                    guard after == [13, 10] else { malformed = "bad bytes after a boundary"; return }
                    phase = .headers
                } else {
                    // Everything except a possible partial delimiter at the end is part content.
                    let keep = min(buffer.count, delimiter.count - 1)
                    feed(buffer[0..<(buffer.count - keep)])
                    buffer.removeFirst(buffer.count - keep)
                    return
                }
            case .done:
                return
            }
        }
    }

    private mutating func feed(_ bytes: ArraySlice<UInt8>) {
        guard !bytes.isEmpty else { return }
        current?.size += bytes.count
        current?.hasher.update(data: Array(bytes))
    }

    private mutating func closePart() {
        guard var p = current else { return }
        p.sha256 = Self.hex(p.hasher.finalize())
        parts.append(p)
        current = nil
    }

    private static func part(headers: String) -> Part {
        var p = Part()
        for line in headers.components(separatedBy: "\r\n") {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "content-type" { p.contentType = value }
            if name == "content-disposition" {
                p.name = param("name", in: value)
                p.filename = param("filename", in: value)
            }
        }
        return p
    }

    /// A quoted parameter of a Content-Disposition value, as sent (escapes such as `%22` are kept).
    private static func param(_ key: String, in value: String) -> String? {
        for piece in value.split(separator: ";").dropFirst() {
            let kv = piece.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard kv.count == 2, kv[0].lowercased() == key else { continue }
            let v = kv[1]
            return v.hasPrefix("\"") && v.hasSuffix("\"") && v.count >= 2 ? String(v.dropFirst().dropLast()) : v
        }
        return nil
    }

    private func find(_ needle: [UInt8], in hay: [UInt8]) -> Int? {
        guard needle.count <= hay.count, let first = needle.first else { return nil }
        var i = 0
        let last = hay.count - needle.count
        while i <= last {
            if hay[i] == first && hay[i..<(i + needle.count)].elementsEqual(needle) { return i }
            i += 1
        }
        return nil
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
