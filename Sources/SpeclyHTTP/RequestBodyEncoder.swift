import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import SpeclyCore

/// A request body ready to send: bytes held in memory and files read from disk while sending, with the exact
/// length known up front (it is the `Content-Length`).
public struct BodyPlan: Equatable, Sendable {
    public enum Segment: Equatable, Sendable {
        case bytes(Data)
        /// The whole file at `url`; `path` is the path as written in the request, `size` its length when planned.
        case file(url: URL, path: String, size: Int64)
    }

    public var segments: [Segment]
    /// The content type to send when the request sets none; nil for no body.
    public var contentType: String?
    /// Total body length in bytes.
    public var length: Int64

    /// No segment reads a file.
    public var isInMemory: Bool {
        segments.allSatisfy { if case .bytes = $0 { true } else { false } }
    }

    init(segments: [Segment], contentType: String?) {
        var merged: [Segment] = []
        for s in segments {
            if case .bytes(let d) = s, d.isEmpty { continue }
            if case .bytes(let d) = s, case .bytes(let prev)? = merged.last {
                merged[merged.count - 1] = .bytes(prev + d)
            } else {
                merged.append(s)
            }
        }
        self.segments = merged
        self.contentType = contentType
        self.length = merged.reduce(0) { total, s in
            switch s {
            case .bytes(let d): total + Int64(d.count)
            case .file(_, _, let size): total + size
            }
        }
    }

    /// The whole body in memory (files are read now). For small bodies and tests.
    public func readAll() throws -> Data {
        let reader = BodyReader(self, chunkSize: 1 << 20)
        var out = Data()
        while let chunk = try reader.next() { out.append(chunk) }
        return out
    }
}

/// Reads a ``BodyPlan`` front to back in chunks, opening each file when it is reached. Not thread-safe: one
/// reader serves one send, used by one task at a time.
///
/// Files are read with POSIX `read` into Swift-owned buffers: `FileHandle` returns autoreleased buffers on Darwin,
/// which pile up on threads without an autorelease pool (NIO's blocking pool) for the length of an upload.
final class BodyReader: @unchecked Sendable {
    private let plan: BodyPlan
    private let chunkSize: Int
    private var index = 0
    private var offset: Int64 = 0
    private var fd: Int32 = -1

    init(_ plan: BodyPlan, chunkSize: Int = 64 << 10) {
        self.plan = plan
        self.chunkSize = chunkSize
    }

    deinit { closeFile() }

    /// The next chunk, or nil at the end. Throws `bodyFileUnreadable` or `bodyFileChanged` (the file shrank).
    func next() throws -> Data? {
        while index < plan.segments.count {
            switch plan.segments[index] {
            case .bytes(let d):
                let start = Int(offset)
                guard start < d.count else { advance(); continue }
                let end = min(d.count, start + chunkSize)
                offset = Int64(end)
                return d.subdata(in: (d.startIndex + start)..<(d.startIndex + end))
            case .file(let url, let path, let size):
                guard offset < size else { advance(); continue }
                if fd < 0 {
                    fd = open(url.path, O_RDONLY)
                    if fd < 0 {
                        throw TransportError(.bodyFileUnreadable, "cannot open '\(path)': \(Self.errnoText())", path: path)
                    }
                }
                let want = Int(min(Int64(chunkSize), size - offset))
                var data = Data(count: want)
                let fd = self.fd
                let got = data.withUnsafeMutableBytes { raw -> Int in
                    guard let base = raw.baseAddress else { return 0 }
                    var total = 0
                    while total < want {
                        let n = read(fd, base + total, want - total)
                        if n < 0 && errno == EINTR { continue }
                        if n <= 0 { return n < 0 ? -1 : total }
                        total += n
                    }
                    return total
                }
                if got < 0 {
                    throw TransportError(.bodyFileUnreadable, "cannot read '\(path)': \(Self.errnoText())", path: path)
                }
                if got < want {
                    throw TransportError(.bodyFileChanged,
                                         "'\(path)' got shorter while it was sent (\(offset + Int64(got)) of \(size) bytes)", path: path)
                }
                offset += Int64(got)
                return data
            }
        }
        return nil
    }

    private func advance() {
        closeFile()
        index += 1
        offset = 0
    }

    private func closeFile() {
        if fd >= 0 { _ = close(fd) }
        fd = -1
    }

    private static func errnoText() -> String { String(cString: strerror(errno)) }
}

/// Turns a resolved ``Body`` into a ``BodyPlan`` (or bytes) and a default `Content-Type`.
public enum RequestBodyEncoder {
    public struct Encoded: Equatable, Sendable {
        public var data: Data
        /// The content type to send when the request sets none; nil for no body.
        public var contentType: String?
    }

    /// The content type a body is sent with when the request sets none, without reading any file (file bodies and
    /// parts guess from the path). Nil for no body.
    public static func defaultContentType(_ body: Body, boundary: String) -> String? {
        switch body {
        case .none: nil
        case .json: "application/json"
        case .formURLEncoded: "application/x-www-form-urlencoded"
        case .multipart: "multipart/form-data; boundary=\(boundary)"
        case .raw(_, let ct): ct ?? "text/plain"
        case .file(let path, let ct): ct ?? ContentTypes.guess(path: path)
        case .graphql: "application/json"
        }
    }

    /// The body as bytes in memory. Same checks and bytes as ``plan(_:fileRoot:boundary:)``.
    public static func encode(_ body: Body, fileRoot: URL?, boundary: String? = nil) throws -> Encoded {
        let p = try plan(body, fileRoot: fileRoot, boundary: boundary)
        return Encoded(data: try p.readAll(), contentType: p.contentType)
    }

    /// Plans the body without reading files: each file is checked (exists, is not a directory, can be opened)
    /// and measured now, so a bad path fails before anything is sent.
    /// - Parameters:
    ///   - fileRoot: Directory that file paths are relative to. Absolute paths are used as is.
    ///   - boundary: Multipart boundary; random when nil.
    public static func plan(_ body: Body, fileRoot: URL?, boundary: String? = nil) throws -> BodyPlan {
        switch body {
        case .none:
            return BodyPlan(segments: [], contentType: nil)
        case .json(let s):
            return BodyPlan(segments: [.bytes(Data(s.utf8))], contentType: "application/json")
        case .formURLEncoded(let fields):
            let text = fields.filter(\.enabled).map { formEncode($0.name) + "=" + formEncode($0.value) }.joined(separator: "&")
            return BodyPlan(segments: [.bytes(Data(text.utf8))], contentType: "application/x-www-form-urlencoded")
        case .multipart(let parts):
            let b = boundary ?? randomBoundary()
            var segments: [BodyPlan.Segment] = []
            for part in parts where part.enabled {
                var disposition = "Content-Disposition: form-data; name=\"\(quoteEscape(part.name))\""
                var contentType = part.contentType
                var content: BodyPlan.Segment
                switch part.content {
                case .text(let v):
                    content = .bytes(Data(v.utf8))
                case .file(let path, let filename) where path.isEmpty:
                    // An empty file slot: sent as a browser sends a file input with no file chosen.
                    content = .bytes(Data())
                    disposition += "; filename=\"\(quoteEscape(filename ?? ""))\""
                    contentType = contentType ?? ContentTypes.fallback
                case .file(let path, let filename):
                    content = try fileSegment(path, root: fileRoot)
                    let name = filename ?? (path as NSString).lastPathComponent
                    disposition += "; filename=\"\(quoteEscape(name))\""
                    contentType = contentType ?? ContentTypes.guess(path: path)
                }
                var head = "--\(b)\r\n" + disposition + "\r\n"
                if let ct = contentType { head += "Content-Type: \(ct)\r\n" }
                head += "\r\n"
                segments += [.bytes(Data(head.utf8)), content, .bytes(Data("\r\n".utf8))]
            }
            segments.append(.bytes(Data("--\(b)--\r\n".utf8)))
            return BodyPlan(segments: segments, contentType: "multipart/form-data; boundary=\(b)")
        case .raw(let content, let contentType):
            return BodyPlan(segments: [.bytes(Data(content.utf8))], contentType: contentType ?? "text/plain")
        case .file(let path, let contentType):
            guard !path.isEmpty else { throw TransportError(.bodyFileMissing, "no file chosen for the body", path: path) }
            return BodyPlan(segments: [try fileSegment(path, root: fileRoot)],
                            contentType: contentType ?? ContentTypes.guess(path: path))
        case .graphql(let query, let variables, let operationName):
            var members: [(String, JSONNode)] = [("query", .string(query))]
            if let op = operationName {
                let trimmedOp = op.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedOp.isEmpty {
                    members.append(("operationName", .string(trimmedOp)))
                }
            }
            if let variables {
                let trimmedVars = variables.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedVars.isEmpty {
                    let parsed: JSONNode
                    do {
                        parsed = try JSONNode.parseJSON(trimmedVars)
                    } catch {
                        let location: String
                        if let line = error.line, let column = error.column {
                            location = " (line \(line), column \(column))"
                        } else {
                            location = ""
                        }
                        throw TransportError(.invalidGraphQLVariables,
                                             "GraphQL variables must be valid JSON\(location): \(error.message)")
                    }
                    guard case .object = parsed else {
                        throw TransportError(.invalidGraphQLVariables,
                                             "GraphQL variables must be a JSON object, got \(parsed.jsonTypeName)")
                    }
                    members.append(("variables", parsed))
                }
            }
            let payload = JSONNode.object(JSONObject(members)).jsonText()
            return BodyPlan(segments: [.bytes(Data(payload.utf8))], contentType: "application/json")
        }
    }

    /// `application/x-www-form-urlencoded` byte serializer (WHATWG URL): space becomes `+`,
    /// `A-Z a-z 0-9 * - . _` stay, everything else is `%XX` of its UTF-8 bytes.
    public static func formEncode(_ s: String) -> String {
        var out = ""
        for b in s.utf8 {
            switch b {
            case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
                 UInt8(ascii: "*"), UInt8(ascii: "-"), UInt8(ascii: "."), UInt8(ascii: "_"):
                out.append(Character(Unicode.Scalar(b)))
            case UInt8(ascii: " "):
                out.append("+")
            default:
                let hex = String(b, radix: 16, uppercase: true)
                out += "%" + (hex.count == 1 ? "0" + hex : hex)
            }
        }
        return out
    }

    /// Multipart name/filename escaping as browsers do it (WHATWG): `"` → `%22`, CR → `%0D`, LF → `%0A`.
    static func quoteEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "\"", with: "%22").replacingOccurrences(of: "\r", with: "%0D").replacingOccurrences(of: "\n", with: "%0A")
    }

    /// The length of a random boundary (`----SpeclyBoundary` and 16 hex digits): every send's body has the same length
    /// whatever boundary it picks.
    public static let randomBoundaryLength = 34

    static func randomBoundary() -> String {
        var g = SystemRandomNumberGenerator()
        let hex = (0..<16).map { _ in String(UInt8.random(in: 0...15, using: &g), radix: 16) }.joined()
        return "----SpeclyBoundary" + hex
    }

    /// Checks and measures one body file.
    static func fileSegment(_ path: String, root: URL?) throws -> BodyPlan.Segment {
        let url: URL
        if path.hasPrefix("/") {
            url = URL(fileURLWithPath: path)
        } else if let root {
            url = root.appendingPathComponent(path)
        } else {
            throw TransportError(.bodyFile, "'\(path)' is relative but no file root (collection folder) was given", path: path)
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw TransportError(.bodyFileMissing, "'\(path)' does not exist", path: path)
        }
        if isDirectory.boolValue {
            throw TransportError(.bodyFileIsDirectory, "'\(path)' is a folder, not a file", path: path)
        }
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: url) } catch {
            throw TransportError(.bodyFileUnreadable, "cannot open '\(path)': \(error.localizedDescription)", path: path)
        }
        defer { try? handle.close() }
        do {
            let size = try handle.seekToEnd()
            return .file(url: url, path: path, size: Int64(size))
        } catch {
            throw TransportError(.bodyFileUnreadable, "cannot read '\(path)': \(error.localizedDescription)", path: path)
        }
    }
}
