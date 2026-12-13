import Foundation
import SpeclyCore
import SpeclyScript

/// Aggregated script results from one send (pre-request + post-response), shown in `ResponsePane` and `ScriptResultsView`.
struct ScriptRunSummary: Sendable, Equatable {
    struct AppliedVariableChange: Sendable, Equatable, Identifiable {
        let id: String
        let phase: Script.Listen
        let scope: ScriptVariableScope
        let key: String
        let value: String?
        let redacted: Bool

        var scopePrefix: String {
            switch scope {
            case .environment: "env"
            case .collection: "collection"
            case .local: "local"
            }
        }

        var displayKey: String { "\(scopePrefix).\(key)" }

        var displayValue: String? {
            guard let value else { return nil }
            return redacted ? "••••••" : value
        }
    }

    struct TaggedLogEntry: Sendable, Equatable, Identifiable {
        let id: Int
        let phase: Script.Listen
        let level: ScriptLogEntry.Level
        let message: String
    }

    var prerequest: ScriptExecutionResult?
    var test: ScriptExecutionResult?
    var variableChanges: [AppliedVariableChange]
    var logs: [TaggedLogEntry]

    var tests: [ScriptTestResult] {
        (prerequest?.tests ?? []) + (test?.tests ?? [])
    }

    var passedCount: Int { tests.filter(\.passed).count }
    var failedCount: Int { tests.filter { !$0.passed }.count }
    var totalTests: Int { tests.count }

    var prerequestError: String? { prerequest?.scriptError }
    var testError: String? { test?.scriptError }
    var hasError: Bool { prerequestError != nil || testError != nil }

    var totalDurationMs: Double {
        (prerequest?.durationMs ?? 0) + (test?.durationMs ?? 0)
    }

    var hasOutput: Bool {
        !tests.isEmpty || !variableChanges.isEmpty || !logs.isEmpty || hasError
    }

    var pillTone: Tone {
        if hasError || failedCount > 0 { return .bad }
        if totalTests > 0 { return .ok }
        return .neutral
    }

    var pillText: String {
        if totalTests > 0 {
            if failedCount > 0 {
                return String(localized: "\(passedCount)/\(totalTests) passed · \(failedCount) failed")
            }
            if hasError {
                return String(localized: "\(passedCount)/\(totalTests) passed · error")
            }
            return String(localized: "\(passedCount)/\(totalTests) passed")
        }
        if hasError {
            return String(localized: "Script error")
        }
        return String(localized: "Ran in \(TimelinePhase.format(totalDurationMs))")
    }

    var tabBadgeCount: Int? {
        if failedCount > 0 { return failedCount }
        if totalTests > 0 { return totalTests }
        if hasError { return 1 }
        return nil
    }
}

// MARK: - AuthSettingsStore script storage & variable syncing

extension AuthSettingsStore {
    func scripts(forOperation id: String) -> [Script] {
        settings.operationScripts?[id] ?? []
    }

    func setScripts(_ scripts: [Script], forOperation id: String) {
        var all = settings.operationScripts ?? [:]
        all[id] = scripts.isEmpty ? nil : scripts
        settings.operationScripts = all.isEmpty ? nil : all
        save()
    }

    func script(forOperation id: String, listen: Script.Listen) -> Script? {
        scripts(forOperation: id).first { $0.listen == listen }
    }

    func upsertScript(_ script: Script?, forOperation id: String, listen: Script.Listen) {
        var list = scripts(forOperation: id)
        if let script, !script.exec.allSatisfy({ $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            if let idx = list.firstIndex(where: { $0.listen == listen }) {
                list[idx] = script
            } else {
                list.append(script)
            }
        } else {
            list.removeAll { $0.listen == listen }
        }
        setScripts(list, forOperation: id)
    }

    /// Returns enabled scripts in execution order: collection -> folder(s) -> request.
    func orderedScriptsForExecution(
        operation id: String,
        tag: String?,
        listen: Script.Listen,
        diskCollection: SpeclyCollection?,
        diskFolders: [SpeclyCore.Folder]?
    ) -> [Script] {
        var ordered: [Script] = []

        // 1. Collection-level scripts
        let collectionScripts = diskCollection?.scripts ?? settings.apiScripts ?? []
        ordered.append(contentsOf: collectionScripts.filter { $0.listen == listen && $0.enabled })

        // 2. Folder-level scripts (outermost -> innermost for disk collections, else tag scripts)
        if let diskFolders {
            for folder in diskFolders {
                ordered.append(contentsOf: folder.scripts.filter { $0.listen == listen && $0.enabled })
            }
        } else if let tag, let tagScripts = settings.tagScripts?[tag] {
            ordered.append(contentsOf: tagScripts.filter { $0.listen == listen && $0.enabled })
        }

        // 3. Request-level scripts
        ordered.append(contentsOf: scripts(forOperation: id).filter { $0.listen == listen && $0.enabled })
        return ordered
    }

    /// Counts enabled inherited scripts (collection + folder) for a given phase, for UI hints.
    func inheritedEnabledScriptCount(
        tag: String?,
        listen: Script.Listen,
        diskCollection: SpeclyCollection?,
        diskFolders: [SpeclyCore.Folder]?
    ) -> Int {
        var count = (diskCollection?.scripts ?? settings.apiScripts ?? [])
            .filter { $0.listen == listen && $0.enabled }.count
        if let diskFolders {
            for folder in diskFolders {
                count += folder.scripts.filter { $0.listen == listen && $0.enabled }.count
            }
        } else if let tag, let tagScripts = settings.tagScripts?[tag] {
            count += tagScripts.filter { $0.listen == listen && $0.enabled }.count
        }
        return count
    }

    /// Builds variable dictionaries for `ScriptContext` from the current active scopes.
    func scriptVariableSnapshots(
        environment envName: String,
        run: RunVariables,
        operation id: String,
        tag: String?
    ) -> (environment: [String: String], collection: [String: String], local: [String: String]) {
        var envMap: [String: String] = [:]
        for v in variables(.server, environment: envName) {
            envMap[v.name] = value(of: v, level: .server, environment: envName)
        }

        var colMap: [String: String] = [:]
        for v in variables(.api, environment: envName) {
            colMap[v.name] = v.value ?? ""
        }

        var localMap: [String: String] = [:]
        if let tag {
            for v in variables(.category(tag), environment: envName) {
                localMap[v.name] = v.value ?? ""
            }
        }
        for v in variables(.request(id), environment: envName) {
            localMap[v.name] = v.value ?? ""
        }
        for (k, val) in run.values {
            localMap[k] = val.value
        }
        return (envMap, colMap, localMap)
    }

    /// Applies variable changes emitted by a script to the active environment, collection, or session run scope.
    func applyScriptVariableChanges(
        _ changes: [ScriptVariableChange],
        phase: Script.Listen,
        environment envName: String,
        run: inout RunVariables
    ) -> [ScriptRunSummary.AppliedVariableChange] {
        var applied: [ScriptRunSummary.AppliedVariableChange] = []
        for (index, change) in changes.enumerated() {
            let existingIsSecret = variables(.server, environment: envName)
                .first(where: { $0.name == change.key })?.secret ?? false
            let isSecret = existingIsSecret || ScriptSecretRedaction.isSecretLike(change.key)

            switch change.scope {
            case .environment:
                if let val = change.value {
                    putVariable(change.key, value: val, secret: isSecret, level: .server, environment: envName)
                    // Clear any stale run-scope value of the same name so the updated env value takes effect.
                    run.remove(change.key)
                } else {
                    removeVariable(change.key, level: .server, environment: envName)
                }
            case .collection:
                if let val = change.value {
                    putVariable(change.key, value: val, secret: false, level: .api, environment: envName)
                } else {
                    removeVariable(change.key, level: .api, environment: envName)
                }
            case .local:
                if let val = change.value {
                    run.set(val, for: change.key, secret: isSecret)
                } else {
                    run.remove(change.key)
                }
            }

            applied.append(
                ScriptRunSummary.AppliedVariableChange(
                    id: "\(phase.rawValue)-\(index)-\(change.scope.rawValue)-\(change.key)",
                    phase: phase,
                    scope: change.scope,
                    key: change.key,
                    value: change.value,
                    redacted: isSecret
                )
            )
        }
        return applied
    }
}

// MARK: - AppModel script execution & editor helpers

@MainActor
extension AppModel {
    /// Scripts attached directly to the currently selected request.
    var currentScripts: [Script] {
        get { authStore?.scripts(forOperation: selectedRequestID) ?? [] }
        set { authStore?.setScripts(newValue, forOperation: selectedRequestID) }
    }

    /// The selected request's script for a specific phase (`prerequest` or `test`), if any.
    func currentScript(for listen: Script.Listen) -> Script? {
        authStore?.script(forOperation: selectedRequestID, listen: listen)
    }

    /// Updates or removes the selected request's script for a specific phase.
    func updateCurrentScript(_ script: Script?, for listen: Script.Listen) {
        authStore?.upsertScript(script, forOperation: selectedRequestID, listen: listen)
    }

    /// Number of enabled scripts on the current request (for the Scripts tab badge).
    var currentEnabledScriptCount: Int {
        currentScripts.filter {
            $0.enabled && !$0.exec.allSatisfy { line in line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }.count
    }

    /// True if the current request has any disabled script with code (e.g. imported from Postman).
    var currentRequestHasDisabledScripts: Bool {
        currentScripts.contains {
            !$0.enabled && !$0.exec.allSatisfy { line in line.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        }
    }

    /// Count of enabled collection/folder scripts that also apply to the selected request for `listen`.
    func inheritedEnabledScriptCount(for listen: Script.Listen) -> Int {
        guard let authStore else { return 0 }
        let diskEntry = diskStore?.request(id: selectedRequestID)
        return authStore.inheritedEnabledScriptCount(
            tag: currentTag,
            listen: listen,
            diskCollection: diskStore?.collection,
            diskFolders: diskEntry?.folders
        )
    }

    /// Step 1 of the live send pipeline: runs enabled `prerequest` scripts (collection -> folder -> request),
    /// applies variable changes to `authStore` / `runVariables`, and returns the result + applied changes.
    func runPrerequestScripts(
        for operationID: String,
        initialRequest: ResolvedRequest
    ) async -> (result: ScriptExecutionResult?, appliedChanges: [ScriptRunSummary.AppliedVariableChange]) {
        guard let authStore else { return (nil, []) }
        let diskEntry = diskStore?.request(id: operationID)
        let scripts = authStore.orderedScriptsForExecution(
            operation: operationID,
            tag: currentTag,
            listen: .prerequest,
            diskCollection: diskStore?.collection,
            diskFolders: diskEntry?.folders
        )
        guard !scripts.isEmpty else { return (nil, []) }

        let snapshots = authStore.scriptVariableSnapshots(
            environment: baseURL,
            run: runVariables,
            operation: operationID,
            tag: currentTag
        )
        let context = ScriptContext(
            phase: .prerequest,
            environment: snapshots.environment,
            collectionVariables: snapshots.collection,
            localVariables: snapshots.local,
            request: ScriptRequestSnapshot(resolved: initialRequest)
        )
        let runner = scriptRunner
        let result = await runner.runAll(scripts, context: context)
        let applied = authStore.applyScriptVariableChanges(
            result.variableChanges,
            phase: .prerequest,
            environment: baseURL,
            run: &runVariables
        )
        return (result, applied)
    }

    /// Step 3 of the live send pipeline: runs enabled `test` scripts (collection -> folder -> request),
    /// applies variable changes, and builds the combined `ScriptRunSummary` for `ResponsePane`.
    func runPostResponseScripts(
        for operationID: String,
        record: ResponseRecord,
        prerequestResult: ScriptExecutionResult?,
        prerequestChanges: [ScriptRunSummary.AppliedVariableChange]
    ) async -> ScriptRunSummary? {
        guard let authStore else { return nil }
        let diskEntry = diskStore?.request(id: operationID)
        let scripts = authStore.orderedScriptsForExecution(
            operation: operationID,
            tag: currentTag,
            listen: .test,
            diskCollection: diskStore?.collection,
            diskFolders: diskEntry?.folders
        )

        var testResult: ScriptExecutionResult? = nil
        var testChanges: [ScriptRunSummary.AppliedVariableChange] = []

        if !scripts.isEmpty {
            let snapshots = authStore.scriptVariableSnapshots(
                environment: baseURL,
                run: runVariables,
                operation: operationID,
                tag: currentTag
            )
            let context = ScriptContext(
                phase: .test,
                environment: snapshots.environment,
                collectionVariables: snapshots.collection,
                localVariables: snapshots.local,
                request: ScriptRequestSnapshot(sent: record.sent),
                response: ScriptResponseSnapshot(record: record)
            )
            let runner = scriptRunner
            let outcome = await runner.runAll(scripts, context: context)
            testResult = outcome
            testChanges = authStore.applyScriptVariableChanges(
                outcome.variableChanges,
                phase: .test,
                environment: baseURL,
                run: &runVariables
            )
        }

        guard prerequestResult != nil || testResult != nil else { return nil }

        var taggedLogs: [ScriptRunSummary.TaggedLogEntry] = []
        var idx = 0
        for entry in prerequestResult?.logs ?? [] {
            taggedLogs.append(.init(id: idx, phase: .prerequest, level: entry.level, message: entry.message))
            idx += 1
        }
        for entry in testResult?.logs ?? [] {
            taggedLogs.append(.init(id: idx, phase: .test, level: entry.level, message: entry.message))
            idx += 1
        }

        let summary = ScriptRunSummary(
            prerequest: prerequestResult,
            test: testResult,
            variableChanges: prerequestChanges + testChanges,
            logs: taggedLogs
        )
        scriptRuns[operationID] = summary
        return summary
    }
}
