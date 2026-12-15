import Foundation
import SpeclyCore
import SpeclyOpenAPI

/// Matches captured HTTP requests against an attached OpenAPI spec and runs live response validation.
public struct OpenAPITrafficMatcher: Sendable {
    public let spec: APISpec
    public let validator: ResponseValidator
    private let serverBasePaths: [String]

    public init(parsed: ParsedSpec) {
        self.spec = parsed.spec
        self.validator = ResponseValidator(parsed)
        self.serverBasePaths = Self.extractServerBasePaths(from: parsed.spec.servers)
    }

    public init(spec: APISpec, validator: ResponseValidator) {
        self.spec = spec
        self.validator = validator
        self.serverBasePaths = Self.extractServerBasePaths(from: spec.servers)
    }

    /// Finds the best matching OpenAPI operation for `(method, path)` and validates the response sample.
    public func validate(
        method: String,
        path: String,
        status: Int,
        contentType: String?,
        body: Data
    ) -> CapturedSpecValidation? {
        guard let operation = matchOperation(method: method, path: path) else {
            return nil
        }
        let sample = ResponseSample(status: status, contentType: contentType, body: body)
        let report = validator.validate(sample, for: operation)
        return CapturedSpecValidation(
            operationMethod: operation.method.rawValue.uppercased(),
            operationPath: operation.path,
            operationId: operation.operationId,
            summary: operation.summary,
            matchedStatus: report.matchedStatus,
            matchedMediaType: report.matchedMediaType,
            schemaPointer: report.schemaPointer,
            findings: report.findings
        )
    }

    /// Matches a concrete HTTP method and request path (including optional query string) to an `APIOperation`.
    public func matchOperation(method rawMethod: String, path rawPath: String) -> APIOperation? {
        let lower = rawMethod.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard let httpMethod = HTTPMethod(rawValue: lower) else { return nil }

        let strippedPath = Self.stripQueryAndFragment(rawPath)
        let candidatePaths = Self.candidateRequestPaths(for: strippedPath, serverBasePaths: serverBasePaths)

        var bestMatch: (operation: APIOperation, literalCount: Int, exact: Bool)?

        for candidate in candidatePaths {
            let candidateSegments = Self.pathSegments(candidate)
            for operation in spec.operations where operation.method == httpMethod {
                if operation.path == candidate {
                    return operation
                }
                let templateSegments = Self.pathSegments(operation.path)
                guard templateSegments.count == candidateSegments.count else { continue }

                var matched = true
                var literalCount = 0
                for (templateSeg, actualSeg) in zip(templateSegments, candidateSegments) {
                    if Self.isTemplateParameter(templateSeg) {
                        if actualSeg.isEmpty {
                            matched = false
                            break
                        }
                    } else if templateSeg == actualSeg {
                        literalCount += 1
                    } else {
                        matched = false
                        break
                    }
                }
                guard matched else { continue }

                let isExact = literalCount == templateSegments.count
                if let current = bestMatch {
                    if (isExact && !current.exact) || (isExact == current.exact && literalCount > current.literalCount) {
                        bestMatch = (operation, literalCount, isExact)
                    }
                } else {
                    bestMatch = (operation, literalCount, isExact)
                }
            }
        }

        return bestMatch?.operation
    }

    // MARK: - Helpers

    private static func stripQueryAndFragment(_ rawPath: String) -> String {
        var path = rawPath
        if let hash = path.firstIndex(of: "#") {
            path = String(path[..<hash])
        }
        if let query = path.firstIndex(of: "?") {
            path = String(path[..<query])
        }
        if path.isEmpty { return "/" }
        if !path.hasPrefix("/") { return "/" + path }
        return path
    }

    private static func candidateRequestPaths(for path: String, serverBasePaths: [String]) -> [String] {
        var out: [String] = [path]
        for base in serverBasePaths where !base.isEmpty && base != "/" {
            if path == base {
                out.append("/")
            } else if path.hasPrefix(base + "/") {
                let trimmed = String(path.dropFirst(base.count))
                if !out.contains(trimmed) {
                    out.append(trimmed)
                }
            }
        }
        return out
    }

    private static func extractServerBasePaths(from servers: [Server]) -> [String] {
        var paths: [String] = []
        for server in servers {
            var resolved = server.url
            for variable in server.variables {
                resolved = resolved.replacingOccurrences(of: "{\(variable.name)}", with: variable.defaultValue)
            }
            let basePath: String
            if let comps = URLComponents(string: resolved), !comps.path.isEmpty {
                basePath = comps.path
            } else if resolved.hasPrefix("/") {
                basePath = resolved
            } else {
                continue
            }
            var normalized = basePath
            while normalized.count > 1 && normalized.hasSuffix("/") {
                normalized.removeLast()
            }
            if normalized != "/", !paths.contains(normalized) {
                paths.append(normalized)
            }
        }
        return paths.sorted { $0.count > $1.count }
    }

    private static func pathSegments(_ path: String) -> [String] {
        path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    private static func isTemplateParameter(_ segment: String) -> Bool {
        segment.hasPrefix("{") && segment.hasSuffix("}") && segment.count >= 3
    }
}
