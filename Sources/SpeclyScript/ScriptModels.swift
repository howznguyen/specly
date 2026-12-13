import Foundation
import SpeclyCore

/// Result of a single `pm.test(...)` / `specly.test(...)` assertion block.
public struct ScriptTestResult: Codable, Equatable, Hashable, Sendable {
    public let name: String
    public let passed: Bool
    public let error: String?
    public let durationMs: Double

    public init(name: String, passed: Bool, error: String? = nil, durationMs: Double = 0) {
        self.name = name
        self.passed = passed
        self.error = error
        self.durationMs = durationMs
    }
}

/// Variable scope targeted by a script mutation.
public enum ScriptVariableScope: String, Codable, Equatable, Hashable, Sendable {
    case environment
    case collection
    case local
}

/// One variable `set` or `unset` recorded during script execution.
/// `value == nil` represents `unset`.
public struct ScriptVariableChange: Codable, Equatable, Hashable, Sendable {
    public let scope: ScriptVariableScope
    public let key: String
    public let value: String?

    public init(scope: ScriptVariableScope, key: String, value: String?) {
        self.scope = scope
        self.key = key
        self.value = value
    }

    /// True when this change removes (`unset`) the variable.
    public var isUnset: Bool { value == nil }
}

/// Mutations applied to the outgoing request by a `prerequest` script.
public struct ScriptRequestMutations: Codable, Equatable, Sendable {
    public var headerUpserts: [HTTPHeader]
    public var headerAdds: [HTTPHeader]
    public var headerRemovals: [String]
    public var urlOverride: String?
    public var methodOverride: String?
    public var bodyOverride: String?

    public init(
        headerUpserts: [HTTPHeader] = [],
        headerAdds: [HTTPHeader] = [],
        headerRemovals: [String] = [],
        urlOverride: String? = nil,
        methodOverride: String? = nil,
        bodyOverride: String? = nil
    ) {
        self.headerUpserts = headerUpserts
        self.headerAdds = headerAdds
        self.headerRemovals = headerRemovals
        self.urlOverride = urlOverride
        self.methodOverride = methodOverride
        self.bodyOverride = bodyOverride
    }

    public var isEmpty: Bool {
        headerUpserts.isEmpty
            && headerAdds.isEmpty
            && headerRemovals.isEmpty
            && urlOverride == nil
            && methodOverride == nil
            && bodyOverride == nil
    }

    enum CodingKeys: String, CodingKey {
        case headerUpserts, headerAdds, headerRemovals, urlOverride, methodOverride, bodyOverride
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        headerUpserts = try c.decodeIfPresent([HTTPHeader].self, forKey: .headerUpserts) ?? []
        headerAdds = try c.decodeIfPresent([HTTPHeader].self, forKey: .headerAdds) ?? []
        headerRemovals = try c.decodeIfPresent([String].self, forKey: .headerRemovals) ?? []
        urlOverride = try c.decodeIfPresent(String.self, forKey: .urlOverride)
        methodOverride = try c.decodeIfPresent(String.self, forKey: .methodOverride)
        bodyOverride = try c.decodeIfPresent(String.self, forKey: .bodyOverride)
    }

    /// Applies these mutations onto a `ResolvedRequest`, returning the mutated copy.
    public func applying(to request: ResolvedRequest) -> ResolvedRequest {
        var copy = request
        if let urlOverride { copy.url = urlOverride }
        if let methodOverride, !methodOverride.isEmpty { copy.method = methodOverride.uppercased() }

        if !headerRemovals.isEmpty {
            let lowered = Set(headerRemovals.map { $0.lowercased() })
            copy.headers.removeAll { lowered.contains($0.name.lowercased()) }
        }
        for header in headerUpserts {
            let lower = header.name.lowercased()
            if let index = copy.headers.firstIndex(where: { $0.name.lowercased() == lower }) {
                copy.headers[index] = header
                // Drop any additional duplicate header lines for an upsert.
                var tail = copy.headers.count - 1
                while tail > index {
                    if copy.headers[tail].name.lowercased() == lower { copy.headers.remove(at: tail) }
                    tail -= 1
                }
            } else {
                copy.headers.append(header)
            }
        }
        for header in headerAdds {
            copy.headers.append(header)
        }

        if let bodyOverride {
            switch copy.body {
            case .json:
                copy.body = .json(bodyOverride)
            case let .raw(_, contentType):
                copy.body = .raw(content: bodyOverride, contentType: contentType)
            default:
                let ct = copy.headers.first(named: "content-type")?.lowercased() ?? ""
                if ct.contains("json") || bodyOverride.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") || bodyOverride.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[") {
                    copy.body = .json(bodyOverride)
                } else {
                    copy.body = .raw(content: bodyOverride, contentType: ct.isEmpty ? "text/plain" : ct)
                }
            }
        }
        return copy
    }

    /// Merges a later script's mutations on top of this one (collection -> folder -> request order).
    public func merging(_ next: ScriptRequestMutations) -> ScriptRequestMutations {
        var merged = self
        if let url = next.urlOverride { merged.urlOverride = url }
        if let method = next.methodOverride { merged.methodOverride = method }
        if let body = next.bodyOverride { merged.bodyOverride = body }

        for removed in next.headerRemovals {
            let lower = removed.lowercased()
            merged.headerUpserts.removeAll { $0.name.lowercased() == lower }
            merged.headerAdds.removeAll { $0.name.lowercased() == lower }
            if !merged.headerRemovals.contains(where: { $0.lowercased() == lower }) {
                merged.headerRemovals.append(removed)
            }
        }
        for header in next.headerUpserts {
            let lower = header.name.lowercased()
            merged.headerRemovals.removeAll { $0.lowercased() == lower }
            merged.headerAdds.removeAll { $0.name.lowercased() == lower }
            if let idx = merged.headerUpserts.firstIndex(where: { $0.name.lowercased() == lower }) {
                merged.headerUpserts[idx] = header
            } else {
                merged.headerUpserts.append(header)
            }
        }
        for header in next.headerAdds {
            let lower = header.name.lowercased()
            merged.headerRemovals.removeAll { $0.lowercased() == lower }
            merged.headerAdds.append(header)
        }
        return merged
    }
}

/// One captured `console.log` / `info` / `warn` / `error` entry.
public struct ScriptLogEntry: Codable, Equatable, Hashable, Sendable {
    public enum Level: String, Codable, Equatable, Hashable, Sendable {
        case log
        case info
        case warn
        case error
    }

    public let level: Level
    public let message: String

    public init(level: Level, message: String) {
        self.level = level
        self.message = message
    }
}

/// Structured outcome of running one or more scripts.
public struct ScriptExecutionResult: Codable, Equatable, Sendable {
    public var tests: [ScriptTestResult]
    public var variableChanges: [ScriptVariableChange]
    public var requestMutations: ScriptRequestMutations
    public var logs: [ScriptLogEntry]
    public var durationMs: Double
    public var scriptError: String?

    public init(
        tests: [ScriptTestResult] = [],
        variableChanges: [ScriptVariableChange] = [],
        requestMutations: ScriptRequestMutations = ScriptRequestMutations(),
        logs: [ScriptLogEntry] = [],
        durationMs: Double = 0,
        scriptError: String? = nil
    ) {
        self.tests = tests
        self.variableChanges = variableChanges
        self.requestMutations = requestMutations
        self.logs = logs
        self.durationMs = durationMs
        self.scriptError = scriptError
    }

    public var passedCount: Int { tests.filter(\.passed).count }
    public var failedCount: Int { tests.filter { !$0.passed }.count }
    public var allPassed: Bool { failedCount == 0 && scriptError == nil }
    public var hasOutput: Bool {
        !tests.isEmpty || !variableChanges.isEmpty || !requestMutations.isEmpty || !logs.isEmpty || scriptError != nil
    }
}

/// Snapshot of a request passed into `pm.request` / `specly.request`.
public struct ScriptRequestSnapshot: Codable, Equatable, Sendable {
    public var method: String
    public var url: String
    public var headers: [HTTPHeader]
    public var body: String?

    public init(method: String, url: String, headers: [HTTPHeader] = [], body: String? = nil) {
        self.method = method
        self.url = url
        self.headers = headers
        self.body = body
    }

    public init(resolved: ResolvedRequest) {
        self.method = resolved.method
        self.url = resolved.url
        self.headers = resolved.headers
        switch resolved.body {
        case .none, .file, .multipart:
            self.body = nil
        case let .json(text):
            self.body = text
        case let .raw(content, _):
            self.body = content
        case let .formURLEncoded(params):
            self.body = params
                .filter(\.enabled)
                .map { "\($0.name)=\($0.value)" }
                .joined(separator: "&")
        case let .graphql(query, variables, operationName):
            var payload: [String: Any] = ["query": query]
            if let op = operationName?.trimmingCharacters(in: .whitespacesAndNewlines), !op.isEmpty {
                payload["operationName"] = op
            }
            if let vars = variables?.trimmingCharacters(in: .whitespacesAndNewlines), !vars.isEmpty,
               let data = vars.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                payload["variables"] = obj
            }
            if let encoded = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
               let text = String(data: encoded, encoding: .utf8) {
                self.body = text
            } else {
                self.body = query
            }
        }
    }

    public init(sent: SentRequest) {
        self.method = sent.method
        self.url = sent.url
        self.headers = sent.headers
        self.body = sent.body.isEmpty ? nil : String(data: sent.body, encoding: .utf8)
    }

    /// Returns a copy with `ScriptRequestMutations` applied (for chaining scripts).
    public func applying(_ mutations: ScriptRequestMutations) -> ScriptRequestSnapshot {
        var copy = self
        if let url = mutations.urlOverride { copy.url = url }
        if let method = mutations.methodOverride, !method.isEmpty { copy.method = method.uppercased() }
        if !mutations.headerRemovals.isEmpty {
            let lowered = Set(mutations.headerRemovals.map { $0.lowercased() })
            copy.headers.removeAll { lowered.contains($0.name.lowercased()) }
        }
        for header in mutations.headerUpserts {
            let lower = header.name.lowercased()
            if let index = copy.headers.firstIndex(where: { $0.name.lowercased() == lower }) {
                copy.headers[index] = header
                var tail = copy.headers.count - 1
                while tail > index {
                    if copy.headers[tail].name.lowercased() == lower { copy.headers.remove(at: tail) }
                    tail -= 1
                }
            } else {
                copy.headers.append(header)
            }
        }
        for header in mutations.headerAdds {
            copy.headers.append(header)
        }
        if let body = mutations.bodyOverride { copy.body = body }
        return copy
    }
}

/// Snapshot of an HTTP response passed into `pm.response` / `specly.response`.
public struct ScriptResponseSnapshot: Codable, Equatable, Sendable {
    public var status: Int
    public var statusText: String
    public var headers: [HTTPHeader]
    public var body: String
    public var responseTimeMs: Double

    public init(
        status: Int,
        statusText: String = "",
        headers: [HTTPHeader] = [],
        body: String = "",
        responseTimeMs: Double = 0
    ) {
        self.status = status
        self.statusText = statusText
        self.headers = headers
        self.body = body
        self.responseTimeMs = responseTimeMs
    }

    public init(record: ResponseRecord) {
        self.status = record.status
        self.statusText = record.reason
        self.headers = record.headers
        self.body = record.body.isEmpty ? "" : (String(data: record.body, encoding: .utf8) ?? "")
        self.responseTimeMs = record.timings.total ?? 0
    }
}

/// Complete execution context provided to `ScriptRunner`.
public struct ScriptContext: Codable, Equatable, Sendable {
    public var phase: Script.Listen
    public var environment: [String: String]
    public var collectionVariables: [String: String]
    public var localVariables: [String: String]
    public var request: ScriptRequestSnapshot
    public var response: ScriptResponseSnapshot?

    public init(
        phase: Script.Listen,
        environment: [String: String] = [:],
        collectionVariables: [String: String] = [:],
        localVariables: [String: String] = [:],
        request: ScriptRequestSnapshot = ScriptRequestSnapshot(method: "GET", url: ""),
        response: ScriptResponseSnapshot? = nil
    ) {
        self.phase = phase
        self.environment = environment
        self.collectionVariables = collectionVariables
        self.localVariables = localVariables
        self.request = request
        self.response = response
    }

    /// Applies recorded variable changes to this context (used when chaining collection -> folder -> request scripts).
    public mutating func apply(_ changes: [ScriptVariableChange]) {
        for change in changes {
            switch change.scope {
            case .environment:
                if let value = change.value {
                    environment[change.key] = value
                } else {
                    environment.removeValue(forKey: change.key)
                }
            case .collection:
                if let value = change.value {
                    collectionVariables[change.key] = value
                } else {
                    collectionVariables.removeValue(forKey: change.key)
                }
            case .local:
                if let value = change.value {
                    localVariables[change.key] = value
                } else {
                    localVariables.removeValue(forKey: change.key)
                }
            }
        }
    }
}

/// Shared heuristic for redacting secret-like variable names in logs and UI summaries.
public enum ScriptSecretRedaction {
    /// Returns true for names that look like tokens, passwords, secrets, or API keys.
    public static func isSecretLike(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasSuffix("id") || lower.contains("user") || lower.contains("email") { return false }
        let needles = ["password", "secret", "token", "key", "pass", "auth", "bearer", "cookie", "credential"]
        return needles.contains { lower.contains($0) }
    }
}
