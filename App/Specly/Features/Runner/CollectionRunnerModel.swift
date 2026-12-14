import AppKit
import Foundation
import Observation
import SpeclyCore
import SpeclyHTTP
import SpeclyOpenAPI
import SpeclyRunner
import SpeclyScript
import UniformTypeIdentifiers

/// Drives the native macOS Collection Runner window, streaming live `CollectionRunEvent`s from
/// `SpeclyRunner.CollectionRunner` (or simulating a run in `--mock` mode).
@MainActor
@Observable
final class CollectionRunnerModel {
    enum InspectorTab: String, CaseIterable, Hashable {
        case checks
        case response
        case headers

        var title: String {
            switch self {
            case .checks: String(localized: "Checks")
            case .response: String(localized: "Response")
            case .headers: String(localized: "Headers")
            }
        }
    }

    struct FolderOption: Identifiable, Hashable {
        let id: String
        let label: String
    }

    let appModel: AppModel

    // MARK: Configuration

    /// Empty string means All Requests; otherwise a folder path.
    var selectedFolder: String = ""
    /// Selected environment name (or server base URL in OpenAPI-only live mode).
    var selectedEnvironment: String = "" {
        didSet {
            guard oldValue != selectedEnvironment else { return }
            syncIdentitySelection()
        }
    }
    /// Selected identity (`as`) name; empty string means none / default.
    var selectedIdentity: String = ""
    var iterations: Int = 1
    var delayMs: Int = 0
    var stopOnFailure: Bool = false
    var allowProductionWrites: Bool = false
    var dataFileURL: URL?
    var dataRows: [[String: String]] = []
    var dataFileError: String?

    // MARK: Live run state

    var isRunning: Bool = false
    var totalExpected: Int = 0
    var completedCount: Int = 0
    var passedCount: Int = 0
    var failedCount: Int = 0
    var specMismatchCount: Int = 0
    var scriptTestsPassed: Int = 0
    var scriptTestsTotal: Int = 0
    var durationMs: Int = 0
    var currentStatusText: String = ""
    var results: [RequestRunResult] = []
    var selectedResultID: String?
    var inspectorTab: InspectorTab = .checks
    var finalReport: CollectionRunReport?
    var errorMessage: String?
    var copiedNotice: String?

    @ObservationIgnored private var activeHandle: CollectionRunHandle?
    @ObservationIgnored private var runTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?

    init(appModel: AppModel, initialFolder: String? = nil) {
        self.appModel = appModel
        reloadOptions(initialFolder: initialFolder)
    }

    // MARK: Derived workspace metadata

    var collectionTitle: String {
        if !appModel.isLive { return MockData.collectionName }
        if let disk = appModel.diskStore { return disk.collection.name }
        return appModel.live?.title ?? String(localized: "Collection")
    }

    var hasRunnableWorkspace: Bool {
        if !appModel.isLive { return true }
        return appModel.diskStore != nil || appModel.live != nil
    }

    var folderOptions: [FolderOption] {
        var out: [FolderOption] = [FolderOption(id: "", label: String(localized: "All Requests"))]
        if !appModel.isLive {
            for group in appModel.groups where !group.tag.isEmpty {
                out.append(FolderOption(id: group.tag, label: group.tag))
            }
            return out
        }
        if let disk = appModel.diskStore {
            for path in disk.folderPaths {
                out.append(FolderOption(id: path, label: path))
            }
            return out
        }
        if let live = appModel.live {
            for group in live.groups where !group.tag.isEmpty {
                out.append(FolderOption(id: group.tag, label: group.tag))
            }
        }
        return out
    }

    var environmentOptions: [String] {
        if !appModel.isLive {
            return MockData.environments.map(\.name)
        }
        if let disk = appModel.diskStore {
            return disk.collection.environments.map(\.name)
        }
        return appModel.live?.baseURLs ?? []
    }

    var identityOptions: [String] {
        if !appModel.isLive {
            return MockData.identities.map(\.name)
        }
        if let disk = appModel.diskStore {
            let env = disk.collection.environment(named: selectedEnvironment) ?? disk.collection.environments.first
            return env?.identities.map(\.name) ?? []
        }
        if let store = appModel.authStore {
            let envName = selectedEnvironment.isEmpty ? appModel.baseURL : selectedEnvironment
            return store.environment(envName).identities.map(\.name)
        }
        return []
    }

    var selectedResult: RequestRunResult? {
        guard let id = selectedResultID else { return nil }
        return results.first { $0.id == id }
    }

    var progressFraction: Double {
        guard totalExpected > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completedCount) / Double(totalExpected)))
    }

    var canExport: Bool {
        !results.isEmpty && !isRunning
    }

    var isProductionEnvironment: Bool {
        if selectedEnvironment.lowercased().contains("prod") { return true }
        if !selectedEnvironment.isEmpty, selectedEnvironment.contains("://") {
            return ProductionWriteGuard.classify(environmentName: nil, url: selectedEnvironment) == .production
        }
        return false
    }

    // MARK: Setup and refresh

    func reloadOptions(initialFolder: String? = nil) {
        if let initialFolder {
            let normalized = Self.normalizeFolderPath(initialFolder)
            if folderOptions.contains(where: { $0.id == normalized }) {
                selectedFolder = normalized
            } else if folderOptions.contains(where: { $0.id == initialFolder }) {
                selectedFolder = initialFolder
            } else {
                selectedFolder = ""
            }
        } else if !folderOptions.contains(where: { $0.id == selectedFolder }) {
            selectedFolder = ""
        }

        let envs = environmentOptions
        if !envs.contains(selectedEnvironment) {
            if !appModel.isLive {
                selectedEnvironment = appModel.environment.name
            } else if envs.contains(appModel.baseURL) {
                selectedEnvironment = appModel.baseURL
            } else {
                selectedEnvironment = envs.first ?? ""
            }
        }
        syncIdentitySelection()
    }

    private func syncIdentitySelection() {
        let ids = identityOptions
        if !selectedIdentity.isEmpty && ids.contains(selectedIdentity) {
            return
        }
        if !appModel.isLive {
            selectedIdentity = appModel.identity.name
            return
        }
        if let disk = appModel.diskStore,
           let env = disk.collection.environment(named: selectedEnvironment),
           let def = env.defaultIdentity,
           ids.contains(def)
        {
            selectedIdentity = def
            return
        }
        if let store = appModel.authStore {
            let envName = selectedEnvironment.isEmpty ? appModel.baseURL : selectedEnvironment
            if let def = store.environment(envName).defaultIdentity, ids.contains(def) {
                selectedIdentity = def
                return
            }
        }
        selectedIdentity = ""
    }

    // MARK: Data file selection

    func chooseDataFile() {
        let panel = NSOpenPanel()
        panel.title = String(localized: "Choose CSV or JSON Data File")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadDataFile(url)
    }

    func loadDataFile(_ url: URL) {
        do {
            let rows = try RunnerDataLoader.load(from: url)
            dataFileURL = url
            dataRows = rows
            dataFileError = nil
            iterations = max(1, rows.count)
        } catch {
            dataFileError = error.localizedDescription
        }
    }

    func clearDataFile() {
        dataFileURL = nil
        dataRows = []
        dataFileError = nil
    }

    // MARK: Execution

    func toggleRun() {
        if isRunning {
            stop()
        } else {
            start()
        }
    }

    func stop() {
        activeHandle?.cancel()
        runTask?.cancel()
    }

    func start() {
        guard !isRunning else { return }
        errorMessage = nil
        finalReport = nil
        results = []
        selectedResultID = nil
        completedCount = 0
        passedCount = 0
        failedCount = 0
        specMismatchCount = 0
        scriptTestsPassed = 0
        scriptTestsTotal = 0
        durationMs = 0
        totalExpected = 0
        currentStatusText = String(localized: "Preparing run…")

        if !appModel.isLive {
            startMockRun()
            return
        }

        guard let payload = buildLivePayload() else {
            errorMessage = String(localized: "Open a collection folder or API server before running.")
            return
        }

        let target: CollectionRunTarget = selectedFolder.isEmpty ? .all : .folder(selectedFolder)
        let options = CollectionRunOptions(
            target: target,
            environment: selectedEnvironment.isEmpty ? nil : selectedEnvironment,
            identity: selectedIdentity.isEmpty ? nil : selectedIdentity,
            iterations: max(1, iterations),
            delayMs: max(0, delayMs),
            stopOnFailure: stopOnFailure,
            runScripts: true,
            validateSpec: true,
            allowProductionWrites: allowProductionWrites,
            dataRows: dataRows,
            fileRootPath: payload.fileRootPath
        )

        isRunning = true
        let runner = CollectionRunner(
            transport: NIOHTTPTransport(),
            secrets: appModel.secrets,
            scriptRunner: appModel.scriptRunner
        )
        let initialRunVars = appModel.runVariables

        runTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let handle = try await runner.startRun(
                    collection: payload.collection,
                    parsedSpec: payload.parsedSpec,
                    baseURLs: payload.baseURLs,
                    options: options,
                    initialRunVariables: initialRunVars
                )
                self.activeHandle = handle

                for await event in handle.events {
                    self.apply(event: event)
                }

                let final = await handle.report()
                self.finalReport = final
                self.syncCounters(from: final.summary)
                self.isRunning = false
                self.activeHandle = nil
            } catch {
                self.errorMessage = error.localizedDescription
                self.currentStatusText = ""
                self.isRunning = false
                self.activeHandle = nil
            }
        }
    }

    private func apply(event: CollectionRunEvent) {
        switch event {
        case let .runStarted(_, totalIterations, requestsPerIteration, _, _):
            totalExpected = totalIterations * requestsPerIteration
            currentStatusText = String(localized: "Running \(totalExpected) request\(totalExpected == 1 ? "" : "s")…")

        case let .iterationStarted(iteration, totalIterations, _):
            if totalIterations > 1 {
                currentStatusText = String(localized: "Iteration \(iteration) of \(totalIterations)")
            }

        case let .requestStarted(_, _, endpoint, method, _):
            currentStatusText = "\(method) \(endpoint)"

        case .requestCompleted(let result):
            results.append(result)
            completedCount = results.count
            if result.passed {
                passedCount += 1
            } else {
                failedCount += 1
            }
            if let spec = result.specValidation {
                specMismatchCount += spec.findings.count
            }
            if let scripts = result.scripts {
                scriptTestsTotal += scripts.tests.count
                scriptTestsPassed += scripts.passedCount
            }
            durationMs += result.durationMs
            if selectedResultID == nil {
                selectedResultID = result.id
            }

        case .runFinished(let report):
            finalReport = report
            syncCounters(from: report.summary)
            currentStatusText = report.summary.allPassed
                ? String(localized: "Completed")
                : String(localized: "Completed with failures")

        case .runCancelled(let report):
            finalReport = report
            syncCounters(from: report.summary)
            currentStatusText = String(localized: "Cancelled")
        }
    }

    private func syncCounters(from summary: CollectionRunSummary) {
        completedCount = summary.totalRequests
        passedCount = summary.passedRequests
        failedCount = summary.failedRequests
        specMismatchCount = summary.totalSpecFindings
        scriptTestsTotal = summary.scriptTestsTotal
        scriptTestsPassed = summary.scriptTestsPassed
        durationMs = summary.durationMs
    }

    // MARK: Export and Copy

    func copyMarkdownSummary() {
        guard let report = effectiveReport else { return }
        copyToPasteboard(report.markdown(), notice: String(localized: "Copied Markdown summary"))
    }

    func copyForAI(_ result: RequestRunResult) {
        let markdown: String
        if let existing = result.bugReportMarkdown, !existing.isEmpty {
            markdown = existing
        } else {
            let report = BugReportExport.Report(
                method: result.method,
                url: result.url,
                statusCode: result.status ?? 0,
                statusText: result.reason ?? (result.error ?? ""),
                durationMs: result.durationMs,
                httpVersion: result.httpVersion,
                checkedAgainst: result.specValidation?.operation,
                findings: (result.specValidation?.findings ?? []).map {
                    BugReportExport.Finding(field: $0.pointer, message: $0.message)
                },
                requestHeaders: result.requestHeaders.map { HTTPHeader($0.name, $0.value) },
                responseHeaders: result.responseHeaders.map { HTTPHeader($0.name, $0.value) },
                responseBody: result.responseBodyPreview.isEmpty ? nil : result.responseBodyPreview,
                responseBodyByteCount: result.bodyBytes
            )
            markdown = BugReportExport.markdown(report)
        }
        copyToPasteboard(markdown, notice: String(localized: "Copied for AI"))
    }

    func exportJUnitXML() {
        guard let report = effectiveReport else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "Export JUnit XML")
        panel.nameFieldStringValue = "\(sanitizedFileStem)-junit.xml"
        panel.allowedContentTypes = [.xml]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(report.junitXML().utf8).write(to: url)
            flashNotice(String(localized: "Exported JUnit XML"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func exportJSON() {
        guard let report = effectiveReport else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "Export JSON Report")
        panel.nameFieldStringValue = "\(sanitizedFileStem)-report.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let json = try report.jsonString(prettyPrinted: true)
            try Data((json + "\n").utf8).write(to: url)
            flashNotice(String(localized: "Exported JSON report"))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private var effectiveReport: CollectionRunReport? {
        if let finalReport { return finalReport }
        guard !results.isEmpty else { return nil }
        let target: CollectionRunTarget = selectedFolder.isEmpty ? .all : .folder(selectedFolder)
        let summary = CollectionRunSummary(
            totalRequests: results.count,
            passedRequests: passedCount,
            failedRequests: failedCount,
            totalIterations: max(1, iterations),
            completedIterations: max(1, iterations),
            totalSpecFindings: specMismatchCount,
            specMismatchedRequests: results.filter { $0.specValidation?.matchesSpec == false }.count,
            scriptTestsTotal: scriptTestsTotal,
            scriptTestsPassed: scriptTestsPassed,
            scriptTestsFailed: max(0, scriptTestsTotal - scriptTestsPassed),
            durationMs: durationMs,
            cancelled: false,
            stoppedEarly: false
        )
        return CollectionRunReport(
            collectionName: collectionTitle,
            environment: selectedEnvironment.isEmpty ? nil : selectedEnvironment,
            identity: selectedIdentity.isEmpty ? nil : selectedIdentity,
            target: target,
            startedAt: Date(),
            finishedAt: Date(),
            summary: summary,
            results: results
        )
    }

    private var sanitizedFileStem: String {
        let raw = collectionTitle.lowercased()
            .replacingOccurrences(of: " ", with: "-")
            .filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        return raw.isEmpty ? "specly-run" : raw
    }

    private func copyToPasteboard(_ text: String, notice: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        flashNotice(notice)
    }

    private func flashNotice(_ message: String) {
        noticeTask?.cancel()
        copiedNotice = message
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.copiedNotice = nil
        }
    }

    // MARK: Building live collection payload

    private struct LivePayload {
        var collection: SpeclyCollection
        var parsedSpec: ParsedSpec?
        var baseURLs: [String]
        var fileRootPath: String?
    }

    private func buildLivePayload() -> LivePayload? {
        if let disk = appModel.diskStore {
            let parsed = (appModel.live?.hasSpec == true) ? appModel.live?.parsed : nil
            let baseURLs: [String]
            if let parsed, let specURL = appModel.live?.specURL {
                baseURLs = OpenAPIOperationMatcher.deriveBaseURLs(servers: parsed.spec.servers, specURL: specURL)
            } else {
                baseURLs = []
            }
            return LivePayload(
                collection: disk.collection,
                parsedSpec: parsed,
                baseURLs: baseURLs,
                fileRootPath: disk.rootURL.path
            )
        }

        guard let live = appModel.live else { return nil }
        let store = appModel.authStore
        var items: [CollectionItem] = []

        for group in live.groups {
            var groupRequests: [CollectionItem] = []
            for item in group.items {
                let req = buildRequest(for: item, live: live, store: store)
                groupRequests.append(.request(req))
            }
            if group.tag.isEmpty {
                items.append(contentsOf: groupRequests)
            } else {
                let folder = Folder(
                    name: group.tag,
                    variables: store?.settings.tagVariables?[group.tag] ?? [],
                    auth: store?.settings.tags[group.tag] ?? .inherit,
                    items: groupRequests,
                    scripts: store?.settings.tagScripts?[group.tag] ?? []
                )
                items.append(.folder(folder))
            }
        }

        let environments: [SpeclyCore.Environment] = live.baseURLs.map { url in
            let liveEnv = store?.environment(url)
            var vars = liveEnv?.variables ?? []
            if !vars.contains(where: { $0.name == "baseUrl" }) {
                vars.insert(EnvironmentVariable(name: "baseUrl", value: url), at: 0)
            }
            return SpeclyCore.Environment(
                name: url,
                variables: vars,
                identities: liveEnv?.identities ?? [],
                defaultIdentity: liveEnv?.defaultIdentity
            )
        }

        let collection = SpeclyCollection(
            id: store?.sourceID ?? live.specURL.absoluteString,
            name: live.title,
            variables: store?.settings.apiVariables ?? [],
            auth: store?.settings.api ?? .none,
            items: items,
            environments: environments,
            scripts: store?.settings.apiScripts ?? []
        )

        return LivePayload(
            collection: collection,
            parsedSpec: live.hasSpec ? live.parsed : nil,
            baseURLs: live.baseURLs,
            fileRootPath: nil
        )
    }

    private func buildRequest(for item: RequestItem, live: LiveAPI, store: AuthSettingsStore?) -> Request {
        let draft = appModel.drafts[item.id]
        let op = live.operations[item.id]
        let method = (draft?.method ?? item.method.rawValue).uppercased()
        let pathTemplate = draft?.pathTemplate ?? op?.path ?? item.path
        let rawURL = pathTemplate.contains("://") ? pathTemplate : "{{baseUrl}}\(pathTemplate.hasPrefix("/") ? pathTemplate : "/" + pathTemplate)"

        var queryParams: [SpeclyCore.Parameter] = []
        var headerParams: [SpeclyCore.Parameter] = []
        var resolvedPathURL = rawURL
        if let draft {
            for p in draft.params where p.enabled {
                switch p.location {
                case .query:
                    queryParams.append(SpeclyCore.Parameter(name: p.name, value: p.value, enabled: true))
                case .header:
                    headerParams.append(SpeclyCore.Parameter(name: p.name, value: p.value, enabled: true))
                case .path:
                    if !p.value.isEmpty {
                        resolvedPathURL = resolvedPathURL.replacingOccurrences(of: "{\(p.name)}", with: p.value)
                    }
                case .cookie:
                    break
                }
            }
        }

        var body: Body = .none
        if let draft {
            switch draft.bodyKind {
            case .none:
                body = .none
            case .text:
                let trimmed = draft.body.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    if draft.bodyMediaType?.contains("json") == true || trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
                        body = .json(draft.body)
                    } else {
                        body = .raw(content: draft.body, contentType: draft.bodyMediaType ?? "text/plain")
                    }
                }
            case .file:
                if !draft.filePath.isEmpty {
                    body = .file(path: draft.filePath, contentType: draft.fileContentType.isEmpty ? nil : draft.fileContentType)
                }
            case .graphql:
                body = .graphql(query: draft.graphqlQuery, variables: draft.graphqlVariables.isEmpty ? nil : draft.graphqlVariables, operationName: draft.graphqlOperationName)
            case .multipart:
                body = .multipart(draft.parts.filter(\.enabled).map(\.sendPart))
            case .form:
                let fields = draft.parts.filter(\.enabled).map {
                    SpeclyCore.Parameter(name: $0.name, value: $0.value, enabled: true)
                }
                body = .formURLEncoded(fields)
            }
        }

        return Request(
            name: item.title ?? item.id,
            method: method,
            url: resolvedPathURL,
            query: queryParams,
            headers: headerParams,
            auth: store?.settings.operations[item.id] ?? .inherit,
            body: body,
            variables: store?.settings.operationVariables?[item.id] ?? [],
            captures: store?.settings.captures?[item.id] ?? [],
            scripts: store?.settings.operationScripts?[item.id] ?? []
        )
    }

    // MARK: Mock simulation (for --mock --show-runner)

    private func startMockRun() {
        let groupsToRun = selectedFolder.isEmpty
            ? appModel.groups
            : appModel.groups.filter { $0.tag == selectedFolder }
        let items = groupsToRun.flatMap { group in
            group.items.map { (group.tag, $0) }
        }
        guard !items.isEmpty else {
            errorMessage = String(localized: "No requests matched the selected scope.")
            return
        }

        isRunning = true
        let totalIters = max(1, iterations)
        totalExpected = items.count * totalIters
        let startedAt = Date()

        runTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var cancelled = false
            var stopped = false

            outer: for iter in 1...totalIters {
                for (idx, pair) in items.enumerated() {
                    if Task.isCancelled {
                        cancelled = true
                        break outer
                    }
                    let (tag, item) = pair
                    let endpoint = tag.isEmpty ? item.path : "\(tag)/\(item.id)"
                    self.currentStatusText = "\(item.method.rawValue) \(item.path)"
                    try? await Task.sleep(for: .milliseconds(90))
                    if Task.isCancelled {
                        cancelled = true
                        break outer
                    }

                    let isDrifting = item.id == "getUser"
                    let specFindings = isDrifting
                        ? [
                            SpecValidationFindingResult(pointer: "/plan", rule: "enum", message: "Value 'pro_trial' is not in allowed enum [free, pro, enterprise]"),
                            SpecValidationFindingResult(pointer: "/created_at", rule: "type", message: "Expected string (date-time), received integer"),
                        ]
                        : []
                    let specVal = SpecValidationResult(
                        operation: "\(item.method.rawValue) \(item.path)",
                        matchesSpec: specFindings.isEmpty,
                        matchedStatus: "200",
                        matchedMediaType: "application/json",
                        findings: specFindings
                    )
                    let tests = [
                        ScriptTestResultItem(name: "Status code is 2xx", passed: true),
                        ScriptTestResultItem(
                            name: "Response matches expected schema",
                            passed: !isDrifting,
                            error: isDrifting ? "Expected plan to be one of free, pro, enterprise" : nil
                        ),
                    ]
                    let scriptRes = ScriptRunResult(
                        allPassed: !isDrifting,
                        passedCount: isDrifting ? 1 : 2,
                        failedCount: isDrifting ? 1 : 0,
                        tests: tests,
                        durationMs: 3.2
                    )
                    let dur = 42 + (idx * 17) % 85
                    let body = isDrifting
                        ? #"{"id":"usr_42","email":"ada@specly.dev","plan":"pro_trial","created_at":1710000000}"#
                        : #"{"ok":true,"endpoint":"\#(item.path)"}"#

                    let result = RequestRunResult(
                        id: "\(iter)-\(idx)-\(endpoint)",
                        iteration: iter,
                        index: idx,
                        endpoint: item.path,
                        name: item.title ?? item.path,
                        folder: tag,
                        method: item.method.rawValue,
                        url: "https://\(MockData.serverURL)\(item.path)",
                        passed: !isDrifting,
                        status: 200,
                        reason: "OK",
                        httpVersion: "HTTP/2",
                        durationMs: dur,
                        bodyBytes: body.utf8.count,
                        requestHeaders: [
                            RedactedHeader(name: "Accept", value: "application/json"),
                            RedactedHeader(name: "Authorization", value: "Bearer {{apiToken}}"),
                        ],
                        responseHeaders: [
                            RedactedHeader(name: "Content-Type", value: "application/json"),
                        ],
                        responseBodyPreview: body,
                        specValidation: specVal,
                        scripts: scriptRes
                    )
                    self.apply(event: .requestCompleted(result))
                    if !result.passed && self.stopOnFailure {
                        stopped = true
                        break outer
                    }
                }
            }

            let summary = CollectionRunSummary(
                totalRequests: self.results.count,
                passedRequests: self.passedCount,
                failedRequests: self.failedCount,
                totalIterations: totalIters,
                completedIterations: cancelled ? max(0, totalIters - 1) : totalIters,
                totalSpecFindings: self.specMismatchCount,
                specMismatchedRequests: self.results.filter { $0.specValidation?.matchesSpec == false }.count,
                scriptTestsTotal: self.scriptTestsTotal,
                scriptTestsPassed: self.scriptTestsPassed,
                scriptTestsFailed: max(0, self.scriptTestsTotal - self.scriptTestsPassed),
                durationMs: self.durationMs,
                cancelled: cancelled,
                stoppedEarly: stopped
            )
            let report = CollectionRunReport(
                collectionName: self.collectionTitle,
                environment: self.selectedEnvironment.isEmpty ? nil : self.selectedEnvironment,
                identity: self.selectedIdentity.isEmpty ? nil : self.selectedIdentity,
                target: self.selectedFolder.isEmpty ? .all : .folder(self.selectedFolder),
                startedAt: startedAt,
                finishedAt: Date(),
                summary: summary,
                results: self.results
            )
            self.finalReport = report
            self.currentStatusText = cancelled
                ? String(localized: "Cancelled")
                : (summary.allPassed ? String(localized: "Completed") : String(localized: "Completed with failures"))
            self.isRunning = false
        }
    }

    static func normalizeFolderPath(_ raw: String) -> String {
        raw.replacingOccurrences(of: " / ", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
