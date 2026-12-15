import CQuickJS
import Foundation

/// Errors thrown while loading or executing a sandboxed QuickJS plugin.
public enum PluginExecutionError: Error, LocalizedError, Equatable, Sendable {
    case runtimeAllocationFailed
    case timedOut(limitMs: Int)
    case memoryLimitExceeded(limitBytes: Int)
    case missingHook(String)
    case invalidReturnType(String)
    case scriptError(String)
    case encodingError(String)

    public var errorDescription: String? {
        switch self {
        case .runtimeAllocationFailed:
            "Could not allocate QuickJS plugin runtime."
        case let .timedOut(limitMs):
            "Plugin execution timed out after \(limitMs) ms."
        case let .memoryLimitExceeded(limitBytes):
            "Plugin exceeded memory ceiling (\(max(1, limitBytes / (1024 * 1024))) MB)."
        case let .missingHook(name):
            "Plugin does not define required function '\(name)'."
        case let .invalidReturnType(detail):
            "Plugin returned an invalid value: \(detail)"
        case let .scriptError(message):
            "Plugin script error: \(message)"
        case let .encodingError(message):
            "Failed to encode plugin input: \(message)"
        }
    }
}

/// Sandboxed QuickJS-NG host for executing user JavaScript plugins.
///
/// Each invocation runs inside a fresh, isolated `CQuickJS` runtime with standard ES intrinsics only
/// (no OS, network, or filesystem bindings), a hard CPU timeout (default 250 ms), and a hard memory
/// ceiling (default 16 MB).
public actor QuickJSPluginHost {
    /// Default memory ceiling: 16 MB.
    public static let defaultMemoryLimitBytes = 16 * 1024 * 1024
    /// Default per-call CPU timeout: 250 ms.
    public static let defaultTimeLimitMs = 250

    public let memoryLimitBytes: Int
    public let timeLimitMs: Int

    public init(
        memoryLimitBytes: Int = QuickJSPluginHost.defaultMemoryLimitBytes,
        timeLimitMs: Int = QuickJSPluginHost.defaultTimeLimitMs
    ) {
        self.memoryLimitBytes = max(0, memoryLimitBytes)
        self.timeLimitMs = max(0, timeLimitMs)
    }

    /// Runs `speclyGenerateCode(generatorId, request)` from `pluginSource`.
    public func generateCode(
        pluginSource: String,
        filename: String = "plugin.js",
        generatorID: String,
        request: CodeGenRequest
    ) throws -> String {
        struct InputPayload: Encodable {
            let generatorId: String
            let request: CodeGenRequest.JSContractPayload
        }

        let inputJSON: String
        do {
            let data = try JSONEncoder().encode(InputPayload(generatorId: generatorID, request: request.jsPayload))
            inputJSON = String(decoding: data, as: UTF8.self)
        } catch {
            throw PluginExecutionError.encodingError(error.localizedDescription)
        }

        let invocation = """
        (function(__input) {
            var __fn = (typeof speclyGenerateCode === 'function')
                ? speclyGenerateCode
                : (module && module.exports && typeof module.exports.speclyGenerateCode === 'function'
                    ? module.exports.speclyGenerateCode
                    : null);
            if (!__fn) {
                throw new Error('__SPECLY_MISSING_HOOK__:speclyGenerateCode');
            }
            var __out = __fn(__input.generatorId, __input.request);
            if (typeof __out !== 'string') {
                throw new Error('__SPECLY_INVALID_RETURN__:speclyGenerateCode must return a string');
            }
            return __out;
        })(\(inputJSON));
        """

        return try executeInFreshSandbox(
            pluginSource: pluginSource,
            filename: filename,
            invocation: invocation
        )
    }

    /// Runs `speclyTemplateFunction(name, args)` from `pluginSource`.
    public func evaluateTemplateFunction(
        pluginSource: String,
        filename: String = "plugin.js",
        name: String,
        args: [String]
    ) throws -> String {
        struct InputPayload: Encodable {
            let name: String
            let args: [String]
        }

        let inputJSON: String
        do {
            let data = try JSONEncoder().encode(InputPayload(name: name, args: args))
            inputJSON = String(decoding: data, as: UTF8.self)
        } catch {
            throw PluginExecutionError.encodingError(error.localizedDescription)
        }

        let invocation = """
        (function(__input) {
            var __fn = (typeof speclyTemplateFunction === 'function')
                ? speclyTemplateFunction
                : (module && module.exports && typeof module.exports.speclyTemplateFunction === 'function'
                    ? module.exports.speclyTemplateFunction
                    : null);
            if (!__fn) {
                throw new Error('__SPECLY_MISSING_HOOK__:speclyTemplateFunction');
            }
            var __out = __fn(__input.name, __input.args);
            if (typeof __out === 'string') {
                return __out;
            }
            if (typeof __out === 'number' || typeof __out === 'boolean') {
                return String(__out);
            }
            throw new Error('__SPECLY_INVALID_RETURN__:speclyTemplateFunction must return a string');
        })(\(inputJSON));
        """

        return try executeInFreshSandbox(
            pluginSource: pluginSource,
            filename: filename,
            invocation: invocation
        )
    }

    // MARK: - Private Sandbox Execution

    private func executeInFreshSandbox(
        pluginSource: String,
        filename: String,
        invocation: String
    ) throws -> String {
        guard let box = qjs_new(memoryLimitBytes, Int32(clamping: timeLimitMs)) else {
            throw PluginExecutionError.runtimeAllocationFailed
        }
        defer { qjs_free(box) }

        // Provide lightweight module/exports container so plugins can either declare global functions
        // or assign to module.exports. No OS, filesystem, or network bindings exist in this runtime.
        let prelude = "var module = { exports: {} }; var exports = module.exports;"
        let preludeResult = evaluate(box: box, code: prelude, filename: "specly-plugin-prelude.js")
        if !preludeResult.ok {
            throw classifyError(box: box, rawMessage: preludeResult.value)
        }

        let loadResult = evaluate(box: box, code: pluginSource, filename: filename)
        if !loadResult.ok {
            throw classifyError(box: box, rawMessage: loadResult.value)
        }

        let callResult = evaluate(box: box, code: invocation, filename: "specly-plugin-call.js")
        if !callResult.ok {
            throw classifyError(box: box, rawMessage: callResult.value)
        }

        return callResult.value
    }

    private func evaluate(box: OpaquePointer, code: String, filename: String) -> (ok: Bool, value: String) {
        var out: UnsafeMutablePointer<CChar>? = nil
        let rc = code.withCString { codePtr in
            filename.withCString { filePtr in
                qjs_eval(box, codePtr, strlen(codePtr), filePtr, &out)
            }
        }
        let value = out.map { String(cString: $0) } ?? ""
        qjs_free_string(out)
        return (rc == 0, value)
    }

    private func classifyError(box: OpaquePointer, rawMessage: String) -> PluginExecutionError {
        if qjs_timed_out(box) != 0 {
            return .timedOut(limitMs: timeLimitMs)
        }
        if rawMessage.localizedCaseInsensitiveContains("out of memory") {
            return .memoryLimitExceeded(limitBytes: memoryLimitBytes)
        }
        if let range = rawMessage.range(of: "__SPECLY_MISSING_HOOK__:") {
            let tail = rawMessage[range.upperBound...]
            let hookName = tail.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? ""
            return .missingHook(hookName)
        }
        if let range = rawMessage.range(of: "__SPECLY_INVALID_RETURN__:") {
            let tail = rawMessage[range.upperBound...]
            let detail = tail.split(whereSeparator: { $0.isNewline }).first.map(String.init) ?? ""
            return .invalidReturnType(detail)
        }
        return .scriptError(rawMessage)
    }
}
