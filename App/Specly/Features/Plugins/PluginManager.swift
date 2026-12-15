import AppKit
import Foundation
import SpeclyPlugins

/// Main-actor observable bridge over `PluginRegistry` for Settings > Plugins, Code Snippets,
/// and live request dynamic template expansion.
@MainActor
@Observable
final class PluginManager {
    static let shared = PluginManager()

    let registry: PluginRegistry
    private(set) var plugins: [InstalledPlugin] = []
    private(set) var loadIssues: [PluginLoadIssue] = []

    init(pluginsDirectory: URL = PluginRegistry.defaultPluginsDirectory) {
        let stateStore = PluginStateStore(
            loadDisabledIDs: {
                if let saved = UserDefaults.standard.stringArray(forKey: "settings.plugins.disabledIDs") {
                    return Set(saved)
                }
                return []
            },
            saveDisabledIDs: { ids in
                UserDefaults.standard.set(ids.sorted(), forKey: "settings.plugins.disabledIDs")
            }
        )
        let registry = PluginRegistry(pluginsDirectory: pluginsDirectory, stateStore: stateStore)
        self.registry = registry
        // Sync initial disabled state from AppSettings (which handles ephemeral suites cleanly).
        for id in AppSettings.shared.disabledPluginIDs {
            registry.setEnabled(false, for: id)
        }
        refreshSnapshot()
    }

    var builtInPlugins: [InstalledPlugin] {
        plugins.filter(\.isBuiltIn)
    }

    var userPlugins: [InstalledPlugin] {
        plugins.filter { !$0.isBuiltIn }
    }

    var isCaptureProxyEnabled: Bool {
        isEnabled(BuiltInExtensions.captureProxyPluginID)
    }

    func isEnabled(_ pluginID: String) -> Bool {
        registry.isEnabled(pluginID)
    }

    func setEnabled(_ enabled: Bool, for pluginID: String) {
        registry.setEnabled(enabled, for: pluginID)
        var updated = AppSettings.shared.disabledPluginIDs
        if enabled {
            updated.remove(pluginID)
        } else {
            updated.insert(pluginID)
        }
        AppSettings.shared.disabledPluginIDs = updated
        refreshSnapshot()
    }

    func enabledCodeGenerators() -> [RegisteredCodeGenerator] {
        registry.enabledCodeGenerators()
    }

    func enabledTemplateFunctions() -> [RegisteredTemplateFunction] {
        registry.enabledTemplateFunctions()
    }

    func reload() {
        registry.reload()
        // Re-apply AppSettings disabled IDs so ephemeral test suites remain authoritative.
        for plugin in registry.plugins {
            let shouldBeEnabled = !AppSettings.shared.disabledPluginIDs.contains(plugin.id)
            if plugin.isEnabled != shouldBeEnabled {
                registry.setEnabled(shouldBeEnabled, for: plugin.id)
            }
        }
        refreshSnapshot()
    }

    @discardableResult
    func install(from sourceDirectory: URL) throws -> InstalledPlugin {
        let installed = try registry.install(from: sourceDirectory)
        AppSettings.shared.disabledPluginIDs.remove(installed.id)
        refreshSnapshot()
        return installed
    }

    func uninstall(id pluginID: String) throws {
        try registry.uninstall(id: pluginID)
        AppSettings.shared.disabledPluginIDs.remove(pluginID)
        refreshSnapshot()
    }

    @discardableResult
    func createSamplePlugin() throws -> InstalledPlugin {
        let sample = try registry.createSamplePlugin()
        AppSettings.shared.disabledPluginIDs.remove(sample.id)
        refreshSnapshot()
        return sample
    }

    func openPluginsFolder() {
        let dir = registry.pluginsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    private func refreshSnapshot() {
        plugins = registry.plugins
        loadIssues = registry.loadIssues
    }
}
