import Foundation
import SpeclyCore
import SpeclyHTTP
import SpeclyRunner

/// CLI entry point for `specly run <collection-path> [options]`.
enum RunCommand {
    enum OutputFormat: String, Sendable {
        case pretty
        case json
        case markdown
        case junit
    }

    struct Options: Sendable {
        var collectionPath: String?
        var folder: String?
        var environment: String?
        var identity: String?
        var iterations: Int?
        var delayMs: Int = 0
        var dataFilePath: String?
        var stopOnFailure: Bool = false
        var allowProductionWrites: Bool = false
        var runScripts: Bool = true
        var validateSpec: Bool = true
        var useKeychain: Bool = true
        var format: OutputFormat = .pretty
        var outFilePath: String?
        var showHelp: Bool = false
    }

    enum ParseError: Error, LocalizedError {
        case missingValue(String)
        case invalidValue(String, String)
        case unknownFlag(String)
        case missingCollectionPath

        var errorDescription: String? {
            switch self {
            case .missingValue(let flag):
                return "Missing value for option '\(flag)'."
            case .invalidValue(let flag, let value):
                return "Invalid value '\(value)' for option '\(flag)'."
            case .unknownFlag(let flag):
                return "Unknown option '\(flag)'. Run 'specly run --help' for usage."
            case .missingCollectionPath:
                return "Missing required <collection-path>. Run 'specly run --help' for usage."
            }
        }
    }

    static func parse(_ arguments: [String]) throws -> Options {
        var options = Options()
        var iterator = arguments.makeIterator()
        while let arg = iterator.next() {
            switch arg {
            case "--folder", "-f":
                guard let val = iterator.next() else { throw ParseError.missingValue(arg) }
                options.folder = val
            case "--env", "-e":
                guard let val = iterator.next() else { throw ParseError.missingValue(arg) }
                options.environment = val
            case "--as", "-a":
                guard let val = iterator.next() else { throw ParseError.missingValue(arg) }
                options.identity = val
            case "--iterations", "-n":
                guard let val = iterator.next() else { throw ParseError.missingValue(arg) }
                guard let parsed = Int(val), parsed >= 1 else {
                    throw ParseError.invalidValue(arg, val)
                }
                options.iterations = parsed
            case "--delay-ms":
                guard let val = iterator.next() else { throw ParseError.missingValue(arg) }
                guard let parsed = Int(val), parsed >= 0 else {
                    throw ParseError.invalidValue(arg, val)
                }
                options.delayMs = parsed
            case "--data", "-d":
                guard let val = iterator.next() else { throw ParseError.missingValue(arg) }
                options.dataFilePath = val
            case "--stop-on-failure":
                options.stopOnFailure = true
            case "--allow-prod-writes":
                options.allowProductionWrites = true
            case "--no-scripts":
                options.runScripts = false
            case "--no-spec-check":
                options.validateSpec = false
            case "--no-keychain":
                options.useKeychain = false
            case "--format":
                guard let val = iterator.next() else { throw ParseError.missingValue(arg) }
                guard let fmt = OutputFormat(rawValue: val.lowercased()) else {
                    throw ParseError.invalidValue(arg, val)
                }
                options.format = fmt
            case "--out", "-o":
                guard let val = iterator.next() else { throw ParseError.missingValue(arg) }
                options.outFilePath = val
            case "--help", "-h":
                options.showHelp = true
            default:
                if arg.hasPrefix("-") {
                    throw ParseError.unknownFlag(arg)
                } else if options.collectionPath == nil {
                    options.collectionPath = arg
                } else {
                    throw ParseError.unknownFlag(arg)
                }
            }
        }
        return options
    }

    static func printHelp() {
        let text = """
        Usage: specly run <collection-path> [options]

        Runs a Specly collection sequentially with captures, QuickJS scripts, and OpenAPI response validation.

        Options:
          --folder <path>                 Run only requests inside the given folder path
          --env <name>                    Environment name (defaults to the collection's first environment)
          --as <identity>                 Identity name within the environment
          --iterations <n>                Number of iterations to run (defaults to 1, or data row count)
          --delay-ms <n>                  Delay in milliseconds between requests (default: 0)
          --data <file.csv|file.json>     Data-driven CSV or JSON array file for per-iteration variables
          --stop-on-failure               Stop immediately after the first failed request
          --allow-prod-writes             Allow POST/PUT/PATCH/DELETE against production environments
          --no-scripts                    Disable pre-request and post-response QuickJS scripts
          --no-spec-check                 Disable live OpenAPI response validation
          --no-keychain                   Use environment variables only (skip macOS Keychain lookup)
          --format pretty|json|markdown|junit
                                          Output format (default: pretty)
          --out <file>                    Write formatted report to a file
          -h, --help                      Show this help message

        Exit codes:
          0  All requests passed
          1  One or more requests failed or mismatched the OpenAPI spec
          2  Invalid arguments or collection/data load error
        """
        writeStdout(text + "\n")
    }

    /// Executes `specly run` and returns the process exit code (0, 1, or 2).
    static func run(arguments: [String]) async -> Int32 {
        let options: Options
        do {
            options = try parse(arguments)
        } catch {
            writeStderr("specly run: \(error.localizedDescription)\n")
            return 2
        }

        if options.showHelp {
            printHelp()
            return 0
        }

        guard let collectionPath = options.collectionPath, !collectionPath.isEmpty else {
            writeStderr("specly run: \(ParseError.missingCollectionPath.localizedDescription)\n")
            return 2
        }

        // Load optional CSV / JSON data rows.
        var dataRows: [[String: String]] = []
        if let dataFile = options.dataFilePath {
            let expanded = (dataFile as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            do {
                dataRows = try RunnerDataLoader.load(from: url)
            } catch {
                writeStderr("specly run: \(error.localizedDescription)\n")
                return 2
            }
        }

        let transport = NIOHTTPTransport()
        let loaded: LoadedCollection
        do {
            loaded = try await CollectionLoader.load(at: collectionPath, transport: transport)
        } catch {
            writeStderr("specly run: \(error.localizedDescription)\n")
            return 2
        }

        let envStore = EnvironmentSecretStore()
        let secretStore: any SecretStore
        #if os(macOS)
        if options.useKeychain {
            secretStore = CompositeSecretStore(primary: MacOSKeychainCLISecretStore(), fallback: envStore)
        } else {
            secretStore = envStore
        }
        #else
        secretStore = envStore
        #endif

        let target: CollectionRunTarget
        if let folder = options.folder, !folder.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            target = .folder(folder)
        } else {
            target = .all
        }

        let runOptions = CollectionRunOptions(
            target: target,
            environment: options.environment,
            identity: options.identity,
            iterations: options.iterations,
            delayMs: options.delayMs,
            stopOnFailure: options.stopOnFailure,
            runScripts: options.runScripts,
            validateSpec: options.validateSpec,
            allowProductionWrites: options.allowProductionWrites,
            dataRows: dataRows,
            fileRootPath: loaded.rootDirectory.path
        )

        let runner = CollectionRunner(transport: transport, secrets: secretStore)
        let handle: CollectionRunHandle
        do {
            handle = try await runner.startRun(
                collection: loaded.collection,
                parsedSpec: loaded.parsedSpec,
                baseURLs: loaded.baseURLs,
                options: runOptions
            )
        } catch {
            writeStderr("specly run: \(error.localizedDescription)\n")
            return 2
        }

        var finalReport: CollectionRunReport?
        for await event in handle.events {
            if options.format == .pretty {
                renderPrettyEvent(event)
            }
            switch event {
            case .runFinished(let report), .runCancelled(let report):
                finalReport = report
            default:
                break
            }
        }

        let report: CollectionRunReport
        if let finalReport {
            report = finalReport
        } else {
            report = await handle.report()
        }

        // Format and write output.
        do {
            let formattedOutput: String?
            switch options.format {
            case .pretty:
                formattedOutput = options.outFilePath != nil ? report.markdown() : nil
            case .json:
                formattedOutput = try report.jsonString(prettyPrinted: true) + "\n"
            case .markdown:
                formattedOutput = report.markdown()
            case .junit:
                formattedOutput = report.junitXML()
            }

            if let output = formattedOutput {
                if let outPath = options.outFilePath {
                    let expanded = (outPath as NSString).expandingTildeInPath
                    let outURL = URL(fileURLWithPath: expanded)
                    try FileManager.default.createDirectory(
                        at: outURL.deletingLastPathComponent(),
                        withIntermediateDirectories: true
                    )
                    try Data(output.utf8).write(to: outURL)
                    if options.format != .pretty {
                        writeStderr("Wrote \(options.format.rawValue) report to \(outURL.path)\n")
                    }
                } else {
                    writeStdout(output)
                }
            }
        } catch {
            writeStderr("specly run: failed to write report: \(error.localizedDescription)\n")
            return 2
        }

        return report.summary.allPassed ? 0 : 1
    }

    // MARK: - Pretty streaming output

    private static func renderPrettyEvent(_ event: CollectionRunEvent) {
        switch event {
        case let .runStarted(collectionName, totalIterations, requestsPerIteration, environment, identity):
            var meta: [String] = []
            if let environment { meta.append("env=\(environment)") }
            if let identity { meta.append("as=\(identity)") }
            meta.append("\(requestsPerIteration) request\(requestsPerIteration == 1 ? "" : "s")")
            if totalIterations > 1 {
                meta.append("\(totalIterations) iterations")
            }
            writeStdout("Specly Run: \(collectionName) (\(meta.joined(separator: ", ")))\n")

        case let .iterationStarted(iteration, totalIterations, dataVariables):
            if totalIterations > 1 {
                let varsDesc: String
                if dataVariables.isEmpty {
                    varsDesc = ""
                } else {
                    let pairs = dataVariables.keys.sorted().map { "\($0)=\(dataVariables[$0] ?? "")" }.joined(separator: ", ")
                    varsDesc = " [\(pairs)]"
                }
                writeStdout("\nIteration \(iteration)/\(totalIterations)\(varsDesc)\n")
            }

        case .requestStarted:
            break

        case .requestCompleted(let result):
            let badge = result.passed ? "PASS" : "FAIL"
            let statusText = result.status.map(String.init) ?? "ERR"
            let methodPad = result.method.padding(toLength: 6, withPad: " ", startingAt: 0)
            var extras: [String] = ["\(result.durationMs) ms"]
            if let spec = result.specValidation {
                if spec.matchesSpec {
                    extras.append("spec: ok")
                } else {
                    extras.append("spec: \(spec.findings.count) mismatch\(spec.findings.count == 1 ? "" : "es")")
                }
            }
            if let scripts = result.scripts, !scripts.tests.isEmpty || scripts.scriptError != nil {
                if scripts.scriptError != nil {
                    extras.append("script: error")
                } else {
                    extras.append("tests: \(scripts.passedCount)/\(scripts.tests.count)")
                }
            }
            writeStdout("  [\(badge)] \(methodPad) \(result.endpoint) -> \(statusText) (\(extras.joined(separator: ", ")))\n")

            if !result.passed {
                if let error = result.error, !error.isEmpty {
                    writeStdout("         error: \(error)\n")
                }
                if let spec = result.specValidation, !spec.matchesSpec {
                    for f in spec.findings {
                        writeStdout("         spec [\(f.pointer)]: \(f.message)\n")
                    }
                }
                if let scripts = result.scripts, !scripts.allPassed {
                    if let scriptError = scripts.scriptError, !scriptError.isEmpty {
                        writeStdout("         script error: \(scriptError)\n")
                    }
                    for t in scripts.tests where !t.passed {
                        let detail = t.error.map { ": \($0)" } ?? ""
                        writeStdout("         test failed: \(t.name)\(detail)\n")
                    }
                }
            }

        case .runFinished(let report):
            renderPrettySummary(report)

        case .runCancelled(let report):
            writeStdout("\nRun cancelled.\n")
            renderPrettySummary(report)
        }
    }

    private static func renderPrettySummary(_ report: CollectionRunReport) {
        let s = report.summary
        writeStdout("\nSummary:\n")
        writeStdout("  Requests:   \(s.passedRequests) passed, \(s.failedRequests) failed, \(s.totalRequests) total\n")
        if s.totalSpecFindings > 0 || report.results.contains(where: { $0.specValidation != nil }) {
            writeStdout("  OpenAPI:    \(s.totalSpecFindings) finding\(s.totalSpecFindings == 1 ? "" : "s") across \(s.specMismatchedRequests) request\(s.specMismatchedRequests == 1 ? "" : "s")\n")
        }
        if s.scriptTestsTotal > 0 {
            writeStdout("  Tests:      \(s.scriptTestsPassed)/\(s.scriptTestsTotal) passed\n")
        }
        writeStdout("  Duration:   \(s.durationMs) ms\n")
    }

    private static func writeStdout(_ text: String) {
        FileHandle.standardOutput.write(Data(text.utf8))
    }

    private static func writeStderr(_ text: String) {
        FileHandle.standardError.write(Data(text.utf8))
    }
}
