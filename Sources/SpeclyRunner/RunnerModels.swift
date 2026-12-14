import Foundation
import SpeclyCore

/// Which subset of a `SpeclyCollection` to execute.
public enum CollectionRunTarget: Codable, Equatable, Hashable, Sendable {
    /// Every request in the collection in declaration / order sequence.
    case all
    /// Every request under a folder path (e.g. `"auth"` or `"users/admin"`).
    case folder(String)
    /// Explicit ordered list of request paths or names (e.g. `["auth/login", "auth/me"]`).
    case requests([String])

    public var displayName: String {
        switch self {
        case .all:
            return "All Requests"
        case .folder(let path):
            return path
        case .requests(let paths):
            return "\(paths.count) selected request\(paths.count == 1 ? "" : "s")"
        }
    }
}

/// Configuration for a single `CollectionRunner` execution.
public struct CollectionRunOptions: Codable, Equatable, Sendable {
    public var target: CollectionRunTarget
    public var environment: String?
    public var identity: String?
    /// Explicit iteration count. When `nil`, uses `max(1, dataRows.count)`.
    public var iterations: Int?
    public var delayMs: Int
    public var stopOnFailure: Bool
    public var runScripts: Bool
    public var validateSpec: Bool
    public var allowProductionWrites: Bool
    /// Optional per-iteration variable rows loaded from CSV or JSON.
    public var dataRows: [[String: String]]
    public var requestTimeoutSeconds: Double
    public var maxBodyBytes: Int
    public var fileRootPath: String?

    public init(
        target: CollectionRunTarget = .all,
        environment: String? = nil,
        identity: String? = nil,
        iterations: Int? = nil,
        delayMs: Int = 0,
        stopOnFailure: Bool = false,
        runScripts: Bool = true,
        validateSpec: Bool = true,
        allowProductionWrites: Bool = false,
        dataRows: [[String: String]] = [],
        requestTimeoutSeconds: Double = 30,
        maxBodyBytes: Int = 8192,
        fileRootPath: String? = nil
    ) {
        self.target = target
        self.environment = environment
        self.identity = identity
        self.iterations = iterations
        self.delayMs = max(0, delayMs)
        self.stopOnFailure = stopOnFailure
        self.runScripts = runScripts
        self.validateSpec = validateSpec
        self.allowProductionWrites = allowProductionWrites
        self.dataRows = dataRows
        self.requestTimeoutSeconds = max(1, requestTimeoutSeconds)
        self.maxBodyBytes = max(256, maxBodyBytes)
        self.fileRootPath = fileRootPath
    }

    /// Resolved number of iterations to execute (at least 1).
    public var effectiveIterations: Int {
        if let iterations {
            return max(1, iterations)
        }
        return max(1, dataRows.count)
    }

    /// Returns the data row for a 1-based iteration index, cycling if iterations exceed row count.
    public func dataRow(forIteration iteration: Int) -> [String: String] {
        guard !dataRows.isEmpty, iteration >= 1 else { return [:] }
        return dataRows[(iteration - 1) % dataRows.count]
    }
}

/// Errors thrown before a collection run starts (validation, loading, missing environment/identity).
public enum CollectionRunnerError: Error, LocalizedError, Equatable, Sendable {
    case collectionLoadFailed(String)
    case specLoadFailed(String)
    case environmentNotFound(String)
    case identityNotFound(String)
    case noRequestsMatched(String)
    case invalidOptions(String)

    public var errorDescription: String? {
        switch self {
        case .collectionLoadFailed(let msg): msg
        case .specLoadFailed(let msg): msg
        case .environmentNotFound(let msg): msg
        case .identityNotFound(let msg): msg
        case .noRequestsMatched(let msg): msg
        case .invalidOptions(let msg): msg
        }
    }
}

/// A redacted HTTP header pair safe for logs, reports, and UI display.
public struct RedactedHeader: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var value: String

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// One OpenAPI validation finding on a live response (already secret-redacted).
public struct SpecValidationFindingResult: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { "\(pointer)|\(rule)|\(message)" }
    public var pointer: String
    public var rule: String
    public var message: String
    public var schemaPointer: String?

    public init(pointer: String, rule: String, message: String, schemaPointer: String? = nil) {
        self.pointer = pointer
        self.rule = rule
        self.message = message
        self.schemaPointer = schemaPointer
    }
}

/// OpenAPI validation summary for a single executed request.
public struct SpecValidationResult: Codable, Equatable, Sendable {
    public var operation: String
    public var matchesSpec: Bool
    public var matchedStatus: String?
    public var matchedMediaType: String?
    public var findings: [SpecValidationFindingResult]

    public init(
        operation: String,
        matchesSpec: Bool,
        matchedStatus: String? = nil,
        matchedMediaType: String? = nil,
        findings: [SpecValidationFindingResult] = []
    ) {
        self.operation = operation
        self.matchesSpec = matchesSpec
        self.matchedStatus = matchedStatus
        self.matchedMediaType = matchedMediaType
        self.findings = findings
    }
}

/// One `pm.test(...)` or `specly.test(...)` assertion result.
public struct ScriptTestResultItem: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { "\(name)|\(passed)|\(error ?? "")" }
    public var name: String
    public var passed: Bool
    public var error: String?

    public init(name: String, passed: Bool, error: String? = nil) {
        self.name = name
        self.passed = passed
        self.error = error
    }
}

/// One console log emitted by a pre-request or post-response script (secret-redacted).
public struct ScriptLogItem: Codable, Equatable, Hashable, Sendable {
    public var level: String
    public var message: String

    public init(level: String, message: String) {
        self.level = level
        self.message = message
    }
}

/// Combined pre-request and post-response script execution result for one request.
public struct ScriptRunResult: Codable, Equatable, Sendable {
    public var allPassed: Bool
    public var passedCount: Int
    public var failedCount: Int
    public var scriptError: String?
    public var tests: [ScriptTestResultItem]
    public var logs: [ScriptLogItem]
    public var durationMs: Double

    public init(
        allPassed: Bool,
        passedCount: Int,
        failedCount: Int,
        scriptError: String? = nil,
        tests: [ScriptTestResultItem] = [],
        logs: [ScriptLogItem] = [],
        durationMs: Double = 0
    ) {
        self.allPassed = allPassed
        self.passedCount = passedCount
        self.failedCount = failedCount
        self.scriptError = scriptError
        self.tests = tests
        self.logs = logs
        self.durationMs = durationMs
    }
}

/// Summary of one response capture rule applied after a request.
public struct CaptureSummaryItem: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var scope: String
    public var secret: Bool
    public var status: String

    public init(name: String, scope: String, secret: Bool, status: String) {
        self.name = name
        self.scope = scope
        self.secret = secret
        self.status = status
    }
}

/// Complete redacted result for one executed request inside a collection run.
public struct RequestRunResult: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var iteration: Int
    public var index: Int
    public var endpoint: String
    public var name: String
    public var folder: String
    public var method: String
    public var url: String
    public var passed: Bool
    public var status: Int?
    public var reason: String?
    public var httpVersion: String?
    public var durationMs: Int
    public var bodyBytes: Int
    public var bodyTruncated: Bool
    public var requestHeaders: [RedactedHeader]
    public var responseHeaders: [RedactedHeader]
    public var responseBodyPreview: String
    public var specValidation: SpecValidationResult?
    public var scripts: ScriptRunResult?
    public var captures: [CaptureSummaryItem]
    public var error: String?
    public var bugReportMarkdown: String?

    public init(
        id: String,
        iteration: Int,
        index: Int,
        endpoint: String,
        name: String,
        folder: String,
        method: String,
        url: String,
        passed: Bool,
        status: Int? = nil,
        reason: String? = nil,
        httpVersion: String? = nil,
        durationMs: Int = 0,
        bodyBytes: Int = 0,
        bodyTruncated: Bool = false,
        requestHeaders: [RedactedHeader] = [],
        responseHeaders: [RedactedHeader] = [],
        responseBodyPreview: String = "",
        specValidation: SpecValidationResult? = nil,
        scripts: ScriptRunResult? = nil,
        captures: [CaptureSummaryItem] = [],
        error: String? = nil,
        bugReportMarkdown: String? = nil
    ) {
        self.id = id
        self.iteration = iteration
        self.index = index
        self.endpoint = endpoint
        self.name = name
        self.folder = folder
        self.method = method
        self.url = url
        self.passed = passed
        self.status = status
        self.reason = reason
        self.httpVersion = httpVersion
        self.durationMs = durationMs
        self.bodyBytes = bodyBytes
        self.bodyTruncated = bodyTruncated
        self.requestHeaders = requestHeaders
        self.responseHeaders = responseHeaders
        self.responseBodyPreview = responseBodyPreview
        self.specValidation = specValidation
        self.scripts = scripts
        self.captures = captures
        self.error = error
        self.bugReportMarkdown = bugReportMarkdown
    }

    /// Human-readable reasons why this request failed (empty when `passed == true`).
    public var failureReasons: [String] {
        var reasons: [String] = []
        if let error, !error.isEmpty {
            reasons.append(error)
        }
        if let status, !(200...399).contains(status) {
            let reasonText = reason.map { $0.isEmpty ? "" : " \($0)" } ?? ""
            reasons.append("HTTP \(status)\(reasonText)")
        }
        if let spec = specValidation, !spec.matchesSpec {
            let count = spec.findings.count
            reasons.append("OpenAPI validation failed (\(count) finding\(count == 1 ? "" : "s"))")
        }
        if let scripts, !scripts.allPassed {
            if let scriptError = scripts.scriptError, !scriptError.isEmpty {
                reasons.append("Script error: \(scriptError)")
            }
            if scripts.failedCount > 0 {
                reasons.append("\(scripts.failedCount) script test\(scripts.failedCount == 1 ? "" : "s") failed")
            }
        }
        return reasons
    }
}

/// Aggregate KPI metrics for a collection run.
public struct CollectionRunSummary: Codable, Equatable, Sendable {
    public var totalRequests: Int
    public var passedRequests: Int
    public var failedRequests: Int
    public var totalIterations: Int
    public var completedIterations: Int
    public var totalSpecFindings: Int
    public var specMismatchedRequests: Int
    public var scriptTestsTotal: Int
    public var scriptTestsPassed: Int
    public var scriptTestsFailed: Int
    public var durationMs: Int
    public var cancelled: Bool
    public var stoppedEarly: Bool

    public var allPassed: Bool {
        !cancelled && failedRequests == 0
    }

    public init(
        totalRequests: Int,
        passedRequests: Int,
        failedRequests: Int,
        totalIterations: Int,
        completedIterations: Int,
        totalSpecFindings: Int,
        specMismatchedRequests: Int,
        scriptTestsTotal: Int,
        scriptTestsPassed: Int,
        scriptTestsFailed: Int,
        durationMs: Int,
        cancelled: Bool,
        stoppedEarly: Bool
    ) {
        self.totalRequests = totalRequests
        self.passedRequests = passedRequests
        self.failedRequests = failedRequests
        self.totalIterations = totalIterations
        self.completedIterations = completedIterations
        self.totalSpecFindings = totalSpecFindings
        self.specMismatchedRequests = specMismatchedRequests
        self.scriptTestsTotal = scriptTestsTotal
        self.scriptTestsPassed = scriptTestsPassed
        self.scriptTestsFailed = scriptTestsFailed
        self.durationMs = durationMs
        self.cancelled = cancelled
        self.stoppedEarly = stoppedEarly
    }
}

/// Complete redacted report produced at the end of a collection run (or on cancellation).
public struct CollectionRunReport: Codable, Equatable, Sendable {
    public var collectionName: String
    public var environment: String?
    public var identity: String?
    public var target: CollectionRunTarget
    public var startedAt: Date
    public var finishedAt: Date
    public var summary: CollectionRunSummary
    public var results: [RequestRunResult]

    public init(
        collectionName: String,
        environment: String?,
        identity: String?,
        target: CollectionRunTarget,
        startedAt: Date,
        finishedAt: Date,
        summary: CollectionRunSummary,
        results: [RequestRunResult]
    ) {
        self.collectionName = collectionName
        self.environment = environment
        self.identity = identity
        self.target = target
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.summary = summary
        self.results = results
    }
}

/// Real-time streaming events emitted during a collection run.
public enum CollectionRunEvent: Codable, Equatable, Sendable {
    case runStarted(
        collectionName: String,
        totalIterations: Int,
        requestsPerIteration: Int,
        environment: String?,
        identity: String?
    )
    case iterationStarted(
        iteration: Int,
        totalIterations: Int,
        dataVariables: [String: String]
    )
    case requestStarted(
        iteration: Int,
        index: Int,
        endpoint: String,
        method: String,
        name: String
    )
    case requestCompleted(RequestRunResult)
    case runFinished(CollectionRunReport)
    case runCancelled(CollectionRunReport)
}
