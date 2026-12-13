import Testing
import Foundation
import Yams
import SpeclyTestSupport

// Runs fixtures/http/stress/*.yaml: wire cases repeated under CPU load (see fixtures/http/README.md).
// Every run does `quickIterations`; SPECLY_STRESS=1 does the full `iterations`, and SPECLY_STRESS_ITERATIONS overrides both.

struct StressSpec: Decodable {
    var description: String
    var cases: [String]
    var iterations: Int
    var quickIterations: Int
    var loadThreads: Int?
}

/// Threads that spin until stopped, to keep every core busy.
final class CPULoad: @unchecked Sendable {
    private let lock = NSLock()
    private var running = true
    private var threads: [Thread] = []

    init(threads count: Int) {
        for _ in 0..<count {
            let t = Thread { [self] in
                var x: UInt64 = 1
                while isRunning { for _ in 0..<10_000 { x = x &* 6364136223846793005 &+ 1442695040888963407 } }
                if x == 0 { print("") }
            }
            t.start()
            threads.append(t)
        }
    }

    var isRunning: Bool { lock.withLock { running } }
    func stop() { lock.withLock { running = false } }
}

@Suite("http: stress runs", .serialized)
struct HTTPStressRuns {
    static var files: [String] {
        ((try? Fixtures.files(in: "http/stress", ext: "yaml")) ?? []).map(\.lastPathComponent)
    }

    @Test(arguments: files)
    func run(_ file: String) async throws {
        let spec = try YAMLDecoder().decode(StressSpec.self, from: String(decoding: try Fixtures.data("http/stress/\(file)"), as: UTF8.self))
        let env = ProcessInfo.processInfo.environment
        let iterations = env["SPECLY_STRESS_ITERATIONS"].flatMap(Int.init)
            ?? (env["SPECLY_STRESS"] == "1" ? spec.iterations : spec.quickIterations)
        let threads = spec.loadThreads.flatMap { $0 > 0 ? $0 : nil } ?? ProcessInfo.processInfo.activeProcessorCount
        let load = CPULoad(threads: threads)
        defer { load.stop() }
        let cases = HTTPWireCases()
        for _ in 0..<iterations {
            for c in spec.cases { try await cases.runCase(c) }
        }
    }
}
