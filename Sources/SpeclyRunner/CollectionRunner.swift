import Foundation
import SpeclyAuth
import SpeclyCore
import SpeclyHTTP
import SpeclyOpenAPI
import SpeclyScript

/// Loaded collection directory with its optional linked OpenAPI spec and derived server base URLs.
public struct LoadedCollection: Sendable {
    public var rootDirectory: URL
    public var collection: SpeclyCollection
    public var parsedSpec: ParsedSpec?
    public var baseURLs: [String]

    public init(
        rootDirectory: URL,
        collection: SpeclyCollection,
        parsedSpec: ParsedSpec? = nil,
        baseURLs: [String] = []
    ) {
        self.rootDirectory = rootDirectory
        self.collection = collection
        self.parsedSpec = parsedSpec
        self.baseURLs = baseURLs
    }
}

/// Loads a Specly collection folder from disk and optionally resolves its linked OpenAPI specification.
public enum CollectionLoader: Sendable {
    public static func load(
        at path: String,
        transport: any HTTPTransport = NIOHTTPTransport()
    ) async throws -> LoadedCollection {
        let expanded = (path as NSString).expandingTildeInPath
        let url = URL(fileURLWithPath: expanded).standardizedFileURL
        return try await load(at: url, transport: transport)
    }

    public static func load(
        at rootURL: URL,
        transport: any HTTPTransport = NIOHTTPTransport()
    ) async throws -> LoadedCollection {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: rootURL.path, isDirectory: &isDir) else {
            throw CollectionRunnerError.collectionLoadFailed("Path does not exist: \(rootURL.path)")
        }

        let directory: URL
        if isDir.boolValue {
            directory = rootURL
        } else if rootURL.lastPathComponent.lowercased() == "collection.yaml" {
            directory = rootURL.deletingLastPathComponent()
        } else {
            throw CollectionRunnerError.collectionLoadFailed("Expected a collection directory or collection.yaml file, got '\(rootURL.path)'.")
        }

        let collectionFile = directory.appendingPathComponent("collection.yaml")
        guard fm.fileExists(atPath: collectionFile.path) else {
            throw CollectionRunnerError.collectionLoadFailed("Directory '\(directory.path)' does not contain a collection.yaml file.")
        }

        let collection: SpeclyCollection
        do {
            collection = try CollectionReader().read(at: directory)
        } catch {
            throw CollectionRunnerError.collectionLoadFailed("Failed to read collection at '\(directory.path)': \(error)")
        }

        var parsedSpec: ParsedSpec?
        var baseURLs: [String] = []

        if let openAPIRaw = collection.openAPI?.source.trimmingCharacters(in: .whitespacesAndNewlines),
           !openAPIRaw.isEmpty
        {
            if let loaded = try? await loadSpec(rawSource: openAPIRaw, relativeTo: directory, transport: transport) {
                parsedSpec = loaded.parsed
                baseURLs = loaded.baseURLs
            }
        }

        return LoadedCollection(
            rootDirectory: directory,
            collection: collection,
            parsedSpec: parsedSpec,
            baseURLs: baseURLs
        )
    }

    private static func loadSpec(
        rawSource: String,
        relativeTo directory: URL,
        transport: any HTTPTransport
    ) async throws -> (parsed: ParsedSpec, baseURLs: [String]) {
        if rawSource.hasPrefix("http://") || rawSource.hasPrefix("https://") {
            guard let url = URL(string: rawSource) else {
                throw CollectionRunnerError.specLoadFailed("Invalid OpenAPI spec URL: '\(rawSource)'")
            }
            let req = ResolvedRequest(
                method: "GET",
                url: url.absoluteString,
                headers: [HTTPHeader("Accept", SpecRefetcher.accept)]
            )
            let record = try await transport.send(
                req,
                options: TransportOptions(timeout: .seconds(15), connectTimeout: .seconds(8), followRedirects: false)
            )
            guard record.status == 200 else {
                throw CollectionRunnerError.specLoadFailed("Spec URL '\(url.absoluteString)' returned HTTP \(record.status).")
            }
            let parsed = try SpecParser.parse(record.body)
            let baseURLs = OpenAPIOperationMatcher.deriveBaseURLs(servers: parsed.spec.servers, specURL: url)
            return (parsed, baseURLs)
        } else {
            let expanded = (rawSource as NSString).expandingTildeInPath
            let fileURL: URL
            if expanded.hasPrefix("/") {
                fileURL = URL(fileURLWithPath: expanded).standardizedFileURL
            } else {
                fileURL = directory.appendingPathComponent(expanded).standardizedFileURL
            }
            let data = try Data(contentsOf: fileURL)
            let parsed = try SpecParser.parse(data)
            let baseURLs = OpenAPIOperationMatcher.deriveBaseURLs(servers: parsed.spec.servers, specURL: fileURL)
            return (parsed, baseURLs)
        }
    }
}

/// Shared OpenAPI operation path matcher used by `CollectionRunner` and `SpeclyMCP`.
public enum OpenAPIOperationMatcher: Sendable {
    /// Matches a concrete or templated URL/path (`{{baseUrl}}/users/42?a=1`, `http://localhost:3000/users/42`)
    /// against an OpenAPI operation (`GET /users/{id}`).
    public static func match(method: String, urlOrPath: String, in spec: APISpec, baseURLs: [String]) -> APIOperation? {
        guard let coreMethod = HTTPMethod(rawValue: method.lowercased()) else { return nil }
        let normalizedPath = extractNormalizedPath(urlOrPath, baseURLs: baseURLs)
        let reqSegments = normalizedPath.split(separator: "/").map(String.init)

        var bestMatch: (op: APIOperation, literalCount: Int)?
        for op in spec.operations where op.method == coreMethod {
            let opSegments = op.path.split(separator: "/").map(String.init)
            guard opSegments.count == reqSegments.count else { continue }
            var matched = true
            var literals = 0
            for (opSeg, reqSeg) in zip(opSegments, reqSegments) {
                if opSeg.hasPrefix("{") && opSeg.hasSuffix("}") {
                    continue
                }
                if reqSeg.hasPrefix("{{") && reqSeg.hasSuffix("}}") {
                    continue
                }
                if opSeg == reqSeg {
                    literals += 1
                } else {
                    matched = false
                    break
                }
            }
            if matched {
                if bestMatch == nil || literals > bestMatch!.literalCount {
                    bestMatch = (op, literals)
                }
            }
        }
        return bestMatch?.op
    }

    public static func deriveBaseURLs(servers: [Server], specURL: URL) -> [String] {
        var origin: String
        if specURL.isFileURL {
            origin = "http://localhost:3000"
        } else {
            origin = "\(specURL.scheme ?? "https")://\(specURL.host ?? "localhost")"
            if let port = specURL.port { origin += ":\(port)" }
        }
        var urls: [String] = []
        for server in servers {
            var url = server.url
            for variable in server.variables {
                url = url.replacingOccurrences(of: "{\(variable.name)}", with: variable.defaultValue)
            }
            if url.hasPrefix("/") { url = origin + url }
            if !url.contains("://") { url = origin + "/" + url }
            while url.hasSuffix("/") { url.removeLast() }
            if !urls.contains(url) { urls.append(url) }
        }
        if urls.isEmpty { urls = [origin] }
        return urls
    }

    private static func extractNormalizedPath(_ raw: String, baseURLs: [String]) -> String {
        var path = raw
        if let q = path.firstIndex(of: "?") { path = String(path[..<q]) }
        if let h = path.firstIndex(of: "#") { path = String(path[..<h]) }

        if let url = URL(string: path), url.scheme != nil {
            path = url.path
        } else if path.hasPrefix("{{") {
            if let close = path.range(of: "}}") {
                path = String(path[close.upperBound...])
            }
        }

        for base in baseURLs {
            if let baseURL = URL(string: base), !baseURL.path.isEmpty, baseURL.path != "/" {
                let prefix = baseURL.path.hasSuffix("/") ? String(baseURL.path.dropLast()) : baseURL.path
                if path.hasPrefix(prefix + "/") {
                    path = String(path.dropFirst(prefix.count))
                    break
                }
            }
        }

        if !path.hasPrefix("/") { path = "/" + path }
        return path
    }
}

/// Handle for a live streaming collection run, supporting real-time event consumption and cancellation.
public struct CollectionRunHandle: Sendable {
    public let events: AsyncStream<CollectionRunEvent>
    private let runTask: Task<(CollectionRunReport, RunVariables), Never>

    init(
        events: AsyncStream<CollectionRunEvent>,
        runTask: Task<(CollectionRunReport, RunVariables), Never>
    ) {
        self.events = events
        self.runTask = runTask
    }

    /// Requests clean cancellation of the active run. A `.runCancelled` event will be emitted.
    public func cancel() {
        runTask.cancel()
    }

    /// Awaits the final (or cancelled) report once the run finishes.
    public func report() async -> CollectionRunReport {
        await runTask.value.0
    }

    /// Awaits both the final report and the final in-memory `RunVariables` state.
    public func resultWithVariables() async -> (report: CollectionRunReport, runVariables: RunVariables) {
        let value = await runTask.value
        return (value.0, value.1)
    }
}

/// Flattened request entry resolved from a `SpeclyCollection`.
struct RunnerRequestEntry: Sendable {
    var path: String
    var folderPath: String
    var request: Request
    var folders: [Folder]
}

/// Shared cross-platform Collection Runner actor.
///
/// Executes an entire `SpeclyCollection`, a single folder, or an explicit ordered list of requests
/// across one or more iterations (including CSV/JSON data-driven rows), maintaining shared `RunVariables`
/// captures and per-identity `AuthSession` cookie jars / tokens, executing QuickJS scripts, validating
/// live responses against OpenAPI, enforcing `ProductionWriteGuard`, and redacting all secrets.
public actor CollectionRunner {
    private let transport: any HTTPTransport
    private let secrets: any SecretStore
    private let scriptRunner: ScriptRunner

    public init(
        transport: any HTTPTransport = NIOHTTPTransport(),
        secrets: any SecretStore = EnvironmentSecretStore(),
        scriptRunner: ScriptRunner = ScriptRunner()
    ) {
        self.transport = transport
        self.secrets = secrets
        self.scriptRunner = scriptRunner
    }

    /// Starts a streaming collection run and returns a `CollectionRunHandle` carrying `events` and `cancel()`.
    public func startRun(
        collection: SpeclyCollection,
        parsedSpec: ParsedSpec? = nil,
        baseURLs: [String] = [],
        options: CollectionRunOptions = CollectionRunOptions(),
        initialRunVariables: RunVariables = RunVariables()
    ) throws -> CollectionRunHandle {
        let activeEnv = try Self.resolveEnvironment(named: options.environment, in: collection)
        let activeIdentity = try Self.resolveIdentity(named: options.identity, in: activeEnv)
        let selectedRequests = try Self.selectRequests(target: options.target, in: collection)

        let transport = self.transport
        let secrets = self.secrets
        let scriptRunner = self.scriptRunner

        var streamContinuation: AsyncStream<CollectionRunEvent>.Continuation?
        let stream = AsyncStream<CollectionRunEvent> { continuation in
            streamContinuation = continuation
        }
        guard let continuation = streamContinuation else {
            preconditionFailure("AsyncStream continuation was not initialized")
        }

        let task = Task<(CollectionRunReport, RunVariables), Never> {
            let outcome = await Self.executePlan(
                collection: collection,
                selectedRequests: selectedRequests,
                activeEnv: activeEnv,
                activeIdentity: activeIdentity,
                parsedSpec: parsedSpec,
                baseURLs: baseURLs,
                options: options,
                initialRunVariables: initialRunVariables,
                transport: transport,
                secrets: secrets,
                scriptRunner: scriptRunner,
                emit: { event in
                    continuation.yield(event)
                }
            )
            continuation.finish()
            return outcome
        }

        continuation.onTermination = { termination in
            if case .cancelled = termination {
                task.cancel()
            }
        }

        return CollectionRunHandle(events: stream, runTask: task)
    }

    /// Convenience method that runs a collection to completion and returns its `CollectionRunReport`.
    /// Cancelling the calling Swift `Task` cleanly cancels the underlying run.
    public func run(
        collection: SpeclyCollection,
        parsedSpec: ParsedSpec? = nil,
        baseURLs: [String] = [],
        options: CollectionRunOptions = CollectionRunOptions(),
        initialRunVariables: RunVariables = RunVariables()
    ) async throws -> CollectionRunReport {
        let handle = try startRun(
            collection: collection,
            parsedSpec: parsedSpec,
            baseURLs: baseURLs,
            options: options,
            initialRunVariables: initialRunVariables
        )
        return await withTaskCancellationHandler {
            await handle.report()
        } onCancel: {
            handle.cancel()
        }
    }

    /// Runs a collection to completion and returns both the report and the resulting `RunVariables`.
    public func runWithVariables(
        collection: SpeclyCollection,
        parsedSpec: ParsedSpec? = nil,
        baseURLs: [String] = [],
        options: CollectionRunOptions = CollectionRunOptions(),
        initialRunVariables: RunVariables = RunVariables()
    ) async throws -> (report: CollectionRunReport, runVariables: RunVariables) {
        let handle = try startRun(
            collection: collection,
            parsedSpec: parsedSpec,
            baseURLs: baseURLs,
            options: options,
            initialRunVariables: initialRunVariables
        )
        return await withTaskCancellationHandler {
            await handle.resultWithVariables()
        } onCancel: {
            handle.cancel()
        }
    }

    // MARK: - Plan resolution

    static func flattenRequests(_ collection: SpeclyCollection) -> [RunnerRequestEntry] {
        var out: [RunnerRequestEntry] = []
        func walk(_ items: [CollectionItem], folders: [Folder]) {
            for item in items {
                switch item {
                case .request(let r):
                    let folderPath = folders.map(\.name).joined(separator: "/")
                    let path = folderPath.isEmpty ? r.name : "\(folderPath)/\(r.name)"
                    out.append(RunnerRequestEntry(path: path, folderPath: folderPath, request: r, folders: folders))
                case .folder(let f):
                    walk(f.orderedItems, folders: folders + [f])
                }
            }
        }
        walk(collection.orderedItems, folders: [])
        return out
    }

    static func resolveEnvironment(named name: String?, in collection: SpeclyCollection) throws -> Environment? {
        if let raw = name?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let found = collection.environment(named: raw) else {
                let available = collection.environments.map(\.name).joined(separator: ", ")
                throw CollectionRunnerError.environmentNotFound(
                    "Environment '\(raw)' not found. Available: \(available.isEmpty ? "none" : available)"
                )
            }
            return found
        }
        return collection.environments.first
    }

    static func resolveIdentity(named name: String?, in environment: Environment?) throws -> Identity? {
        if let raw = name?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            guard let env = environment, let found = env.identity(named: raw) else {
                let available = environment?.identities.map(\.name).joined(separator: ", ") ?? "none"
                throw CollectionRunnerError.identityNotFound(
                    "Identity '\(raw)' not found in environment '\(environment?.name ?? "none")'. Available: \(available)"
                )
            }
            return found
        }
        if let defaultName = environment?.defaultIdentity {
            return environment?.identity(named: defaultName)
        }
        return nil
    }

    static func selectRequests(target: CollectionRunTarget, in collection: SpeclyCollection) throws -> [RunnerRequestEntry] {
        let flat = flattenRequests(collection)
        let selected: [RunnerRequestEntry]
        switch target {
        case .all:
            selected = flat
        case .folder(let rawFolder):
            let normalized = rawFolder
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                .lowercased()
            if normalized.isEmpty {
                selected = flat
            } else {
                selected = flat.filter { entry in
                    let fp = entry.folderPath.lowercased()
                    return fp == normalized || fp.hasPrefix(normalized + "/")
                }
            }
        case .requests(let paths):
            var ordered: [RunnerRequestEntry] = []
            for rawPath in paths {
                let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                let stripped = trimmed.hasSuffix(".yaml")
                    ? String(trimmed.dropLast(5))
                    : (trimmed.hasSuffix(".yml") ? String(trimmed.dropLast(4)) : trimmed)
                if let match = flat.first(where: {
                    $0.path == stripped || $0.path.caseInsensitiveCompare(stripped) == .orderedSame
                        || $0.request.name == stripped || $0.request.name.caseInsensitiveCompare(stripped) == .orderedSame
                }) {
                    ordered.append(match)
                }
            }
            selected = ordered
        }

        guard !selected.isEmpty else {
            throw CollectionRunnerError.noRequestsMatched(
                "No requests matched target '\(target.displayName)' in collection '\(collection.name)'."
            )
        }
        return selected
    }

    // MARK: - Core execution loop

    private static func executePlan(
        collection: SpeclyCollection,
        selectedRequests: [RunnerRequestEntry],
        activeEnv: Environment?,
        activeIdentity: Identity?,
        parsedSpec: ParsedSpec?,
        baseURLs: [String],
        options: CollectionRunOptions,
        initialRunVariables: RunVariables,
        transport: any HTTPTransport,
        secrets: any SecretStore,
        scriptRunner: ScriptRunner,
        emit: @Sendable (CollectionRunEvent) -> Void
    ) async -> (CollectionRunReport, RunVariables) {
        let startedAt = Date()
        let clock = ContinuousClock()
        let startInstant = clock.now

        let totalIterations = options.effectiveIterations
        let validator = parsedSpec.map { ResponseValidator($0) }
        let fileRoot = options.fileRootPath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let timeout = Duration.milliseconds(Int64((options.requestTimeoutSeconds * 1000.0).rounded()))

        // One shared AuthSession per (collection, environment, identity) so cookie jars & tokens persist sequentially.
        let sessionKey = AuthSessionKey(
            source: collection.secretScope,
            environment: activeEnv?.name,
            identity: activeIdentity?.name
        )
        let sessionOptions = AuthSessionOptions(
            cacheTokens: true,
            transportOptions: TransportOptions(timeout: timeout, fileRoot: fileRoot)
        )
        let authSession = AuthSession(
            key: sessionKey,
            transport: transport,
            secrets: secrets,
            options: sessionOptions
        )

        emit(.runStarted(
            collectionName: collection.name,
            totalIterations: totalIterations,
            requestsPerIteration: selectedRequests.count,
            environment: activeEnv?.name,
            identity: activeIdentity?.name
        ))

        var allResults: [RequestRunResult] = []
        var completedIterations = 0
        var cancelled = false
        var stoppedEarly = false
        var lastRunVars = initialRunVariables

        outerLoop: for iteration in 1...totalIterations {
            if Task.isCancelled {
                cancelled = true
                break outerLoop
            }

            // Fresh RunVariables per iteration seeded with initialRunVariables + CSV/JSON data row.
            var runVars = initialRunVariables
            let rawDataRow = options.dataRow(forIteration: iteration)
            var redactedDataRow: [String: String] = [:]
            for (key, value) in rawDataRow {
                let isSec = ScriptSecretRedaction.isSecretLike(key)
                runVars.set(value, for: key, secret: isSec)
                redactedDataRow[key] = isSec ? BugReportExport.redactedToken : value
            }

            emit(.iterationStarted(
                iteration: iteration,
                totalIterations: totalIterations,
                dataVariables: redactedDataRow
            ))

            var iterationStopped = false
            for (reqIndex, entry) in selectedRequests.enumerated() {
                if Task.isCancelled {
                    cancelled = true
                    break outerLoop
                }

                emit(.requestStarted(
                    iteration: iteration,
                    index: reqIndex,
                    endpoint: entry.path,
                    method: entry.request.method.uppercased(),
                    name: entry.request.name
                ))

                let outcome = await executeRequest(
                    entry: entry,
                    iteration: iteration,
                    index: reqIndex,
                    collection: collection,
                    activeEnv: activeEnv,
                    activeIdentity: activeIdentity,
                    runVars: &runVars,
                    parsedSpec: parsedSpec,
                    validator: validator,
                    baseURLs: baseURLs,
                    options: options,
                    timeout: timeout,
                    fileRoot: fileRoot,
                    authSession: authSession,
                    secrets: secrets,
                    scriptRunner: scriptRunner
                )

                if outcome.wasCancelled {
                    cancelled = true
                    break outerLoop
                }

                if let result = outcome.result {
                    allResults.append(result)
                    emit(.requestCompleted(result))

                    if !result.passed && options.stopOnFailure {
                        stoppedEarly = true
                        iterationStopped = true
                        break
                    }
                }

                // Delay between requests (skip after the very last request of the last iteration).
                let isLastRequestInIteration = reqIndex == selectedRequests.count - 1
                let isLastIteration = iteration == totalIterations
                if options.delayMs > 0 && !(isLastRequestInIteration && isLastIteration) {
                    do {
                        try await Task.sleep(for: .milliseconds(options.delayMs))
                    } catch {
                        cancelled = true
                        break outerLoop
                    }
                }
            }

            lastRunVars = runVars
            if !cancelled {
                completedIterations = iteration
            }
            if iterationStopped {
                break outerLoop
            }
        }

        let finishedAt = Date()
        let elapsed = startInstant.duration(to: clock.now)
        let elapsedMs = max(0, Int((Double(elapsed.components.seconds) * 1000.0) + (Double(elapsed.components.attoseconds) / 1e15)))

        let summary = buildSummary(
            results: allResults,
            totalIterations: totalIterations,
            completedIterations: completedIterations,
            durationMs: elapsedMs,
            cancelled: cancelled,
            stoppedEarly: stoppedEarly
        )

        let report = CollectionRunReport(
            collectionName: collection.name,
            environment: activeEnv?.name,
            identity: activeIdentity?.name,
            target: options.target,
            startedAt: startedAt,
            finishedAt: finishedAt,
            summary: summary,
            results: allResults
        )

        if cancelled {
            emit(.runCancelled(report))
        } else {
            emit(.runFinished(report))
        }

        return (report, lastRunVars)
    }

    private struct SingleExecutionOutcome: Sendable {
        var result: RequestRunResult?
        var wasCancelled: Bool
    }

    private static func executeRequest(
        entry: RunnerRequestEntry,
        iteration: Int,
        index: Int,
        collection: SpeclyCollection,
        activeEnv: Environment?,
        activeIdentity: Identity?,
        runVars: inout RunVariables,
        parsedSpec: ParsedSpec?,
        validator: ResponseValidator?,
        baseURLs: [String],
        options: CollectionRunOptions,
        timeout: Duration,
        fileRoot: URL?,
        authSession: AuthSession,
        secrets: any SecretStore,
        scriptRunner: ScriptRunner
    ) async -> SingleExecutionOutcome {
        let clock = ContinuousClock()
        let reqStart = clock.now
        let resultID = "\(iteration)-\(index)-\(entry.path)"

        // Collect all known secrets BEFORE resolution/send so even errors never leak them.
        var secretEntries = collectSecretEntries(
            collection: collection,
            environment: activeEnv,
            identity: activeIdentity,
            run: runVars,
            tokenState: nil,
            secrets: secrets
        )

        let request = entry.request
        let folders = entry.folders

        // Resolve request templates + static auth (deferring session auth to AuthSession).
        let resolver = VariableResolver(
            request: request,
            folders: folders,
            collection: collection,
            environment: activeEnv,
            identity: activeIdentity,
            run: runVars,
            secrets: secrets
        )

        var resolved: ResolvedRequest
        var sessionAuth: Auth?
        do {
            (resolved, sessionAuth) = try resolver.resolveRequestDeferringSessionAuth(
                request,
                folders: folders,
                collection: collection
            )
        } catch {
            let safeURL = scrub(BugReportExport.redactURL(request.url), secrets: secretEntries)
            let safeError = scrub(error.localizedDescription, secrets: secretEntries)
            let elapsedMs = elapsedMilliseconds(since: reqStart, clock: clock)
            return SingleExecutionOutcome(
                result: RequestRunResult(
                    id: resultID,
                    iteration: iteration,
                    index: index,
                    endpoint: entry.path,
                    name: request.name,
                    folder: entry.folderPath,
                    method: request.method.uppercased(),
                    url: safeURL,
                    passed: false,
                    durationMs: elapsedMs,
                    error: safeError
                ),
                wasCancelled: false
            )
        }

        // Execute enabled pre-request scripts (collection -> folders -> request).
        var preScriptResult = ScriptExecutionResult()
        if options.runScripts {
            let preScripts = collectScripts(phase: .prerequest, collection: collection, folders: folders, request: request)
            if !preScripts.isEmpty {
                var ctx = makeScriptContext(
                    phase: .prerequest,
                    collection: collection,
                    environment: activeEnv,
                    run: runVars,
                    request: ScriptRequestSnapshot(resolved: resolved),
                    response: nil
                )
                for script in preScripts {
                    if Task.isCancelled {
                        return SingleExecutionOutcome(result: nil, wasCancelled: true)
                    }
                    let res = await scriptRunner.run(source: script.exec.joined(separator: "\n"), context: ctx)
                    preScriptResult = mergeScriptResults(preScriptResult, res)
                    ctx.apply(res.variableChanges)
                    ctx.request = ctx.request.applying(res.requestMutations)
                    resolved = res.requestMutations.applying(to: resolved)
                    for change in res.variableChanges {
                        let isSec = ScriptSecretRedaction.isSecretLike(change.key)
                        if let val = change.value {
                            runVars.set(val, for: change.key, secret: isSec)
                            if isSec {
                                secretEntries.append(.init(value: val, placeholderName: change.key))
                            }
                        } else {
                            runVars.remove(change.key)
                        }
                    }
                }
            }
        }

        // Evaluate ProductionWriteGuard AFTER variable resolution and pre-request script overrides.
        let guardDecision = ProductionWriteGuard.evaluate(
            method: resolved.method,
            url: resolved.url,
            environmentName: activeEnv?.name,
            allowProductionWrites: options.allowProductionWrites
        )
        if case .blocked(let reason) = guardDecision {
            let safeURL = scrub(BugReportExport.redactURL(resolved.url), secrets: secretEntries)
            let safeReqHeaders = resolved.headers.map {
                let h = BugReportExport.redactHeader($0, secrets: secretEntries)
                return RedactedHeader(name: h.name, value: h.value)
            }
            let elapsedMs = elapsedMilliseconds(since: reqStart, clock: clock)
            return SingleExecutionOutcome(
                result: RequestRunResult(
                    id: resultID,
                    iteration: iteration,
                    index: index,
                    endpoint: entry.path,
                    name: request.name,
                    folder: entry.folderPath,
                    method: resolved.method.uppercased(),
                    url: safeURL,
                    passed: false,
                    durationMs: elapsedMs,
                    requestHeaders: safeReqHeaders,
                    error: scrub(reason, secrets: secretEntries)
                ),
                wasCancelled: false
            )
        }

        if Task.isCancelled {
            return SingleExecutionOutcome(result: nil, wasCancelled: true)
        }

        // Send HTTP request through AuthSession.
        let sendOptions = TransportOptions(
            timeout: timeout,
            followRedirects: false,
            fileRoot: fileRoot
        )
        let record: ResponseRecord
        do {
            let authResponse = try await authSession.send(
                resolved,
                flow: sessionAuth,
                resolver: resolver,
                options: sendOptions
            )
            record = authResponse.response
        } catch is CancellationError {
            return SingleExecutionOutcome(result: nil, wasCancelled: true)
        } catch {
            if Task.isCancelled {
                return SingleExecutionOutcome(result: nil, wasCancelled: true)
            }
            let safeURL = scrub(BugReportExport.redactURL(resolved.url), secrets: secretEntries)
            let safeReqHeaders = resolved.headers.map {
                let h = BugReportExport.redactHeader($0, secrets: secretEntries)
                return RedactedHeader(name: h.name, value: h.value)
            }
            let safeError = scrub(error.localizedDescription, secrets: secretEntries)
            let elapsedMs = elapsedMilliseconds(since: reqStart, clock: clock)
            return SingleExecutionOutcome(
                result: RequestRunResult(
                    id: resultID,
                    iteration: iteration,
                    index: index,
                    endpoint: entry.path,
                    name: request.name,
                    folder: entry.folderPath,
                    method: resolved.method.uppercased(),
                    url: safeURL,
                    passed: false,
                    durationMs: elapsedMs,
                    requestHeaders: safeReqHeaders,
                    error: safeError
                ),
                wasCancelled: false
            )
        }

        if let sessionAuth, let tokenState = await authSession.state(for: sessionAuth) {
            secretEntries.append(contentsOf: tokenSecrets(tokenState))
        }

        // Apply response captures into iteration RunVariables.
        var capturedItems: [CaptureSummaryItem] = []
        if !request.captures.isEmpty {
            let captureResult = Captures.apply(request.captures, to: record)
            var envCopy = activeEnv
            let stored = CaptureStore.store(
                captureResult.values,
                run: &runVars,
                environment: &envCopy,
                identity: activeIdentity?.name,
                secrets: secrets,
                collectionID: collection.secretScope
            )
            for val in captureResult.values where val.secret {
                secretEntries.append(.init(value: val.value, placeholderName: val.name))
            }
            capturedItems = stored.map { item in
                CaptureSummaryItem(
                    name: item.name,
                    scope: item.scope.rawValue,
                    secret: item.secret,
                    status: item.kind.rawValue
                )
            }
        }

        // Execute enabled post-response scripts (collection -> folders -> request).
        var postScriptResult = ScriptExecutionResult()
        if options.runScripts {
            let postScripts = collectScripts(phase: .test, collection: collection, folders: folders, request: request)
            if !postScripts.isEmpty {
                var ctx = makeScriptContext(
                    phase: .test,
                    collection: collection,
                    environment: activeEnv,
                    run: runVars,
                    request: ScriptRequestSnapshot(sent: record.sent),
                    response: ScriptResponseSnapshot(record: record)
                )
                for script in postScripts {
                    if Task.isCancelled {
                        return SingleExecutionOutcome(result: nil, wasCancelled: true)
                    }
                    let res = await scriptRunner.run(source: script.exec.joined(separator: "\n"), context: ctx)
                    postScriptResult = mergeScriptResults(postScriptResult, res)
                    ctx.apply(res.variableChanges)
                    for change in res.variableChanges {
                        let isSec = ScriptSecretRedaction.isSecretLike(change.key)
                        if let val = change.value {
                            runVars.set(val, for: change.key, secret: isSec)
                            if isSec {
                                secretEntries.append(.init(value: val, placeholderName: change.key))
                            }
                        } else {
                            runVars.remove(change.key)
                        }
                    }
                }
            }
        }

        // Validate response against OpenAPI spec if available and enabled.
        var matchedOp: APIOperation?
        var validationResult: SpecValidationResult?
        var validationReport: ValidationReport?
        if options.validateSpec, let parsedSpec, let validator {
            matchedOp = OpenAPIOperationMatcher.match(
                method: request.method,
                urlOrPath: request.url,
                in: parsedSpec.spec,
                baseURLs: baseURLs
            ) ?? OpenAPIOperationMatcher.match(
                method: record.sent.method,
                urlOrPath: record.sent.url,
                in: parsedSpec.spec,
                baseURLs: baseURLs
            )
            if let op = matchedOp {
                let sample = ResponseSample(
                    status: record.status,
                    contentType: record.headers.first(named: "Content-Type"),
                    body: record.body
                )
                let report = validator.validate(sample, for: op)
                validationReport = report
                validationResult = SpecValidationResult(
                    operation: "\(op.method.rawValue.uppercased()) \(op.path)",
                    matchesSpec: report.matchesSpec,
                    matchedStatus: report.matchedStatus,
                    matchedMediaType: report.matchedMediaType,
                    findings: report.findings.map { f in
                        SpecValidationFindingResult(
                            pointer: f.pointer.isEmpty ? "/" : f.pointer,
                            rule: f.rule,
                            message: scrub(f.message, secrets: secretEntries),
                            schemaPointer: f.schemaPointer
                        )
                    }
                )
            }
        }

        // Redact headers, URL, body, script outputs, and build BugReportExport markdown.
        let safeURL = scrub(BugReportExport.redactURL(record.sent.url), secrets: secretEntries)
        let redactedReqHeaders = record.sent.headers.map {
            let h = BugReportExport.redactHeader($0, secrets: secretEntries)
            return RedactedHeader(name: h.name, value: h.value)
        }
        let redactedResHeaders = record.headers.map {
            let h = BugReportExport.redactHeader($0, secrets: secretEntries)
            return RedactedHeader(name: h.name, value: h.value)
        }

        let rawBodyString = String(data: record.body, encoding: .utf8)
        let safeBody: String
        let bodyTruncated: Bool
        if let rawBodyString {
            let scrubbed = scrub(rawBodyString, secrets: secretEntries)
            let (cut, truncated) = truncateUTF8(scrubbed, maxBytes: options.maxBodyBytes)
            safeBody = cut
            bodyTruncated = truncated
        } else if record.body.isEmpty {
            safeBody = ""
            bodyTruncated = false
        } else {
            safeBody = "<binary body: \(record.body.count) bytes>"
            bodyTruncated = false
        }

        let combinedScripts = mergeScriptResults(preScriptResult, postScriptResult)
        let scriptRunResult: ScriptRunResult?
        if combinedScripts.hasOutput {
            scriptRunResult = ScriptRunResult(
                allPassed: combinedScripts.allPassed,
                passedCount: combinedScripts.passedCount,
                failedCount: combinedScripts.failedCount,
                scriptError: combinedScripts.scriptError.map { scrub($0, secrets: secretEntries) },
                tests: combinedScripts.tests.map { t in
                    ScriptTestResultItem(
                        name: scrub(t.name, secrets: secretEntries),
                        passed: t.passed,
                        error: t.error.map { scrub($0, secrets: secretEntries) }
                    )
                },
                logs: combinedScripts.logs.map { l in
                    ScriptLogItem(
                        level: l.level.rawValue,
                        message: scrub(l.message, secrets: secretEntries)
                    )
                },
                durationMs: combinedScripts.durationMs
            )
        } else {
            scriptRunResult = nil
        }

        let durationMs = record.timings.total.map { max(0, Int($0.rounded())) }
            ?? elapsedMilliseconds(since: reqStart, clock: clock)

        let bugReport = BugReportExport.Report(
            method: record.sent.method,
            url: record.sent.url,
            statusCode: record.status,
            statusText: record.reason,
            durationMs: durationMs,
            httpVersion: record.httpVersion,
            checkedAgainst: matchedOp.map { "\($0.method.rawValue.uppercased()) \($0.path)" },
            findings: (validationReport?.findings ?? []).map {
                BugReportExport.Finding(field: $0.pointer.isEmpty ? "response" : $0.pointer, message: $0.message)
            },
            requestHeaders: record.sent.headers,
            requestBody: record.sent.body.isEmpty ? nil : String(data: record.sent.body, encoding: .utf8),
            responseHeaders: record.headers,
            responseBody: rawBodyString,
            responseBodyByteCount: record.body.count,
            secrets: secretEntries,
            maxBodyBytes: min(options.maxBodyBytes, BugReportExport.defaultMaxBodyBytes)
        )
        let bugReportMarkdown = BugReportExport.markdown(bugReport)

        let statusOK = (200...399).contains(record.status)
        let specOK = validationResult?.matchesSpec ?? true
        let scriptsOK = scriptRunResult?.allPassed ?? true
        let passed = statusOK && specOK && scriptsOK

        let result = RequestRunResult(
            id: resultID,
            iteration: iteration,
            index: index,
            endpoint: entry.path,
            name: request.name,
            folder: entry.folderPath,
            method: record.sent.method.uppercased(),
            url: safeURL,
            passed: passed,
            status: record.status,
            reason: record.reason,
            httpVersion: record.httpVersion,
            durationMs: durationMs,
            bodyBytes: record.body.count,
            bodyTruncated: bodyTruncated,
            requestHeaders: redactedReqHeaders,
            responseHeaders: redactedResHeaders,
            responseBodyPreview: safeBody,
            specValidation: validationResult,
            scripts: scriptRunResult,
            captures: capturedItems,
            error: nil,
            bugReportMarkdown: bugReportMarkdown
        )

        return SingleExecutionOutcome(result: result, wasCancelled: false)
    }

    // MARK: - Helpers

    private static func buildSummary(
        results: [RequestRunResult],
        totalIterations: Int,
        completedIterations: Int,
        durationMs: Int,
        cancelled: Bool,
        stoppedEarly: Bool
    ) -> CollectionRunSummary {
        var passed = 0
        var failed = 0
        var totalFindings = 0
        var specMismatched = 0
        var testsTotal = 0
        var testsPassed = 0
        var testsFailed = 0

        for r in results {
            if r.passed { passed += 1 } else { failed += 1 }
            if let spec = r.specValidation {
                totalFindings += spec.findings.count
                if !spec.matchesSpec { specMismatched += 1 }
            }
            if let scripts = r.scripts {
                testsTotal += scripts.tests.count
                testsPassed += scripts.passedCount
                testsFailed += scripts.failedCount
            }
        }

        return CollectionRunSummary(
            totalRequests: results.count,
            passedRequests: passed,
            failedRequests: failed,
            totalIterations: totalIterations,
            completedIterations: completedIterations,
            totalSpecFindings: totalFindings,
            specMismatchedRequests: specMismatched,
            scriptTestsTotal: testsTotal,
            scriptTestsPassed: testsPassed,
            scriptTestsFailed: testsFailed,
            durationMs: durationMs,
            cancelled: cancelled,
            stoppedEarly: stoppedEarly
        )
    }

    private static func collectSecretEntries(
        collection: SpeclyCollection,
        environment: Environment?,
        identity: Identity?,
        run: RunVariables,
        tokenState: TokenState?,
        secrets: any SecretStore
    ) -> [BugReportExport.SecretEntry] {
        var entries: [BugReportExport.SecretEntry] = []
        for (name, val) in run.values where val.secret && !val.value.isEmpty {
            entries.append(.init(value: val.value, placeholderName: name))
        }
        let scope = collection.secretScope
        if let env = environment {
            for variable in env.variables where variable.secret {
                let key = SecretKey(collection: scope, environment: env.name, name: variable.name)
                if let value = (try? secrets.secret(for: key)) ?? nil, !value.isEmpty {
                    entries.append(.init(value: value, placeholderName: variable.name))
                }
            }
            if let identity {
                for variable in identity.variables where variable.secret {
                    let key = SecretKey.identity(
                        collection: scope,
                        environment: env.name,
                        identity: identity.name,
                        name: variable.name
                    )
                    if let value = (try? secrets.secret(for: key)) ?? nil, !value.isEmpty {
                        entries.append(.init(value: value, placeholderName: variable.name))
                    }
                }
            }
        }
        if let tokenState {
            entries.append(contentsOf: tokenSecrets(tokenState))
        }
        return entries
    }

    private static func tokenSecrets(_ token: TokenState) -> [BugReportExport.SecretEntry] {
        var entries: [BugReportExport.SecretEntry] = []
        if let access = token.accessToken, !access.isEmpty {
            entries.append(.init(value: access, placeholderName: "accessToken"))
        }
        if let refresh = token.refreshToken, !refresh.isEmpty {
            entries.append(.init(value: refresh, placeholderName: "refreshToken"))
        }
        for cookie in token.cookies where !cookie.value.isEmpty {
            entries.append(.init(value: cookie.value))
        }
        return entries
    }

    private static func collectScripts(
        phase: Script.Listen,
        collection: SpeclyCollection,
        folders: [Folder],
        request: Request
    ) -> [Script] {
        var out: [Script] = []
        out.append(contentsOf: collection.scripts.filter { $0.enabled && $0.listen == phase })
        for folder in folders {
            out.append(contentsOf: folder.scripts.filter { $0.enabled && $0.listen == phase })
        }
        out.append(contentsOf: request.scripts.filter { $0.enabled && $0.listen == phase })
        return out
    }

    private static func makeScriptContext(
        phase: Script.Listen,
        collection: SpeclyCollection,
        environment: Environment?,
        run: RunVariables,
        request: ScriptRequestSnapshot,
        response: ScriptResponseSnapshot?
    ) -> ScriptContext {
        var envMap: [String: String] = [:]
        if let env = environment {
            for v in env.variables where !v.secret {
                if let val = v.value { envMap[v.name] = val }
            }
        }
        var colMap: [String: String] = [:]
        for v in collection.variables {
            colMap[v.name] = v.value
        }
        var localMap: [String: String] = [:]
        for (k, v) in run.values where !v.secret {
            localMap[k] = v.value
        }
        return ScriptContext(
            phase: phase,
            environment: envMap,
            collectionVariables: colMap,
            localVariables: localMap,
            request: request,
            response: response
        )
    }

    private static func mergeScriptResults(_ a: ScriptExecutionResult, _ b: ScriptExecutionResult) -> ScriptExecutionResult {
        ScriptExecutionResult(
            tests: a.tests + b.tests,
            variableChanges: a.variableChanges + b.variableChanges,
            requestMutations: a.requestMutations.merging(b.requestMutations),
            logs: a.logs + b.logs,
            durationMs: a.durationMs + b.durationMs,
            scriptError: a.scriptError ?? b.scriptError
        )
    }

    private static func scrub(_ text: String, secrets: [BugReportExport.SecretEntry]) -> String {
        guard !secrets.isEmpty, !text.isEmpty else { return text }
        let sorted = secrets
            .filter { !$0.value.isEmpty }
            .sorted { $0.value.utf8.count > $1.value.utf8.count }
        var out = text
        for entry in sorted where out.contains(entry.value) {
            let replacement = entry.placeholderName.map { "{{\($0)}}" } ?? BugReportExport.redactedToken
            out = out.replacingOccurrences(of: entry.value, with: replacement)
        }
        return out
    }

    private static func truncateUTF8(_ text: String, maxBytes: Int) -> (String, Bool) {
        let utf8 = text.utf8
        guard utf8.count > maxBytes else { return (text, false) }
        var end = utf8.index(utf8.startIndex, offsetBy: maxBytes)
        while end > utf8.startIndex, end.samePosition(in: text) == nil {
            end = utf8.index(before: end)
        }
        return (String(text[..<end]) + "\n... (truncated at \(maxBytes) bytes)", true)
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant, clock: ContinuousClock) -> Int {
        let elapsed = start.duration(to: clock.now)
        return max(0, Int((Double(elapsed.components.seconds) * 1000.0) + (Double(elapsed.components.attoseconds) / 1e15)))
    }
}
