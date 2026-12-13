import CQuickJS
import Foundation
import SpeclyCore

/// Thread-safe, sandboxed QuickJS-NG + Chai JavaScript script runner.
///
/// Each runtime has standard ES intrinsics only (no filesystem, network, or OS bindings),
/// a hard heap memory limit (`memoryLimitBytes`, default 64 MB), and a hard per-script CPU
/// timeout (`timeLimitMs`, default 1000 ms). Scripts execute inside their own function scope
/// so top-level `const`/`let` declarations never collide across runs.
public actor ScriptRunner {
    /// Default memory ceiling: 64 MB.
    public static let defaultMemoryLimitBytes = 64 * 1024 * 1024
    /// Default CPU time limit per script: 1000 ms.
    public static let defaultTimeLimitMs = 1000

    public let memoryLimitBytes: Int
    public let timeLimitMs: Int

    /// Owns the underlying `qjs_box *` and frees it automatically when discarded or when the actor deinits.
    private final class BoxHandle {
        let raw: OpaquePointer

        init(raw: OpaquePointer) {
            self.raw = raw
        }

        deinit {
            qjs_free(raw)
        }
    }

    private var boxHandle: BoxHandle?

    private static let bundledChaiSource: String? = loadResource("chai")
    private static let bundledPreludeSource: String? = loadResource("prelude")

    public init(
        memoryLimitBytes: Int = ScriptRunner.defaultMemoryLimitBytes,
        timeLimitMs: Int = ScriptRunner.defaultTimeLimitMs
    ) {
        self.memoryLimitBytes = max(0, memoryLimitBytes)
        self.timeLimitMs = max(0, timeLimitMs)
    }

    /// Memory currently used by the active QuickJS runtime, in bytes, or `nil` if not yet initialized.
    public var memoryUsedBytes: Int? {
        guard let handle = boxHandle else { return nil }
        return Int(qjs_memory_used(handle.raw))
    }

    /// Runs a single JavaScript source string against `context`.
    public func run(source: String, context: ScriptContext) -> ScriptExecutionResult {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ScriptExecutionResult()
        }

        let start = ContinuousClock.now
        func elapsedMs() -> Double {
            let duration = ContinuousClock.now - start
            return Double(duration.components.seconds) * 1000.0
                + Double(duration.components.attoseconds) / 1_000_000_000_000_000.0
        }

        let handle: BoxHandle
        do {
            handle = try ensureRuntime()
        } catch {
            return ScriptExecutionResult(
                durationMs: elapsedMs(),
                scriptError: "Script engine initialization failed: \(error.localizedDescription)"
            )
        }

        // Encode context JSON and call __begin(...) with no tight user timeout.
        let inputJSONString: String
        do {
            let data = try JSONEncoder().encode(context)
            inputJSONString = String(decoding: data, as: UTF8.self)
        } catch {
            return ScriptExecutionResult(
                durationMs: elapsedMs(),
                scriptError: "Failed to encode script context: \(error.localizedDescription)"
            )
        }

        let escapedArg: String
        do {
            let wrapped = try JSONSerialization.data(withJSONObject: [inputJSONString], options: [])
            escapedArg = String(decoding: wrapped, as: UTF8.self)
        } catch {
            return ScriptExecutionResult(
                durationMs: elapsedMs(),
                scriptError: "Failed to serialize script input: \(error.localizedDescription)"
            )
        }

        qjs_set_time_limit(handle.raw, 0)
        let beginResult = evaluate(in: handle, code: "__begin(\(escapedArg)[0]);", filename: "begin.js")
        if !beginResult.ok {
            boxHandle = nil
            return ScriptExecutionResult(
                durationMs: elapsedMs(),
                scriptError: "Script setup error: \(beginResult.value)"
            )
        }

        // Run the user script in its own function scope under the configured CPU time limit.
        qjs_set_time_limit(handle.raw, Int32(clamping: timeLimitMs))
        let wrappedSource = "(function () {\n\(source)\n})();"
        let runResult = evaluate(in: handle, code: wrappedSource, filename: "user-script.js")
        let timedOut = qjs_timed_out(handle.raw) != 0

        // Always lift the timeout before extracting results with __end().
        qjs_set_time_limit(handle.raw, 0)
        let endResult = evaluate(in: handle, code: "__end()", filename: "end.js")
        let elapsed = elapsedMs()

        var scriptError: String? = nil
        var needsReset = false

        if !runResult.ok {
            if timedOut {
                scriptError = "Script timed out after \(timeLimitMs) ms"
                needsReset = true
            } else if runResult.value.localizedCaseInsensitiveContains("out of memory") {
                scriptError = "Script exceeded memory limit (\(memoryLimitBytes / (1024 * 1024)) MB)"
                needsReset = true
            } else {
                scriptError = runResult.value
            }
        }

        if endResult.ok, let payloadData = endResult.value.data(using: .utf8),
           let decoded = try? JSONDecoder().decode(WireOutcome.self, from: payloadData) {
            if needsReset { boxHandle = nil }
            return ScriptExecutionResult(
                tests: decoded.tests,
                variableChanges: decoded.variableChanges,
                requestMutations: decoded.requestMutations,
                logs: decoded.logs,
                durationMs: elapsed,
                scriptError: scriptError
            )
        }

        // If __end() failed (e.g. OOM or corrupted globals), discard the runtime so the next run is fresh.
        boxHandle = nil
        return ScriptExecutionResult(
            durationMs: elapsed,
            scriptError: scriptError ?? "Script runtime error: \(endResult.value)"
        )
    }

    /// Runs a single `Script` model if it is enabled and matches `context.phase`.
    public func run(script: Script, context: ScriptContext) -> ScriptExecutionResult {
        guard script.enabled, script.listen == context.phase else {
            return ScriptExecutionResult()
        }
        return run(source: script.exec.joined(separator: "\n"), context: context)
    }

    /// Runs an ordered sequence of scripts (e.g. collection -> folder -> request) for `context.phase`,
    /// skipping disabled or non-matching scripts and propagating variable changes & request mutations
    /// from each script to the next.
    public func runAll(_ scripts: [Script], context: ScriptContext) -> ScriptExecutionResult {
        let matching = scripts.filter { $0.enabled && $0.listen == context.phase }
        guard !matching.isEmpty else { return ScriptExecutionResult() }

        var rollingContext = context
        var tests: [ScriptTestResult] = []
        var variableChanges: [ScriptVariableChange] = []
        var requestMutations = ScriptRequestMutations()
        var logs: [ScriptLogEntry] = []
        var totalDurationMs: Double = 0
        var errors: [String] = []

        for script in matching {
            let source = script.exec.joined(separator: "\n")
            guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let outcome = run(source: source, context: rollingContext)
            tests.append(contentsOf: outcome.tests)
            variableChanges.append(contentsOf: outcome.variableChanges)
            logs.append(contentsOf: outcome.logs)
            totalDurationMs += outcome.durationMs
            if let err = outcome.scriptError {
                errors.append(err)
            }
            rollingContext.apply(outcome.variableChanges)
            if context.phase == .prerequest && !outcome.requestMutations.isEmpty {
                requestMutations = requestMutations.merging(outcome.requestMutations)
                rollingContext.request = rollingContext.request.applying(outcome.requestMutations)
            }
        }

        return ScriptExecutionResult(
            tests: tests,
            variableChanges: variableChanges,
            requestMutations: requestMutations,
            logs: logs,
            durationMs: totalDurationMs,
            scriptError: errors.isEmpty ? nil : errors.joined(separator: "\n")
        )
    }

    // MARK: - Private

    private struct WireOutcome: Decodable {
        let tests: [ScriptTestResult]
        let variableChanges: [ScriptVariableChange]
        let requestMutations: ScriptRequestMutations
        let logs: [ScriptLogEntry]
    }

    private enum InitError: LocalizedError {
        case allocationFailed
        case missingResource(String)
        case evalFailed(String, String)

        var errorDescription: String? {
            switch self {
            case .allocationFailed:
                "Could not allocate QuickJS-NG runtime"
            case let .missingResource(name):
                "Missing bundled script resource: \(name).js"
            case let .evalFailed(name, detail):
                "Failed to load \(name).js: \(detail)"
            }
        }
    }

    private func ensureRuntime() throws -> BoxHandle {
        if let existing = boxHandle {
            return existing
        }
        guard let raw = qjs_new(memoryLimitBytes, 0) else {
            throw InitError.allocationFailed
        }
        let handle = BoxHandle(raw: raw)

        guard let chaiSource = Self.bundledChaiSource else {
            throw InitError.missingResource("chai")
        }
        guard let preludeSource = Self.bundledPreludeSource else {
            throw InitError.missingResource("prelude")
        }

        // Chai's UMD wrapper looks for window/global/self; expose `self = globalThis`.
        let chaiResult = evaluate(in: handle, code: "var self = globalThis;\n" + chaiSource, filename: "chai.js")
        if !chaiResult.ok {
            throw InitError.evalFailed("chai", chaiResult.value)
        }

        let preludeResult = evaluate(in: handle, code: preludeSource, filename: "prelude.js")
        if !preludeResult.ok {
            throw InitError.evalFailed("prelude", preludeResult.value)
        }

        boxHandle = handle
        return handle
    }

    private func evaluate(in handle: BoxHandle, code: String, filename: String) -> (ok: Bool, value: String) {
        var out: UnsafeMutablePointer<CChar>? = nil
        let rc = code.withCString { codePtr in
            filename.withCString { filePtr in
                qjs_eval(handle.raw, codePtr, strlen(codePtr), filePtr, &out)
            }
        }
        let value = out.map { String(cString: $0) } ?? ""
        qjs_free_string(out)
        return (rc == 0, value)
    }

    private static func loadResource(_ name: String) -> String? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "js") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}
