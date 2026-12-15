import Foundation
import SpeclyCore
import SpeclyPlugins

/// Bridges live/mock requests in `AppModel` to `SpeclyPlugins` for code generation and dynamic template expansion.
@MainActor
extension AppModel {
    /// Builds a normalized `CodeGenRequest` for the selected request.
    ///
    /// When `maskSecrets` is true (default), secret variables and auth credentials remain `{{placeholders}}`
    /// so no Keychain value or session token is leaked into generated snippets.
    func codeGenRequest(maskSecrets: Bool) -> CodeGenRequest? {
        if !isLive {
            return mockCodeGenRequest(maskSecrets: maskSecrets)
        }
        guard let draft = currentDraft, let live else { return nil }

        var request = draft.resolved(baseURL: baseURL)
        request.body = draft.resolvedBody(readingBase64: false)

        let id = draft.operationID
        let tag = live.operations[id]?.tags.first ?? currentTag
        let auth = authStore?.effectiveAuth(operation: id, tag: tag).auth ?? .none
        let resolver = authStore?.resolver(
            identity: activeIdentity,
            environment: baseURL,
            run: runVariables,
            operation: id,
            tag: tag
        )

        let lookup = Self.makeCodeGenLookup(resolver: resolver, maskSecrets: maskSecrets)

        // Resolve templates across URL, headers, and body without failing on undefined placeholders.
        if request.url.contains("{{") {
            request.url = Self.resolveBestEffort(request.url, lookup: lookup)
        }
        request.headers = request.headers.map { header in
            guard header.value.contains("{{") else { return header }
            return HTTPHeader(header.name, Self.resolveBestEffort(header.value, lookup: lookup))
        }
        request.body = Self.resolveBestEffortBody(request.body, lookup: lookup)

        // Apply effective auth header/query, masking secrets as placeholders when requested.
        let hasHeader = { (name: String) in
            request.headers.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        switch auth {
        case .none, .inherit:
            break
        case let .bearer(token):
            if !hasHeader("Authorization") {
                let value: String
                if maskSecrets {
                    value = token.contains("{{") ? Self.resolveBestEffort(token, lookup: lookup) : "{{accessToken}}"
                } else {
                    value = Self.resolveBestEffort(token, lookup: lookup)
                }
                request.headers.append(HTTPHeader("Authorization", "Bearer \(value)"))
            }
        case let .basic(username, password):
            if !hasHeader("Authorization") {
                if maskSecrets {
                    request.headers.append(HTTPHeader("Authorization", "Basic {{credentials}}"))
                } else {
                    let u = Self.resolveBestEffort(username, lookup: lookup)
                    let p = Self.resolveBestEffort(password, lookup: lookup)
                    let encoded = Data("\(u):\(p)".utf8).base64EncodedString()
                    request.headers.append(HTTPHeader("Authorization", "Basic \(encoded)"))
                }
            }
        case let .apiKey(name, value, location):
            let resolvedName = Self.resolveBestEffort(name, lookup: lookup)
            let resolvedValue: String
            if maskSecrets {
                resolvedValue = value.contains("{{") ? Self.resolveBestEffort(value, lookup: lookup) : "{{apiKey}}"
            } else {
                resolvedValue = Self.resolveBestEffort(value, lookup: lookup)
            }
            switch location {
            case .header:
                if !hasHeader(resolvedName) {
                    request.headers.append(HTTPHeader(resolvedName, resolvedValue))
                }
            case .query:
                request.url = VariableResolver.appendQuery([(resolvedName, resolvedValue)], to: request.url)
            }
        case .login, .oauth2:
            if !hasHeader("Authorization") {
                request.headers.append(HTTPHeader("Authorization", "Bearer {{accessToken}}"))
            }
        case let .awsSigV4(settings):
            if !hasHeader("Authorization") {
                let region = Self.resolveBestEffort(settings.region, lookup: lookup)
                let service = Self.resolveBestEffort(settings.service, lookup: lookup)
                let accessKey = maskSecrets ? "{{awsAccessKeyId}}" : Self.resolveBestEffort(settings.accessKeyID, lookup: lookup)
                request.headers.append(HTTPHeader(
                    "Authorization",
                    "AWS4-HMAC-SHA256 Credential=\(accessKey)/<date>/\(region)/\(service)/aws4_request, SignedHeaders=host;x-amz-date, Signature=<computed>"
                ))
            }
        }

        var codeGen = CodeGenRequest(resolved: request)
        if maskSecrets, let resolver {
            let secretValues = Self.collectSecretValues(from: resolver)
            if !secretValues.isEmpty {
                codeGen = codeGen.redacting(secrets: secretValues)
            }
        }
        return codeGen
    }

    private func mockCodeGenRequest(maskSecrets: Bool) -> CodeGenRequest? {
        guard let selected = selectedRequest else { return nil }
        let base = environment.isProduction ? "https://api.example.com" : "http://localhost:3000"
        let headers = [
            CodeGenKeyValue(name: "Accept", value: "application/json"),
            CodeGenKeyValue(name: "Authorization", value: maskSecrets ? "Bearer {{accessToken}}" : "Bearer demo_token_local"),
        ]
        let sampleBody: String? = ["POST", "PUT", "PATCH"].contains(selected.method.rawValue)
            ? #"{"name":"Sample Item","active":true}"#
            : nil
        return CodeGenRequest(
            method: selected.method.rawValue,
            url: base + selected.path,
            headers: headers,
            body: sampleBody,
            contentType: sampleBody != nil ? "application/json" : nil
        )
    }

    /// Expands dynamic template functions (`{{uuid()}}`, `{{timestamp()}}`, etc.) on path, query, and header
    /// values of a `RequestDraft` before URL assembly.
    nonisolated static func expandDynamicTemplates(
        in draft: RequestDraft,
        registry: PluginRegistry,
        resolver: VariableResolver?
    ) async -> RequestDraft {
        guard registry.hasEnabledTemplateFunctions else { return draft }
        let lookup = makeTemplateSecretLookup(resolver: resolver)
        var copy = draft
        for idx in copy.params.indices where copy.params[idx].enabled && copy.params[idx].value.contains("{{") {
            let expanded = await PluginTemplateExpander.expand(
                copy.params[idx].value,
                registry: registry,
                secretLookup: lookup
            )
            if expanded != copy.params[idx].value {
                copy.params[idx].value = expanded
                copy.params[idx].rawValue = nil
            }
        }
        if let overrideURL = copy.urlOverride, overrideURL.contains("{{") {
            copy.urlOverride = await PluginTemplateExpander.expand(overrideURL, registry: registry, secretLookup: lookup)
        }
        if let diskURL = copy.diskURLTemplate, diskURL.contains("{{") {
            copy.diskURLTemplate = await PluginTemplateExpander.expand(diskURL, registry: registry, secretLookup: lookup)
        }
        return copy
    }

    /// Expands dynamic template functions (`{{uuid()}}`, `{{timestamp()}}`, etc.) on URL, headers, and body
    /// of a `ResolvedRequest`.
    nonisolated static func expandDynamicTemplates(
        in request: ResolvedRequest,
        registry: PluginRegistry,
        resolver: VariableResolver?
    ) async -> ResolvedRequest {
        guard registry.hasEnabledTemplateFunctions else { return request }
        let lookup = makeTemplateSecretLookup(resolver: resolver)
        return await PluginTemplateExpander.expandRequest(request, registry: registry, secretLookup: lookup)
    }

    /// Lookup closure passed to `PluginTemplateExpander` so arguments like `hmacSha256(apiSecret, payload)`
    /// can read variables and Keychain secrets from the active request scope.
    private nonisolated static func makeTemplateSecretLookup(resolver: VariableResolver?) -> (@Sendable (String) -> String?)? {
        guard let resolver else { return nil }
        return { name in
            for scope in resolver.scopes {
                guard let entry = scope.values[name] else { continue }
                switch entry {
                case let .plain(raw):
                    return (try? resolver.resolve(raw, location: "template-arg")) ?? raw
                case let .literal(text):
                    return text
                case let .secret(key):
                    return (try? resolver.secrets.secret(for: key)) ?? nil
                }
            }
            return nil
        }
    }

    // MARK: - Best-Effort CodeGen Resolution Helpers

    private nonisolated static func makeCodeGenLookup(
        resolver: VariableResolver?,
        maskSecrets: Bool
    ) -> (String) -> String? {
        guard let resolver else { return { _ in nil } }
        return { name in
            for scope in resolver.scopes {
                guard let entry = scope.values[name] else { continue }
                switch entry {
                case let .plain(raw):
                    return raw
                case let .literal(text):
                    return text
                case let .secret(key):
                    if maskSecrets {
                        return "{{\(name)}}"
                    }
                    return (try? resolver.secrets.secret(for: key)) ?? "{{\(name)}}"
                }
            }
            return nil
        }
    }

    private nonisolated static func collectSecretValues(from resolver: VariableResolver) -> [String: String] {
        var result: [String: String] = [:]
        for scope in resolver.scopes {
            for (name, value) in scope.values where result[name] == nil {
                if case let .secret(key) = value,
                   let secret = (try? resolver.secrets.secret(for: key)) ?? nil,
                   !secret.isEmpty {
                    result[name] = secret
                }
            }
        }
        return result
    }

    private nonisolated static func resolveBestEffort(_ text: String, lookup: (String) -> String?) -> String {
        var out = ""
        var rest = Substring(text)
        while let open = rest.range(of: "{{") {
            out += rest[..<open.lowerBound]
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: "}}") else {
                out += rest[open.lowerBound...]
                return out
            }
            let rawInner = afterOpen[..<close.lowerBound]
            let trimmed = rawInner.trimmingCharacters(in: .whitespaces)
            // Keep function calls and undefined variables untouched.
            if trimmed.isEmpty || trimmed.contains("(") || trimmed.contains(where: { $0.isWhitespace || $0 == "{" || $0 == "}" }) {
                out += "{{\(rawInner)}}"
            } else if let resolved = lookup(trimmed) {
                out += resolved
            } else {
                out += "{{\(rawInner)}}"
            }
            rest = afterOpen[close.upperBound...]
        }
        out += rest
        return out
    }

    private nonisolated static func resolveBestEffortBody(_ body: Body, lookup: (String) -> String?) -> Body {
        switch body {
        case .none, .file:
            return body
        case let .json(text):
            return text.contains("{{") ? .json(resolveBestEffort(text, lookup: lookup)) : body
        case let .raw(content, contentType):
            return content.contains("{{") ? .raw(content: resolveBestEffort(content, lookup: lookup), contentType: contentType) : body
        case let .formURLEncoded(fields):
            return .formURLEncoded(fields.map { field in
                guard field.enabled, field.value.contains("{{") else { return field }
                var copy = field
                copy.value = resolveBestEffort(field.value, lookup: lookup)
                return copy
            })
        case let .multipart(parts):
            return .multipart(parts.map { part in
                guard part.enabled, case let .text(text) = part.content, text.contains("{{") else { return part }
                var copy = part
                copy.content = .text(resolveBestEffort(text, lookup: lookup))
                return copy
            })
        case let .graphql(query, variables, operationName):
            return .graphql(
                query: query.contains("{{") ? resolveBestEffort(query, lookup: lookup) : query,
                variables: variables.map { $0.contains("{{") ? resolveBestEffort($0, lookup: lookup) : $0 },
                operationName: operationName.map { $0.contains("{{") ? resolveBestEffort($0, lookup: lookup) : $0 }
            )
        }
    }
}
