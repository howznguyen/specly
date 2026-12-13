/// Attribute order per Paw Core Data model version (`LMDocumentVersion2`...`LMDocumentVersion11`).
///
/// In a Core Data binary store, `NSAttributeValues` is positional: the superentity's attributes sorted by name, then
/// the entity's own attributes sorted by name, followed by slots for to-one relationships. These names are facts about
/// the `.paw` binary format (extracted once from Paw's `LMDocument.momd`); no Paw code or model file is needed at
/// runtime.
enum PawSchemas {
    static let supportedVersions = 2...11

    static let table: [Int: [String: [String]]] = [
        2: [
            "LMEnvironment": ["name"],
            "LMEnvironmentVariable": ["name", "uuid"],
            "LMEnvironmentVariableValue": ["value"],
            "LMKeyValue": ["enabled", "name", "order", "value"],
            "LMRequest": ["name", "order", "body", "followRedirects", "method", "redirectAuthorization", "redirectMethod", "timeoutInterval", "url", "uuid"],
            "LMRequestGroup": ["name", "order", "baseUrl"],
            "LMRequestTreeItem": ["name", "order"],
        ],
        3: [
            "LMCookieJar": ["name", "order", "uuid"],
            "LMEnvironment": ["name", "order", "uuid"],
            "LMEnvironmentDomain": ["name", "order", "uuid"],
            "LMEnvironmentVariable": ["name", "order", "uuid"],
            "LMEnvironmentVariableValue": ["value"],
            "LMKeyValue": ["enabled", "name", "order", "value"],
            "LMRequest": ["name", "order", "body", "followRedirects", "method", "redirectAuthorization", "redirectMethod", "sendCookies", "storeCookies", "timeoutInterval", "url", "uuid"],
            "LMRequestGroup": ["name", "order", "baseUrl", "uuid"],
            "LMRequestTreeItem": ["name", "order"],
        ],
        4: [
            "LMCookieJar": ["name", "order", "uuid"],
            "LMEnvironment": ["name", "order", "uuid"],
            "LMEnvironmentDomain": ["name", "order", "uuid"],
            "LMEnvironmentVariable": ["name", "order", "uuid"],
            "LMEnvironmentVariableValue": ["value"],
            "LMKeyValue": ["enabled", "name", "order", "value"],
            "LMRequest": ["name", "notes", "order", "body", "clientCertificate", "followRedirects", "method", "redirectAuthorization", "redirectMethod", "sendCookies", "storeCookies", "timeoutInterval", "url", "uuid"],
            "LMRequestGroup": ["name", "notes", "order", "baseUrl", "uuid"],
            "LMRequestTreeItem": ["name", "notes", "order"],
        ],
        5: [
            "LMCookieJar": ["name", "order", "uuid"],
            "LMDocumentInfo": ["encryptionKeyHash", "projectCommitBranch", "projectCommitSha", "projectCommitTree", "projectHistoryGraph", "projectId", "projectInfo", "projectIsSynced", "projectMergeData", "uuid"],
            "LMEnvironment": ["name", "order", "uuid"],
            "LMEnvironmentDomain": ["name", "order", "uuid"],
            "LMEnvironmentVariable": ["name", "order", "uuid"],
            "LMEnvironmentVariableValue": ["uuid", "value"],
            "LMKeyValue": ["enabled", "name", "order", "uuid", "value"],
            "LMRequest": ["name", "notes", "order", "uuid", "body", "clientCertificate", "followRedirects", "method", "redirectAuthorization", "redirectMethod", "sendCookies", "storeCookies", "timeoutInterval", "url"],
            "LMRequestGroup": ["name", "notes", "order", "uuid", "baseUrl"],
            "LMRequestTreeItem": ["name", "notes", "order", "uuid"],
        ],
        6: [
            "LMCookieJar": ["name", "order", "uuid"],
            "LMDocumentInfo": ["encryptionKeyHash", "projectCommitBranch", "projectCommitSha", "projectCommitTree", "projectHistoryGraph", "projectId", "projectInfo", "projectIsSynced", "projectMergeData", "uuid"],
            "LMEnvironment": ["name", "order", "uuid"],
            "LMEnvironmentDomain": ["name", "order", "uuid"],
            "LMEnvironmentVariable": ["name", "order", "uuid"],
            "LMEnvironmentVariableValue": ["uuid", "value"],
            "LMKeyValue": ["enabled", "mode", "name", "order", "uuid", "value"],
            "LMRequest": ["name", "notes", "order", "uuid", "body", "clientCertificate", "followRedirects", "method", "redirectAuthorization", "redirectMethod", "sendCookies", "storeCookies", "timeoutInterval", "url"],
            "LMRequestGroup": ["name", "notes", "order", "uuid", "baseUrl"],
            "LMRequestTreeItem": ["name", "notes", "order", "uuid"],
        ],
        7: [
            "LMCookieJar": ["name", "order", "uuid"],
            "LMDocumentInfo": ["encryptionKeyHash", "projectCommitBranch", "projectCommitSha", "projectCommitTree", "projectHistoryGraph", "projectId", "projectInfo", "projectIsSynced", "projectMergeData", "uuid"],
            "LMEnvironment": ["name", "order", "uuid"],
            "LMEnvironmentDomain": ["name", "order", "uuid"],
            "LMEnvironmentVariable": ["name", "order", "uuid"],
            "LMEnvironmentVariableValue": ["uuid", "value"],
            "LMKeyValue": ["enabled", "mode", "name", "order", "uuid", "value"],
            "LMRequest": ["name", "notes", "order", "uuid", "body", "clientCertificate", "followRedirects", "method", "redirectAuthorization", "redirectMethod", "sendCookies", "storeCookies", "timeoutInterval", "url"],
            "LMRequestGroup": ["name", "notes", "order", "uuid", "baseUrl"],
            "LMRequestTreeItem": ["name", "notes", "order", "uuid"],
            "LMRequestVariable": ["name", "notes", "required", "schema", "type", "uuid", "value"],
        ],
        8: [
            "LMCookieJar": ["name", "order", "uuid"],
            "LMDocumentInfo": ["encryptionKeyHash", "projectCommitBranch", "projectCommitSha", "projectCommitTree", "projectHistoryGraph", "projectId", "projectInfo", "projectIsSynced", "projectMergeData", "uuid"],
            "LMEnvironment": ["name", "order", "uuid"],
            "LMEnvironmentDomain": ["name", "order", "uuid"],
            "LMEnvironmentVariable": ["name", "order", "uuid"],
            "LMEnvironmentVariableValue": ["uuid", "value"],
            "LMKeyValue": ["enabled", "mode", "name", "order", "uuid", "value"],
            "LMRequest": ["name", "notes", "order", "uuid", "body", "clientCertificate", "followRedirects", "method", "redirectAuthorization", "redirectMethod", "sendAutomaticContentTypeHeader", "sendCookies", "sendUserAgentHeader", "storeCookies", "timeoutInterval", "url"],
            "LMRequestGroup": ["name", "notes", "order", "uuid", "baseUrl"],
            "LMRequestTreeItem": ["name", "notes", "order", "uuid"],
            "LMRequestVariable": ["name", "notes", "required", "schema", "type", "uuid", "value"],
        ],
        9: [
            "LMCookieJar": ["name", "order", "uuid"],
            "LMDocumentInfo": ["encryptionKeyHash", "projectCommitBranch", "projectCommitSha", "projectCommitTree", "projectHistoryGraph", "projectId", "projectInfo", "projectIsSynced", "projectMergeData", "uuid"],
            "LMEnvironment": ["name", "order", "uuid"],
            "LMEnvironmentDomain": ["name", "order", "uuid"],
            "LMEnvironmentVariable": ["name", "order", "uuid"],
            "LMEnvironmentVariableValue": ["uuid", "value"],
            "LMKeyValue": ["enabled", "mode", "name", "order", "uuid", "value"],
            "LMRequest": ["name", "notes", "order", "uuid", "body", "clientCertificate", "confirmBeforeSending", "followRedirects", "method", "redirectAuthorization", "redirectMethod", "sendAutomaticContentTypeHeader", "sendCookies", "sendUserAgentHeader", "storeCookies", "timeoutInterval", "url"],
            "LMRequestGroup": ["name", "notes", "order", "uuid", "baseUrl"],
            "LMRequestTreeItem": ["name", "notes", "order", "uuid"],
            "LMRequestVariable": ["name", "notes", "order", "required", "schema", "type", "uuid", "value"],
        ],
        10: [
            "LMCookieJar": ["name", "order", "uuid"],
            "LMDocumentInfo": ["encryptionKeyHash", "projectCommitBranch", "projectCommitSha", "projectCommitTree", "projectHistoryGraph", "projectId", "projectInfo", "projectIsSynced", "projectMergeData", "uuid"],
            "LMEnvironment": ["name", "order", "uuid"],
            "LMEnvironmentDomain": ["name", "order", "uuid"],
            "LMEnvironmentVariable": ["name", "order", "uuid"],
            "LMEnvironmentVariableValue": ["uuid", "value"],
            "LMKeyValue": ["enabled", "mode", "name", "order", "uuid", "value"],
            "LMRequest": ["name", "notes", "order", "uuid", "body", "clientCertificate", "confirmBeforeSending", "followRedirects", "method", "redirectAuthorization", "redirectMethod", "sendAutomaticContentTypeHeader", "sendCookies", "sendUserAgentHeader", "storeCookies", "test", "testResultsDisplayOptions", "timeoutInterval", "url"],
            "LMRequestGroup": ["name", "notes", "order", "uuid", "baseUrl"],
            "LMRequestTreeItem": ["name", "notes", "order", "uuid"],
            "LMRequestVariable": ["name", "notes", "order", "required", "schema", "type", "uuid", "value"],
        ],
        11: [
            "LMCookieJar": ["name", "order", "uuid"],
            "LMDocumentInfo": ["encryptionKeyHash", "projectCommitBranch", "projectCommitSha", "projectCommitTree", "projectHistoryGraph", "projectId", "projectInfo", "projectIsSynced", "projectMergeData", "uuid"],
            "LMEnvironment": ["name", "order", "uuid"],
            "LMEnvironmentDomain": ["name", "order", "uuid"],
            "LMEnvironmentVariable": ["name", "order", "uuid"],
            "LMEnvironmentVariableValue": ["uuid", "value"],
            "LMKeyValue": ["enabled", "mode", "name", "order", "uuid", "value"],
            "LMRequest": ["name", "notes", "order", "uuid", "body", "clientCertificate", "confirmBeforeSending", "followRedirects", "method", "redirectAuthorization", "redirectMethod", "sendAutomaticContentTypeHeader", "sendCookies", "sendUserAgentHeader", "storeCookies", "test", "testResultsDisplayOptions", "timeoutInterval", "url", "useLessStrictPercentEncoding"],
            "LMRequestGroup": ["name", "notes", "order", "uuid", "baseUrl"],
            "LMRequestTreeItem": ["name", "notes", "order", "uuid"],
            "LMRequestVariable": ["name", "notes", "order", "required", "schema", "type", "uuid", "value"],
        ],
    ]

    static func attributes(for entity: String, valueCount: Int, version: Int) -> [String]? {
        guard let names = table[version]?[entity], valueCount >= names.count else { return nil }
        return names
    }
}
