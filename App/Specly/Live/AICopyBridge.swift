import AppKit
import Foundation
import SpeclyCore

/// Bridges the Mac app's response display and live request state to ``BugReportExport``.
@MainActor
enum AICopyBridge {
    /// Builds a redacted Markdown bug report for the currently displayed response and copies it
    /// to the general pasteboard.
    @discardableResult
    static func copyForAI(model: AppModel, sample: ResponseDisplay) -> Bool {
        let text = markdown(model: model, sample: sample)
        guard !text.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return true
    }

    static func markdown(model: AppModel, sample: ResponseDisplay) -> String {
        BugReportExport.markdown(report(model: model, sample: sample))
    }

    static func report(model: AppModel, sample: ResponseDisplay) -> BugReportExport.Report {
        let parsed = parseRequestHead(sample.requestHead)
        let method: String
        let url: String
        let requestHeaders: [HTTPHeader]
        let requestBody: String?
        let curlCommand: String?

        if model.isLive, let draft = model.currentDraft {
            let resolved = draft.resolved(baseURL: model.baseURL)
            method = resolved.method
            url = resolved.url
            requestHeaders = parsed.headers.isEmpty ? resolved.headers : parsed.headers
            if let parsedBody = parsed.body, !parsedBody.isEmpty {
                requestBody = parsedBody
            } else if draft.bodyKind == .text, !draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                requestBody = draft.body
            } else {
                requestBody = nil
            }
            curlCommand = model.curlCommand()?.multiLine
        } else {
            method = model.selectedRequest?.method.rawValue ?? parsed.method ?? "GET"
            if let host = parsed.headers.first(named: "host"), let path = parsed.target {
                let scheme = host.hasPrefix("localhost") || host.hasPrefix("127.0.0.1") ? "http" : "https"
                url = path.hasPrefix("http://") || path.hasPrefix("https://") ? path : "\(scheme)://\(host)\(path)"
            } else {
                let path = model.selectedRequest?.path ?? "/users/{id}"
                url = "https://\(MockData.serverURL)\(path)"
            }
            requestHeaders = parsed.headers.isEmpty
                ? MockData.headers.filter(\.enabled).map { HTTPHeader($0.name, $0.value) }
                : parsed.headers
            requestBody = parsed.body
            curlCommand = nil
        }

        let findings = sample.issues.map { issue in
            BugReportExport.Finding(
                field: issue.field,
                message: issue.message,
                severity: issue.kind == .warning ? .warning : .mismatch
            )
        }

        let statusText = sample.statusText.isEmpty ? HTTPStatusText.phrase(sample.statusCode) : sample.statusText
        let responseBody = sample.rawBody ?? JSONDocument.strippingGhostLines(sample.body)

        return BugReportExport.Report(
            method: method,
            url: url,
            statusCode: sample.statusCode,
            statusText: statusText,
            durationMs: sample.durationMs,
            httpVersion: sample.httpVersion,
            checkedAgainst: sample.checkedAgainst,
            findings: findings,
            totalFindingCount: sample.totalIssueCount,
            requestHeaders: requestHeaders,
            requestBody: requestBody,
            curlCommand: curlCommand,
            responseHeaders: sample.headers.map { HTTPHeader($0.0, $0.1) },
            responseBody: responseBody,
            responseBodyByteCount: sample.sizeBytes,
            secrets: collectSecrets(model: model)
        )
    }

    // MARK: Private helpers

    /// Gathers active secret values (environment, identity, run variables, and session tokens) so
    /// ``BugReportExport`` and ``ResponseSnapshot`` scrub them everywhere, even if echoed back by the server.
    static func collectSecrets(model: AppModel) -> [BugReportExport.SecretEntry] {
        var entries: [BugReportExport.SecretEntry] = []

        // 1. Secret run variables captured in memory.
        for (name, variable) in model.runVariables.values where variable.secret && !variable.value.isEmpty {
            entries.append(.init(value: variable.value, placeholderName: name))
        }

        // 2. Stored Keychain / in-memory secrets for the current server and identity.
        if let store = model.authStore {
            let env = store.environment(model.baseURL)
            for variable in env.variables where variable.secret {
                let key = SecretKey(collection: store.sourceID, environment: model.baseURL, name: variable.name)
                if let value = (try? store.secrets.secret(for: key)) ?? nil, !value.isEmpty {
                    entries.append(.init(value: value, placeholderName: variable.name))
                }
            }
            if let identityName = model.activeIdentity,
               let identity = env.identities.first(where: { $0.name == identityName }) {
                for variable in identity.variables where variable.secret {
                    let key = SecretKey.identity(
                        collection: store.sourceID,
                        environment: model.baseURL,
                        identity: identity.name,
                        name: variable.name
                    )
                    if let value = (try? store.secrets.secret(for: key)) ?? nil, !value.isEmpty {
                        entries.append(.init(value: value, placeholderName: variable.name))
                    }
                }
            }
        }

        // 3. Active session token state (access token, refresh token, session cookies).
        if let token = model.tokenStatus {
            if let access = token.accessToken, !access.isEmpty {
                entries.append(.init(value: access, placeholderName: "accessToken"))
            }
            if let refresh = token.refreshToken, !refresh.isEmpty {
                entries.append(.init(value: refresh, placeholderName: "refreshToken"))
            }
            for cookie in token.cookies where !cookie.value.isEmpty {
                entries.append(.init(value: cookie.value))
            }
        }

        // 4. Literal AWS SigV4 secrets if typed inline instead of via {{secret}} variables.
        if case let .awsSigV4(settings) = model.effectiveAuth.auth {
            if !settings.secretAccessKey.isEmpty, !BugReportExport.isOnlyTemplates(settings.secretAccessKey) {
                entries.append(.init(value: settings.secretAccessKey))
            }
            if let st = settings.sessionToken, !st.isEmpty, !BugReportExport.isOnlyTemplates(st) {
                entries.append(.init(value: st))
            }
        }

        return entries
    }

    private struct ParsedHead {
        var method: String?
        var target: String?
        var headers: [HTTPHeader] = []
        var body: String?
    }

    /// Parses an HTTP/1.1 or HTTP/2 request head (`METHOD /path HTTP/1.1\nHeader: Value\n\nBody`).
    private static func parseRequestHead(_ raw: String) -> ParsedHead {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        guard !normalized.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return ParsedHead()
        }
        let headAndBody = normalized.components(separatedBy: "\n\n")
        let headLines = (headAndBody.first ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var parsed = ParsedHead()

        if let requestLine = headLines.first {
            let tokens = requestLine.split(separator: " ", omittingEmptySubsequences: true)
            if tokens.count >= 2, !requestLine.contains(":") {
                parsed.method = String(tokens[0])
                parsed.target = String(tokens[1])
            }
        }

        let startIndex = parsed.method == nil ? 0 : 1
        for line in headLines.dropFirst(startIndex) {
            guard !line.isEmpty, let colon = line.firstIndex(of: ":") else { continue }
            let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            // Skip HTTP/2 pseudo-headers like `:method`, `:path`, `:scheme`, `:authority`.
            if name.isEmpty || name.hasPrefix(":") { continue }
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            parsed.headers.append(HTTPHeader(name, value))
        }

        if headAndBody.count > 1 {
            let bodyText = headAndBody.dropFirst().joined(separator: "\n\n")
            if !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parsed.body = bodyText
            }
        }
        return parsed
    }
}
