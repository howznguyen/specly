import AppKit
import Foundation
import Observation
import SpeclyCore
import SpeclyOpenAPI
import SpeclyProxy
import UniformTypeIdentifiers

/// Checks whether the Capture Proxy plugin (`dev.specly.capture-proxy`) is enabled.
/// Enabled by default; respects `UserDefaults` key `plugins.disabled`.
enum CaptureProxyPluginGuard {
    static let pluginID = "dev.specly.capture-proxy"
    static let disabledPluginsKey = "plugins.disabled"

    static var isEnabled: Bool {
        let disabled = UserDefaults.standard.stringArray(forKey: disabledPluginsKey) ?? []
        return !disabled.contains(pluginID)
    }
}

/// View model driving the native macOS Local Capture Proxy window.
@MainActor
@Observable
final class CaptureProxyModel {
    enum InspectorTab: String, CaseIterable, Hashable {
        case response
        case request
        case headers
        case openAPI

        var title: String {
            switch self {
            case .response: String(localized: "Response")
            case .request: String(localized: "Request")
            case .headers: String(localized: "Headers")
            case .openAPI: String(localized: "OpenAPI")
            }
        }
    }

    static let methodFilterOptions = ["All", "GET", "POST", "PUT", "PATCH", "DELETE"]
    private static let maxStoredExchanges = 2000

    private static let portDefaultsKey = "specly.captureProxy.port"
    private static let sslDefaultsKey = "specly.captureProxy.sslDecryption"
    private static let mapLocalDefaultsKey = "specly.captureProxy.mapLocalRules"

    let appModel: AppModel

    // MARK: - Server & CA State

    private var server: CaptureProxyServer?
    private var streamTask: Task<Void, Never>?
    private var noticeTask: Task<Void, Never>?

    var isRunning = false
    var activePort: Int?
    var portText: String {
        didSet {
            if let parsed = Int(portText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(parsed) {
                UserDefaults.standard.set(parsed, forKey: Self.portDefaultsKey)
            }
        }
    }
    var sslDecryptionEnabled: Bool {
        didSet {
            UserDefaults.standard.set(sslDecryptionEnabled, forKey: Self.sslDefaultsKey)
            let enabled = sslDecryptionEnabled
            if let server {
                Task { await server.setSSLDecryptionEnabled(enabled) }
            }
        }
    }
    var allowInsecureUpstreamTLS = false {
        didSet {
            let allow = allowInsecureUpstreamTLS
            if let server {
                Task { await server.setAllowInsecureUpstreamTLS(allow) }
            }
        }
    }

    var caCertificatePath: URL?
    var caCertificatePEM: String = ""
    var caTrustCommand: String = ""
    var caError: String?

    // MARK: - Traffic, Rules & Filters

    var exchanges: [CapturedExchange] = []
    var selectedExchangeID: UUID?
    var inspectorTab: InspectorTab = .response

    var searchQuery: String = ""
    var methodFilter: String = "All"
    var driftOnly: Bool = false

    var mapLocalRules: [ProxyMapLocalRule] = [] {
        didSet {
            persistMapLocalRules()
            let rules = mapLocalRules
            if let server {
                Task { await server.setMapLocalRules(rules) }
            }
        }
    }

    // MARK: - Sheets & Notices

    var showingTrustCASheet = false
    var showingMapLocalSheet = false
    var errorMessage: String?
    var statusNotice: String?

    init(appModel: AppModel) {
        self.appModel = appModel
        let savedPort = UserDefaults.standard.integer(forKey: Self.portDefaultsKey)
        self.portText = String(savedPort > 0 && savedPort <= 65535 ? savedPort : 8888)
        if UserDefaults.standard.object(forKey: Self.sslDefaultsKey) != nil {
            self.sslDecryptionEnabled = UserDefaults.standard.bool(forKey: Self.sslDefaultsKey)
        } else {
            self.sslDecryptionEnabled = true
        }
        self.mapLocalRules = Self.loadMapLocalRules()
        loadCertificateAuthorityMetadata()
    }

    // MARK: - Derived State

    var effectivePort: Int {
        if let activePort { return activePort }
        if let parsed = Int(portText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(parsed) {
            return parsed
        }
        return 8888
    }

    var attachedSpecTitle: String? {
        guard let live = appModel.live, live.hasSpec else { return nil }
        return live.title
    }

    var canSaveToCollection: Bool {
        appModel.isDiskCollection
    }

    var activeMapLocalRuleCount: Int {
        mapLocalRules.filter(\.enabled).count
    }

    var capturedCount: Int { exchanges.count }

    var driftCount: Int {
        exchanges.filter { $0.specValidation?.matchesSpec == false }.count
    }

    var mappedLocalCount: Int {
        exchanges.filter(\.mappedLocally).count
    }

    var filteredExchanges: [CapturedExchange] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return exchanges.filter { item in
            if methodFilter != "All", item.method.caseInsensitiveCompare(methodFilter) != .orderedSame {
                return false
            }
            if driftOnly, item.specValidation?.matchesSpec != false {
                return false
            }
            if !query.isEmpty {
                let haystack = "\(item.host) \(item.path) \(item.fullURL) \(item.method)".lowercased()
                if !haystack.contains(query) {
                    return false
                }
            }
            return true
        }
    }

    var selectedExchange: CapturedExchange? {
        guard let selectedExchangeID else { return filteredExchanges.first }
        return exchanges.first { $0.id == selectedExchangeID } ?? filteredExchanges.first
    }

    var shellEnvCommand: String {
        let port = effectivePort
        if let caPath = caCertificatePath?.path {
            let quoted = "'" + caPath.replacingOccurrences(of: "'", with: "'\\''") + "'"
            return "export HTTP_PROXY=http://127.0.0.1:\(port) HTTPS_PROXY=http://127.0.0.1:\(port) NODE_EXTRA_CA_CERTS=\(quoted) SSL_CERT_FILE=\(quoted)"
        }
        return "export HTTP_PROXY=http://127.0.0.1:\(port) HTTPS_PROXY=http://127.0.0.1:\(port)"
    }

    // MARK: - Proxy Lifecycle

    func toggleRunning() {
        if isRunning {
            stop()
        } else {
            start()
        }
    }

    func start() {
        guard !isRunning else { return }
        errorMessage = nil

        guard let parsedPort = Int(portText.trimmingCharacters(in: .whitespaces)), (1...65535).contains(parsedPort) else {
            errorMessage = String(localized: "Enter a valid TCP port between 1 and 65535.")
            return
        }

        let config = CaptureProxyConfiguration(
            host: "127.0.0.1",
            port: parsedPort,
            sslDecryptionEnabled: sslDecryptionEnabled,
            allowInsecureUpstreamTLS: allowInsecureUpstreamTLS
        )
        let rules = mapLocalRules

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let ca = try ProxyCertificateAuthority()
                self.caCertificatePath = ca.caCertificatePath
                self.caCertificatePEM = ca.caCertificatePEM
                self.caTrustCommand = ca.macOSTrustCommand()
                self.caError = nil

                let proxy = try CaptureProxyServer(
                    configuration: config,
                    certificateAuthority: ca,
                    mapLocalRules: rules
                )
                if let live = self.appModel.live, live.hasSpec {
                    await proxy.attachOpenAPISpec(live.spec, validator: live.validator)
                }

                let stream = await proxy.exchanges()
                let bound = try await proxy.start(port: parsedPort)
                self.server = proxy
                self.activePort = bound
                self.portText = String(bound)
                self.isRunning = true

                self.streamTask?.cancel()
                self.streamTask = Task { @MainActor [weak self] in
                    for await exchange in stream {
                        guard let self, !Task.isCancelled else { break }
                        self.recordExchange(exchange)
                    }
                }
            } catch {
                self.isRunning = false
                self.activePort = nil
                self.errorMessage = error.localizedDescription
            }
        }
    }

    func stop() {
        streamTask?.cancel()
        streamTask = nil
        let runningServer = server
        server = nil
        isRunning = false
        activePort = nil
        if let runningServer {
            Task {
                await runningServer.stop()
            }
        }
    }

    /// Refreshes the attached OpenAPI spec from `AppModel` (for example when reopening the window).
    func syncAttachedOpenAPISpec() {
        guard let server else { return }
        if let live = appModel.live, live.hasSpec {
            let spec = live.spec
            let validator = live.validator
            Task { await server.attachOpenAPISpec(spec, validator: validator) }
        } else {
            Task { await server.attachOpenAPISpec(nil) }
        }
    }

    func clearTraffic() {
        exchanges.removeAll()
        selectedExchangeID = nil
    }

    // MARK: - Actions on Captured Exchanges

    func saveSelectedToCollection() {
        guard let exchange = selectedExchange else { return }
        if appModel.isDiskCollection {
            let baseURL = currentCollectionBaseURL()
            let request = exchange.toSpeclyRequest(baseURL: baseURL)
            do {
                let savedID = try appModel.addDiskRequest(request, folder: "captured")
                flashNotice(String(localized: "Saved to \(savedID)"))
            } catch {
                errorMessage = String(localized: "Could not save request: \(error.localizedDescription)")
            }
        } else {
            copySelectedAsCurl()
            flashNotice(String(localized: "No disk collection open; copied as cURL"))
        }
    }

    func copySelectedAsCurl() {
        guard let exchange = selectedExchange else { return }
        copyToPasteboard(exchange.redactedCurlCommand())
        flashNotice(String(localized: "Copied redacted cURL"))
    }

    func copySelectedForAI() {
        guard let exchange = selectedExchange else { return }
        copyToPasteboard(exchange.redactedMarkdownForAI())
        flashNotice(String(localized: "Copied redacted report for AI"))
    }

    func copyShellEnv() {
        copyToPasteboard(shellEnvCommand)
        flashNotice(String(localized: "Copied shell proxy exports"))
    }

    func copyTrustCommand() {
        guard !caTrustCommand.isEmpty else { return }
        copyToPasteboard(caTrustCommand)
        flashNotice(String(localized: "Copied trust command"))
    }

    func exportCACertificatePEM() {
        guard !caCertificatePEM.isEmpty else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Specly Root CA Certificate")
        panel.nameFieldStringValue = "specly-local-proxy-ca.pem"
        panel.allowedContentTypes = [UTType(filenameExtension: "pem") ?? .plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(caCertificatePEM.utf8).write(to: url, options: .atomic)
            flashNotice(String(localized: "Exported \(url.lastPathComponent)"))
        } catch {
            errorMessage = String(localized: "Could not export CA certificate: \(error.localizedDescription)")
        }
    }

    // MARK: - Map Local Rules

    func addMapLocalRule(_ rule: ProxyMapLocalRule) {
        mapLocalRules.append(rule)
    }

    func toggleMapLocalRule(id: UUID) {
        guard let index = mapLocalRules.firstIndex(where: { $0.id == id }) else { return }
        mapLocalRules[index].enabled.toggle()
    }

    func deleteMapLocalRule(id: UUID) {
        mapLocalRules.removeAll { $0.id == id }
    }

    // MARK: - Formatting Helpers

    static func formattedBody(_ raw: String, contentType: String?) -> String {
        guard !raw.isEmpty else { return "" }
        let looksJSON = (contentType?.lowercased().contains("json") == true)
            || raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{")
            || raw.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("[")
        if looksJSON {
            return JSONText.format(raw)
        }
        return raw
    }

    static func formatDuration(_ ms: Int) -> String {
        if ms >= 1000 {
            return String(format: "%.2f s", Double(ms) / 1000.0)
        }
        return "\(max(0, ms)) ms"
    }

    static func formatBytes(_ bytes: Int) -> String {
        if bytes < 1024 { return "\(bytes) B" }
        let kb = Double(bytes) / 1024.0
        if kb < 1024 { return String(format: "%.1f KB", kb) }
        return String(format: "%.2f MB", kb / 1024.0)
    }

    // MARK: - Private Helpers

    private func loadCertificateAuthorityMetadata() {
        do {
            let ca = try ProxyCertificateAuthority()
            caCertificatePath = ca.caCertificatePath
            caCertificatePEM = ca.caCertificatePEM
            caTrustCommand = ca.macOSTrustCommand()
            caError = nil
        } catch {
            caError = error.localizedDescription
        }
    }

    private func recordExchange(_ exchange: CapturedExchange) {
        exchanges.insert(exchange, at: 0)
        if exchanges.count > Self.maxStoredExchanges {
            exchanges.removeLast(exchanges.count - Self.maxStoredExchanges)
        }
        if selectedExchangeID == nil {
            selectedExchangeID = exchange.id
        }
    }

    private func currentCollectionBaseURL() -> String? {
        if let env = appModel.diskStore?.activeEnvironment,
           let base = env.variables.first(where: { $0.name == "baseUrl" || $0.name == "base_url" })?.value,
           !base.isEmpty {
            return base
        }
        if let collectionVar = appModel.diskStore?.collection.variables.first(where: { $0.name == "baseUrl" || $0.name == "base_url" })?.value,
           !collectionVar.isEmpty {
            return collectionVar
        }
        let trimmed = appModel.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.contains("://") ? trimmed : nil
    }

    private func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    private func flashNotice(_ message: String) {
        statusNotice = message
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard let self, !Task.isCancelled else { return }
            if self.statusNotice == message {
                self.statusNotice = nil
            }
        }
    }

    private func persistMapLocalRules() {
        guard let data = try? JSONEncoder().encode(mapLocalRules) else { return }
        UserDefaults.standard.set(data, forKey: Self.mapLocalDefaultsKey)
    }

    private static func loadMapLocalRules() -> [ProxyMapLocalRule] {
        guard let data = UserDefaults.standard.data(forKey: Self.mapLocalDefaultsKey),
              let rules = try? JSONDecoder().decode([ProxyMapLocalRule].self, from: data) else {
            return []
        }
        return rules
    }
}
