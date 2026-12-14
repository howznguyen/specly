import Foundation

extension CollectionRunReport {
    /// Formats the run report as pretty-printed (or compact) UTF-8 JSON with ISO-8601 timestamps.
    public func jsonString(prettyPrinted: Bool = true) throws -> String {
        let encoder = JSONEncoder()
        var formatting: JSONEncoder.OutputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        if prettyPrinted {
            formatting.insert(.prettyPrinted)
        }
        encoder.outputFormatting = formatting
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(self)
        return String(decoding: data, as: UTF8.self)
    }

    /// Formats the run report as JUnit XML 1.0 suitable for GitHub Actions and CI test reporters.
    ///
    /// Emits one `<testcase>` per executed request. Any request with HTTP 4xx/5xx, failed `pm.test`
    /// assertions, OpenAPI validation findings, or transport/guard error includes a `<failure>` element.
    public func junitXML() -> String {
        let totalTime = Self.formatSeconds(summary.durationMs)
        let suiteName = Self.xmlEscape(collectionName)
        let timestamp = Self.iso8601String(startedAt)

        var lines: [String] = []
        lines.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
        lines.append(
            #"<testsuites name="\#(suiteName)" tests="\#(summary.totalRequests)" failures="\#(summary.failedRequests)" errors="0" time="\#(totalTime)">"#
        )
        lines.append(
            #"  <testsuite name="\#(suiteName)" tests="\#(summary.totalRequests)" failures="\#(summary.failedRequests)" errors="0" time="\#(totalTime)" timestamp="\#(Self.xmlEscape(timestamp))">"#
        )

        var propLines: [String] = []
        if let env = environment, !env.isEmpty {
            propLines.append(#"      <property name="environment" value="\#(Self.xmlEscape(env))"/>"#)
        }
        if let id = identity, !id.isEmpty {
            propLines.append(#"      <property name="identity" value="\#(Self.xmlEscape(id))"/>"#)
        }
        propLines.append(#"      <property name="iterations" value="\#(summary.totalIterations)"/>"#)
        propLines.append(#"      <property name="specFindings" value="\#(summary.totalSpecFindings)"/>"#)
        if !propLines.isEmpty {
            lines.append("    <properties>")
            lines.append(contentsOf: propLines)
            lines.append("    </properties>")
        }

        for result in results {
            let classNameRaw = result.folder.isEmpty ? collectionName : "\(collectionName).\(result.folder)"
            let iterPrefix = summary.totalIterations > 1 ? "[iter \(result.iteration)] " : ""
            let caseNameRaw = "\(iterPrefix)\(result.method) \(result.endpoint)"
            let timeStr = Self.formatSeconds(result.durationMs)

            if result.passed {
                lines.append(
                    #"    <testcase classname="\#(Self.xmlEscape(classNameRaw))" name="\#(Self.xmlEscape(caseNameRaw))" time="\#(timeStr)"/>"#
                )
            } else {
                lines.append(
                    #"    <testcase classname="\#(Self.xmlEscape(classNameRaw))" name="\#(Self.xmlEscape(caseNameRaw))" time="\#(timeStr)">"#
                )
                let summaryMessage = result.failureReasons.isEmpty
                    ? "Request failed"
                    : result.failureReasons.joined(separator: "; ")
                let failureType = Self.junitFailureType(for: result)
                let details = Self.junitFailureDetails(for: result)
                lines.append(
                    #"      <failure message="\#(Self.xmlEscape(summaryMessage))" type="\#(Self.xmlEscape(failureType))">\#(Self.xmlEscape(details))</failure>"#
                )
                lines.append("    </testcase>")
            }
        }

        lines.append("  </testsuite>")
        lines.append("</testsuites>")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Formats a concise, paste-ready Markdown report for PR comments or AI coding agents.
    public func markdown() -> String {
        var sections: [String] = []

        let statusBadge: String
        if summary.cancelled {
            statusBadge = "CANCELLED"
        } else if summary.allPassed {
            statusBadge = "PASSED"
        } else {
            statusBadge = "FAILED"
        }

        var headerLines: [String] = [
            "## Specly Collection Run: \(collectionName) (\(statusBadge))",
            "",
        ]
        var metaParts: [String] = []
        if let environment, !environment.isEmpty {
            metaParts.append("**Environment:** `\(environment)`")
        }
        if let identity, !identity.isEmpty {
            metaParts.append("**Identity:** `\(identity)`")
        }
        metaParts.append("**Target:** `\(target.displayName)`")
        metaParts.append("**Iterations:** `\(summary.completedIterations)/\(summary.totalIterations)`")
        metaParts.append("**Duration:** `\(Self.formatDuration(summary.durationMs))`")
        headerLines.append(metaParts.joined(separator: " | "))
        sections.append(headerLines.joined(separator: "\n"))

        // KPI Summary Table
        var kpiLines: [String] = [
            "| Passed | Failed | OpenAPI Mismatches | Script Tests | Duration |",
            "| ---: | ---: | ---: | ---: | ---: |",
            "| \(summary.passedRequests) | \(summary.failedRequests) | \(summary.totalSpecFindings) | \(summary.scriptTestsPassed)/\(summary.scriptTestsTotal) | \(Self.formatDuration(summary.durationMs)) |",
        ]
        if summary.stoppedEarly {
            kpiLines.append("")
            kpiLines.append("> Run stopped early on failure (`--stop-on-failure`).")
        }
        sections.append(kpiLines.joined(separator: "\n"))

        // Results Table
        var tableLines: [String] = ["### Results", ""]
        if summary.totalIterations > 1 {
            tableLines.append("| Iter | Result | Method | Endpoint | Status | Spec | Tests | Duration |")
            tableLines.append("| ---: | --- | --- | --- | --- | --- | --- | ---: |")
        } else {
            tableLines.append("| Result | Method | Endpoint | Status | Spec | Tests | Duration |")
            tableLines.append("| --- | --- | --- | --- | --- | --- | ---: |")
        }

        for r in results {
            let outcome = r.passed ? "PASS" : "FAIL"
            let statusCol = r.status.map(String.init) ?? "ERR"
            let specCol: String
            if let spec = r.specValidation {
                specCol = spec.matchesSpec ? "Match" : "\(spec.findings.count) mismatch\(spec.findings.count == 1 ? "" : "es")"
            } else {
                specCol = "n/a"
            }
            let testsCol: String
            if let scripts = r.scripts, !scripts.tests.isEmpty || scripts.scriptError != nil {
                if scripts.scriptError != nil {
                    testsCol = "Error"
                } else {
                    testsCol = "\(scripts.passedCount)/\(scripts.tests.count)"
                }
            } else {
                testsCol = "n/a"
            }
            let endpointEscaped = r.endpoint.replacingOccurrences(of: "|", with: "\\|")
            let dur = Self.formatDuration(r.durationMs)
            if summary.totalIterations > 1 {
                tableLines.append("| \(r.iteration) | \(outcome) | `\(r.method)` | `\(endpointEscaped)` | `\(statusCol)` | \(specCol) | \(testsCol) | \(dur) |")
            } else {
                tableLines.append("| \(outcome) | `\(r.method)` | `\(endpointEscaped)` | `\(statusCol)` | \(specCol) | \(testsCol) | \(dur) |")
            }
        }
        sections.append(tableLines.joined(separator: "\n"))

        // Failure Details
        let failures = results.filter { !$0.passed }
        if !failures.isEmpty {
            var failLines: [String] = ["### Failures (\(failures.count))"]
            for r in failures {
                let iterLabel = summary.totalIterations > 1 ? " (iter \(r.iteration))" : ""
                failLines.append("")
                failLines.append("#### `\(r.method)` `\(r.endpoint)`\(iterLabel)")
                failLines.append("- **URL:** `\(r.url)`")
                if let status = r.status {
                    let reasonSuffix = r.reason.map { $0.isEmpty ? "" : " \($0)" } ?? ""
                    failLines.append("- **Status:** `\(status)\(reasonSuffix)`")
                }
                if let error = r.error, !error.isEmpty {
                    failLines.append("- **Error:** \(error)")
                }
                if let spec = r.specValidation, !spec.matchesSpec {
                    failLines.append("- **OpenAPI Findings (\(spec.findings.count)):**")
                    for finding in spec.findings {
                        failLines.append("  - `\(finding.pointer)`: \(finding.message)")
                    }
                }
                if let scripts = r.scripts, !scripts.allPassed {
                    if let scriptError = scripts.scriptError, !scriptError.isEmpty {
                        failLines.append("- **Script Error:** \(scriptError)")
                    }
                    let failedTests = scripts.tests.filter { !$0.passed }
                    if !failedTests.isEmpty {
                        failLines.append("- **Failed Script Tests (\(failedTests.count)):**")
                        for test in failedTests {
                            let detail = test.error.map { ": \($0)" } ?? ""
                            failLines.append("  - \(test.name)\(detail)")
                        }
                    }
                }
            }
            sections.append(failLines.joined(separator: "\n"))
        }

        return sections.joined(separator: "\n\n") + "\n"
    }

    // MARK: - Formatting helpers

    private static func formatSeconds(_ ms: Int) -> String {
        let seconds = Double(max(0, ms)) / 1000.0
        return String(format: "%.3f", seconds)
    }

    private static func formatDuration(_ ms: Int) -> String {
        if ms >= 1000 {
            let seconds = Double(ms) / 1000.0
            return String(format: "%.2f s", seconds)
        }
        return "\(max(0, ms)) ms"
    }

    private static func iso8601String(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private static func junitFailureType(for result: RequestRunResult) -> String {
        if result.error != nil { return "ExecutionError" }
        if let spec = result.specValidation, !spec.matchesSpec { return "OpenAPIValidationFailure" }
        if let scripts = result.scripts, !scripts.allPassed { return "ScriptAssertionFailure" }
        if let status = result.status, !(200...399).contains(status) { return "HTTPStatusFailure" }
        return "AssertionFailure"
    }

    private static func junitFailureDetails(for result: RequestRunResult) -> String {
        var parts: [String] = []
        parts.append("Request: \(result.method) \(result.url)")
        if let status = result.status {
            let reasonText = result.reason.map { $0.isEmpty ? "" : " \($0)" } ?? ""
            parts.append("Status: \(status)\(reasonText)")
        }
        if let error = result.error, !error.isEmpty {
            parts.append("Error: \(error)")
        }
        if let spec = result.specValidation, !spec.matchesSpec {
            parts.append("OpenAPI validation findings (\(spec.findings.count)) against \(spec.operation):")
            for f in spec.findings {
                parts.append("  - [\(f.rule)] \(f.pointer): \(f.message)")
            }
        }
        if let scripts = result.scripts, !scripts.allPassed {
            if let scriptError = scripts.scriptError, !scriptError.isEmpty {
                parts.append("Script error: \(scriptError)")
            }
            for t in scripts.tests where !t.passed {
                let err = t.error.map { " (\($0))" } ?? ""
                parts.append("  - FAIL \(t.name)\(err)")
            }
        }
        return parts.joined(separator: "\n")
    }

    private static func xmlEscape(_ raw: String) -> String {
        var out = ""
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&apos;"
            default:
                // Strip illegal XML 1.0 control characters while preserving tab, LF, CR.
                let v = scalar.value
                if v == 0x09 || v == 0x0A || v == 0x0D || (v >= 0x20 && v <= 0xD7FF) || (v >= 0xE000 && v <= 0xFFFD) || (v >= 0x10000 && v <= 0x10FFFF) {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }
}
