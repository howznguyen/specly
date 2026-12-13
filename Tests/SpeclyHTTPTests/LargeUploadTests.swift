import Testing
import Foundation
import Yams
import SpeclyTestSupport
import SpeclyCore
@testable import SpeclyHTTP
#if canImport(Darwin)
import Darwin
#endif

// A 200 MB file generated at test time (and deleted after) uploads with flat memory over HTTP/1.1 and HTTP/2.
// The case schema lives in the fixture (`fixtures/http/large-upload.yaml`); only the memory probe is Swift.

struct LargeUploadSpec: Decodable {
    var description: String?
    var fileSize: Int
    /// Resident memory may grow by at most this much while the upload runs.
    var maxResidentGrowthMB: Int
    var timeoutMs: Int
    var runs: [Run]

    struct Run: Decodable {
        var name: String
        var server: ServerSpec
        var allowInsecureTLS: Bool?
        var body: String   // "file" or "multipart"
        var expectHTTPVersion: String
    }
}

/// Samples the process's resident memory and keeps the peak.
final class ResidentMemoryProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var peak: UInt64 = 0
    private var running = true

    static func current() -> UInt64 {
        #if canImport(Darwin)
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size)
        let rc = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return rc == KERN_SUCCESS ? UInt64(info.resident_size) : 0
        #else
        guard let text = try? String(contentsOfFile: "/proc/self/statm", encoding: .utf8) else { return 0 }
        let fields = text.split(separator: " ")
        guard fields.count > 1, let pages = UInt64(fields[1]) else { return 0 }
        return pages * UInt64(sysconf(Int32(_SC_PAGESIZE)))
        #endif
    }

    func start() {
        let thread = Thread { [self] in
            while lock.withLock({ running }) {
                let now = Self.current()
                lock.withLock { peak = max(peak, now) }
                Thread.sleep(forTimeInterval: 0.01)
            }
        }
        thread.start()
    }

    func stop() -> UInt64 {
        lock.withLock {
            running = false
            return max(peak, Self.current())
        }
    }
}

@Suite("http: large upload", .serialized)
struct LargeUploadTests {
    @Test func flatMemory() async throws {
        let spec = try YAMLDecoder().decode(LargeUploadSpec.self, from: Fixtures.data("http/large-upload/large-upload.yaml"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("specly-large-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try GeneratedFile(name: "big.bin", size: spec.fileSize).write(in: dir)
        let path = dir.appendingPathComponent("big.bin").path

        for run in spec.runs {
            let server = try await TestServer.start(run.server)
            let pool = ConnectionPool()
            defer {
                pool.closeAll()
                Task { await server.stop() }
            }
            let transport = NIOHTTPTransport(pool: pool)
            let scheme = server.useTLS ? "https" : "http"
            let body: Body = run.body == "multipart"
                ? .multipart([MultipartPart(name: "title", content: .text("big")),
                              MultipartPart(name: "data", content: .file(path: path, filename: nil))])
                : .file(path: path, contentType: nil)
            let request = ResolvedRequest(method: "PUT", url: "\(scheme)://127.0.0.1:\(server.port)/upload", headers: [], body: body)
            var options = TransportOptions(timeout: .milliseconds(spec.timeoutMs), allowInsecureTLS: run.allowInsecureTLS ?? false)
            options.multipartBoundary = "BIG"
            let log = ProgressLog()

            let before = ResidentMemoryProbe.current()
            let probe = ResidentMemoryProbe()
            probe.start()
            let record = try await transport.send(request, options: options) { event in
                if case .uploadProgress(let p) = event { log.add(p) }
            }
            let peak = probe.stop()
            let growthMB = Double(Int64(peak) - Int64(before)) / 1_048_576

            let total = try RequestBodyEncoder.plan(body, fileRoot: nil, boundary: "BIG").length
            #expect(total >= Int64(spec.fileSize), "\(run.name): planned length")
            #expect(record.httpVersion == run.expectHTTPVersion, "\(run.name): version")
            #expect(record.sent.bodySize == total, "\(run.name): sent \(record.sent.bodySize)")
            #expect(record.sent.body.count == options.sentBodyCaptureLimit, "\(run.name): recorded bytes")
            #expect(server.received.last.map { Int64($0.bodySize) } == total, "\(run.name): server got all bytes")
            #expect(log.events.last == UploadProgress(sent: total, total: total), "\(run.name): last progress")
            #expect(log.events.count <= 101 + 400, "\(run.name): \(log.events.count) progress events")
            #expect(growthMB < Double(spec.maxResidentGrowthMB),
                    "\(run.name): resident memory grew by \(Int(growthMB)) MB for a \(spec.fileSize >> 20) MB upload")
            print("large upload \(run.name): resident memory grew by \(Int(growthMB)) MB, \(log.events.count) progress events")
        }
    }
}
