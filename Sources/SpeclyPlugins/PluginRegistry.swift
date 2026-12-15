import Foundation

/// A registered plugin (either first-party built-in or user-installed QuickJS) with live state.
public struct InstalledPlugin: Identifiable, Equatable, Hashable, Sendable {
    public var manifest: PluginManifest
    public var directoryURL: URL?
    public var isBuiltIn: Bool
    public var isEnabled: Bool

    public var id: String { manifest.id }

    public init(
        manifest: PluginManifest,
        directoryURL: URL? = nil,
        isBuiltIn: Bool,
        isEnabled: Bool
    ) {
        self.manifest = manifest
        self.directoryURL = directoryURL
        self.isBuiltIn = isBuiltIn
        self.isEnabled = isEnabled
    }
}

/// Diagnostic reported when a folder inside the user plugins directory cannot be loaded.
public struct PluginLoadIssue: Identifiable, Equatable, Hashable, Sendable {
    public var folderName: String
    public var directoryURL: URL
    public var message: String

    public var id: String { directoryURL.path }

    public init(folderName: String, directoryURL: URL, message: String) {
        self.folderName = folderName
        self.directoryURL = directoryURL
        self.message = message
    }
}

/// A resolved code generator paired with its owning plugin.
public struct RegisteredCodeGenerator: Identifiable, Equatable, Hashable, Sendable {
    public var pluginID: String
    public var pluginName: String
    public var isBuiltIn: Bool
    public var descriptor: CodeGeneratorDescriptor

    public var id: String { "\(pluginID)::\(descriptor.id)" }

    public init(pluginID: String, pluginName: String, isBuiltIn: Bool, descriptor: CodeGeneratorDescriptor) {
        self.pluginID = pluginID
        self.pluginName = pluginName
        self.isBuiltIn = isBuiltIn
        self.descriptor = descriptor
    }
}

/// A resolved template function paired with its owning plugin.
public struct RegisteredTemplateFunction: Identifiable, Equatable, Hashable, Sendable {
    public var pluginID: String
    public var pluginName: String
    public var isBuiltIn: Bool
    public var descriptor: TemplateFunctionDescriptor

    public var id: String { "\(pluginID)::\(descriptor.name)" }

    public init(pluginID: String, pluginName: String, isBuiltIn: Bool, descriptor: TemplateFunctionDescriptor) {
        self.pluginID = pluginID
        self.pluginName = pluginName
        self.isBuiltIn = isBuiltIn
        self.descriptor = descriptor
    }
}

/// Injectable persistence store for disabled plugin IDs.
public struct PluginStateStore: Sendable {
    public var loadDisabledIDs: @Sendable () -> Set<String>
    public var saveDisabledIDs: @Sendable (Set<String>) -> Void

    public init(
        loadDisabledIDs: @escaping @Sendable () -> Set<String>,
        saveDisabledIDs: @escaping @Sendable (Set<String>) -> Void
    ) {
        self.loadDisabledIDs = loadDisabledIDs
        self.saveDisabledIDs = saveDisabledIDs
    }

    /// Ephemeral in-memory store useful for unit tests and CLI runs.
    public static func inMemory(disabledIDs: Set<String> = []) -> PluginStateStore {
        final class Box: @unchecked Sendable {
            private let lock = NSLock()
            var ids: Set<String>
            init(_ ids: Set<String>) { self.ids = ids }
            func get() -> Set<String> { lock.withLock { ids } }
            func set(_ newValue: Set<String>) { lock.withLock { ids = newValue } }
        }
        let box = Box(disabledIDs)
        return PluginStateStore(
            loadDisabledIDs: { box.get() },
            saveDisabledIDs: { box.set($0) }
        )
    }

    /// JSON file store persisting disabled plugin IDs to disk.
    public static func file(at url: URL) -> PluginStateStore {
        PluginStateStore(
            loadDisabledIDs: {
                guard let data = try? Data(contentsOf: url),
                      let list = try? JSONDecoder().decode([String].self, from: data)
                else {
                    return []
                }
                return Set(list)
            },
            saveDisabledIDs: { ids in
                let dir = url.deletingLastPathComponent()
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if let data = try? JSONEncoder().encode(ids.sorted()) {
                    try? data.write(to: url, options: .atomic)
                }
            }
        )
    }
}

/// Errors thrown by `PluginRegistry` management operations.
public enum PluginRegistryError: Error, LocalizedError, Equatable, Sendable {
    case manifestNotFound(String)
    case builtInIDConflict(String)
    case pluginNotFound(String)
    case cannotUninstallBuiltIn(String)
    case generatorNotFound(String)
    case pluginDisabled(String)
    case unreadableEntryScript(String)
    case fileOperationFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .manifestNotFound(path):
            "Selected folder does not contain a plugin.yaml file (\(path))."
        case let .builtInIDConflict(id):
            "Plugin id '\(id)' is reserved for a built-in Specly extension."
        case let .pluginNotFound(id):
            "Plugin '\(id)' was not found."
        case let .cannotUninstallBuiltIn(id):
            "Built-in plugin '\(id)' cannot be uninstalled. Toggle it off instead."
        case let .generatorNotFound(id):
            "No enabled code generator with id '\(id)' was found."
        case let .pluginDisabled(id):
            "Plugin '\(id)' is currently disabled."
        case let .unreadableEntryScript(path):
            "Could not read plugin script file at \(path)."
        case let .fileOperationFailed(detail):
            "Plugin file operation failed: \(detail)"
        }
    }
}

/// First-party built-in extension descriptors shipped with Specly.
public enum BuiltInExtensions {
    public static let captureProxyPluginID = "dev.specly.capture-proxy"

    public static let captureProxyManifest = PluginManifest(
        id: captureProxyPluginID,
        name: "Capture Proxy",
        version: "1.0.0",
        description: "Local HTTP and HTTPS MITM proxy to inspect live requests and import traffic into Specly.",
        author: "Specly",
        kind: .builtInExtension,
        capabilities: [.extensionTool]
    )

    public static let allManifests: [PluginManifest] = [
        BuiltInCodeGenerators.manifest,
        DynamicTemplateFunctions.manifest,
        captureProxyManifest,
    ]
}

/// Discovers, validates, persists, and executes built-in and user-installed Specly plugins.
public final class PluginRegistry: @unchecked Sendable {
    /// Default user plugins folder: `~/.specly/plugins`.
    public static var defaultPluginsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".specly", isDirectory: true)
            .appendingPathComponent("plugins", isDirectory: true)
    }

    public let pluginsDirectory: URL
    public let host: QuickJSPluginHost
    public let dynamicEnvironment: DynamicFunctionEnvironment

    private let stateStore: PluginStateStore
    private let lock = NSLock()
    private var _plugins: [InstalledPlugin] = []
    private var _loadIssues: [PluginLoadIssue] = []
    private var _disabledIDs: Set<String>

    public init(
        pluginsDirectory: URL = PluginRegistry.defaultPluginsDirectory,
        stateStore: PluginStateStore = .inMemory(),
        host: QuickJSPluginHost = QuickJSPluginHost(),
        dynamicEnvironment: DynamicFunctionEnvironment = .system
    ) {
        self.pluginsDirectory = pluginsDirectory
        self.stateStore = stateStore
        self.host = host
        self.dynamicEnvironment = dynamicEnvironment
        self._disabledIDs = stateStore.loadDisabledIDs()
        reload()
    }

    /// All registered plugins (built-in first, then user-installed sorted by name).
    public var plugins: [InstalledPlugin] {
        lock.withLock { _plugins }
    }

    /// Built-in plugins and first-party extensions.
    public var builtInPlugins: [InstalledPlugin] {
        lock.withLock { _plugins.filter(\.isBuiltIn) }
    }

    /// User-installed QuickJS plugins from `pluginsDirectory`.
    public var userPlugins: [InstalledPlugin] {
        lock.withLock { _plugins.filter { !$0.isBuiltIn } }
    }

    /// Any invalid plugin folders encountered during the last scan.
    public var loadIssues: [PluginLoadIssue] {
        lock.withLock { _loadIssues }
    }

    /// Currently disabled plugin IDs.
    public var disabledPluginIDs: Set<String> {
        lock.withLock { _disabledIDs }
    }

    /// Returns whether `pluginID` is enabled.
    public func isEnabled(_ pluginID: String) -> Bool {
        lock.withLock {
            guard let plugin = _plugins.first(where: { $0.id == pluginID }) else {
                return !_disabledIDs.contains(pluginID)
            }
            return plugin.isEnabled
        }
    }

    /// Enables or disables a plugin and persists the updated state.
    public func setEnabled(_ enabled: Bool, for pluginID: String) {
        let updatedDisabled: Set<String> = lock.withLock {
            if enabled {
                _disabledIDs.remove(pluginID)
            } else {
                _disabledIDs.insert(pluginID)
            }
            for idx in _plugins.indices where _plugins[idx].id == pluginID {
                _plugins[idx].isEnabled = enabled
            }
            return _disabledIDs
        }
        stateStore.saveDisabledIDs(updatedDisabled)
    }

    /// Rescans `pluginsDirectory` for `<folder>/plugin.yaml` manifests and refreshes the registry.
    public func reload() {
        let disabled = lock.withLock { () -> Set<String> in
            let loaded = stateStore.loadDisabledIDs()
            _disabledIDs = loaded
            return loaded
        }

        let builtIns: [InstalledPlugin] = BuiltInExtensions.allManifests.map { manifest in
            InstalledPlugin(
                manifest: manifest,
                directoryURL: nil,
                isBuiltIn: true,
                isEnabled: !disabled.contains(manifest.id)
            )
        }
        let builtInIDs = Set(builtIns.map(\.id))

        var discoveredUsers: [InstalledPlugin] = []
        var issues: [PluginLoadIssue] = []
        var seenUserIDs = Set<String>()

        let fm = FileManager.default
        if let entries = try? fm.contentsOfDirectory(
            at: pluginsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            let sortedFolders = entries.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
            for folder in sortedFolders {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
                    continue
                }
                let manifestURL = folder.appendingPathComponent("plugin.yaml")
                guard fm.fileExists(atPath: manifestURL.path) else {
                    continue
                }
                do {
                    let manifest = try PluginManifest.load(from: manifestURL)
                    if builtInIDs.contains(manifest.id) {
                        issues.append(PluginLoadIssue(
                            folderName: folder.lastPathComponent,
                            directoryURL: folder,
                            message: PluginRegistryError.builtInIDConflict(manifest.id).localizedDescription
                        ))
                        continue
                    }
                    guard seenUserIDs.insert(manifest.id).inserted else {
                        issues.append(PluginLoadIssue(
                            folderName: folder.lastPathComponent,
                            directoryURL: folder,
                            message: "Duplicate user plugin id '\(manifest.id)'."
                        ))
                        continue
                    }
                    discoveredUsers.append(InstalledPlugin(
                        manifest: manifest,
                        directoryURL: folder,
                        isBuiltIn: false,
                        isEnabled: !disabled.contains(manifest.id)
                    ))
                } catch {
                    issues.append(PluginLoadIssue(
                        folderName: folder.lastPathComponent,
                        directoryURL: folder,
                        message: error.localizedDescription
                    ))
                }
            }
        }

        discoveredUsers.sort {
            $0.manifest.name.localizedCaseInsensitiveCompare($1.manifest.name) == .orderedAscending
        }

        lock.withLock {
            _plugins = builtIns + discoveredUsers
            _loadIssues = issues
        }
    }

    /// Validates `sourceDirectory/plugin.yaml` + its entry script and installs a copy into
    /// `<pluginsDirectory>/<manifest.id>/`.
    @discardableResult
    public func install(from sourceDirectory: URL) throws -> InstalledPlugin {
        let fm = FileManager.default
        let manifestURL = sourceDirectory.appendingPathComponent("plugin.yaml")
        guard fm.fileExists(atPath: manifestURL.path) else {
            throw PluginRegistryError.manifestNotFound(sourceDirectory.path)
        }
        let manifest = try PluginManifest.load(from: manifestURL)
        let builtInIDs = Set(BuiltInExtensions.allManifests.map(\.id))
        if builtInIDs.contains(manifest.id) {
            throw PluginRegistryError.builtInIDConflict(manifest.id)
        }

        do {
            try fm.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)
        } catch {
            throw PluginRegistryError.fileOperationFailed(error.localizedDescription)
        }

        let destination = pluginsDirectory.appendingPathComponent(manifest.id, isDirectory: true)
        let standardizedSource = sourceDirectory.standardizedFileURL
        let standardizedDestination = destination.standardizedFileURL

        if standardizedSource != standardizedDestination {
            do {
                if fm.fileExists(atPath: destination.path) {
                    try fm.removeItem(at: destination)
                }
                try fm.copyItem(at: sourceDirectory, to: destination)
            } catch {
                throw PluginRegistryError.fileOperationFailed(error.localizedDescription)
            }
        }

        // Ensure newly installed plugins start enabled.
        let updatedDisabled: Set<String> = lock.withLock {
            _disabledIDs.remove(manifest.id)
            return _disabledIDs
        }
        stateStore.saveDisabledIDs(updatedDisabled)
        reload()

        guard let installed = plugins.first(where: { $0.id == manifest.id }) else {
            throw PluginRegistryError.pluginNotFound(manifest.id)
        }
        return installed
    }

    /// Uninstalls a user-installed plugin and removes its directory on disk.
    /// Built-in plugins are protected and can never be uninstalled.
    public func uninstall(id pluginID: String) throws {
        let target: InstalledPlugin? = lock.withLock {
            _plugins.first(where: { $0.id == pluginID })
        }
        guard let target else {
            throw PluginRegistryError.pluginNotFound(pluginID)
        }
        if target.isBuiltIn {
            throw PluginRegistryError.cannotUninstallBuiltIn(pluginID)
        }
        if let dir = target.directoryURL, FileManager.default.fileExists(atPath: dir.path) {
            do {
                try FileManager.default.removeItem(at: dir)
            } catch {
                throw PluginRegistryError.fileOperationFailed(error.localizedDescription)
            }
        }
        let updatedDisabled: Set<String> = lock.withLock {
            _disabledIDs.remove(pluginID)
            return _disabledIDs
        }
        stateStore.saveDisabledIDs(updatedDisabled)
        reload()
    }

    /// Scaffolds a ready-to-edit `hello-generator` sample plugin into `pluginsDirectory/hello-generator/`.
    @discardableResult
    public func createSamplePlugin() throws -> InstalledPlugin {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: pluginsDirectory, withIntermediateDirectories: true)
        } catch {
            throw PluginRegistryError.fileOperationFailed(error.localizedDescription)
        }

        let folder = pluginsDirectory.appendingPathComponent("hello-generator", isDirectory: true)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try Self.samplePluginYAML.write(
                to: folder.appendingPathComponent("plugin.yaml"),
                atomically: true,
                encoding: .utf8
            )
            try Self.samplePluginJS.write(
                to: folder.appendingPathComponent("index.js"),
                atomically: true,
                encoding: .utf8
            )
        } catch {
            throw PluginRegistryError.fileOperationFailed(error.localizedDescription)
        }

        let updatedDisabled: Set<String> = lock.withLock {
            _disabledIDs.remove(Self.samplePluginID)
            return _disabledIDs
        }
        stateStore.saveDisabledIDs(updatedDisabled)
        reload()

        guard let installed = plugins.first(where: { $0.id == Self.samplePluginID }) else {
            throw PluginRegistryError.pluginNotFound(Self.samplePluginID)
        }
        return installed
    }

    // MARK: - Queries

    /// All code generators exposed by currently enabled plugins.
    public func enabledCodeGenerators() -> [RegisteredCodeGenerator] {
        let snapshot = plugins
        var result: [RegisteredCodeGenerator] = []
        for plugin in snapshot where plugin.isEnabled && plugin.manifest.capabilities.contains(.codeGenerator) {
            for descriptor in plugin.manifest.codeGenerators {
                result.append(RegisteredCodeGenerator(
                    pluginID: plugin.id,
                    pluginName: plugin.manifest.name,
                    isBuiltIn: plugin.isBuiltIn,
                    descriptor: descriptor
                ))
            }
        }
        return result
    }

    /// All template functions exposed by currently enabled plugins.
    public func enabledTemplateFunctions() -> [RegisteredTemplateFunction] {
        let snapshot = plugins
        var result: [RegisteredTemplateFunction] = []
        for plugin in snapshot where plugin.isEnabled && plugin.manifest.capabilities.contains(.templateFunction) {
            for descriptor in plugin.manifest.templateFunctions {
                result.append(RegisteredTemplateFunction(
                    pluginID: plugin.id,
                    pluginName: plugin.manifest.name,
                    isBuiltIn: plugin.isBuiltIn,
                    descriptor: descriptor
                ))
            }
        }
        return result
    }

    /// True if at least one enabled plugin provides template functions.
    public var hasEnabledTemplateFunctions: Bool {
        lock.withLock {
            _plugins.contains { plugin in
                plugin.isEnabled
                    && plugin.manifest.capabilities.contains(.templateFunction)
                    && !plugin.manifest.templateFunctions.isEmpty
            }
        }
    }

    // MARK: - Execution

    /// Generates code using `generatorID` (optionally scoped to `pluginID`) across enabled plugins.
    public func generateCode(
        generatorID: String,
        pluginID: String? = nil,
        request: CodeGenRequest
    ) async throws -> String {
        let snapshot = plugins
        let matchingPlugin = snapshot.first { plugin in
            guard plugin.isEnabled, plugin.manifest.capabilities.contains(.codeGenerator) else { return false }
            if let pluginID, plugin.id != pluginID { return false }
            return plugin.manifest.codeGenerators.contains { $0.id == generatorID }
        }

        guard let plugin = matchingPlugin else {
            throw PluginRegistryError.generatorNotFound(generatorID)
        }

        if plugin.isBuiltIn && plugin.id == BuiltInCodeGenerators.pluginID {
            guard let generated = BuiltInCodeGenerators.generate(generatorID: generatorID, request: request) else {
                throw PluginRegistryError.generatorNotFound(generatorID)
            }
            return generated
        }

        let (source, filename) = try loadPluginScript(for: plugin)
        return try await host.generateCode(
            pluginSource: source,
            filename: filename,
            generatorID: generatorID,
            request: request
        )
    }

    /// Evaluates a template function `name(args...)` against enabled plugins.
    /// Returns `nil` if no enabled plugin declares `name`.
    public func evaluateTemplateFunction(name: String, args: [String]) async throws -> String? {
        let snapshot = plugins
        let matchingPlugin = snapshot.first { plugin in
            guard plugin.isEnabled, plugin.manifest.capabilities.contains(.templateFunction) else { return false }
            return plugin.manifest.templateFunctions.contains { $0.name == name }
        }

        guard let plugin = matchingPlugin else {
            return nil
        }

        if plugin.isBuiltIn && plugin.id == DynamicTemplateFunctions.pluginID {
            return DynamicTemplateFunctions.evaluate(name: name, args: args, environment: dynamicEnvironment)
        }

        let (source, filename) = try loadPluginScript(for: plugin)
        return try await host.evaluateTemplateFunction(
            pluginSource: source,
            filename: filename,
            name: name,
            args: args
        )
    }

    private func loadPluginScript(for plugin: InstalledPlugin) throws -> (source: String, filename: String) {
        guard let dir = plugin.directoryURL, let entry = plugin.manifest.entry else {
            throw PluginRegistryError.unreadableEntryScript(plugin.id)
        }
        let scriptURL = dir.appendingPathComponent(entry)
        guard let source = try? String(contentsOf: scriptURL, encoding: .utf8) else {
            throw PluginRegistryError.unreadableEntryScript(scriptURL.path)
        }
        return (source, "\(plugin.id)/\(entry)")
    }

    // MARK: - Sample Plugin Template

    public static let samplePluginID = "dev.specly.sample.hello-generator"

    public static let samplePluginYAML = """
    id: dev.specly.sample.hello-generator
    name: Hello Generator (Sample)
    version: 1.0.0
    description: Sample QuickJS plugin showing a custom HTTPie code generator and a greeting() template function.
    author: Specly
    kind: quickJS
    entry: index.js
    capabilities:
      - codeGenerator
      - templateFunction
    codeGenerators:
      - id: httpie
        name: HTTPie (Sample)
        language: Shell
        syntax: bash
    templateFunctions:
      - name: greeting
        description: Returns a friendly greeting with an optional name.
        example: "{{greeting(Specly)}}"
    """

    public static let samplePluginJS = """
    // Sandboxed QuickJS plugin for Specly.
    // Standard ES2023 intrinsics are available (JSON, Math, Date, RegExp, Map, Set).
    // No filesystem, network, or OS APIs are exposed.

    function shellQuote(text) {
      return "'" + String(text).replace(/'/g, "'\\\\''") + "'";
    }

    function speclyGenerateCode(generatorId, request) {
      if (generatorId !== "httpie") {
        throw new Error("Unsupported generator: " + generatorId);
      }

      var lines = ["http " + request.method + " " + shellQuote(request.url)];
      var headers = request.headers || [];
      for (var i = 0; i < headers.length; i++) {
        var h = headers[i];
        lines.push("  " + shellQuote(h.name + ":" + h.value));
      }

      if (request.body && request.body.length > 0) {
        lines.push("  --raw " + shellQuote(request.body));
      }

      return lines.join(" \\\\\\n");
    }

    function speclyTemplateFunction(name, args) {
      if (name === "greeting") {
        var target = (args && args.length > 0 && args[0]) ? args[0] : "world";
        return "Hello, " + target + "!";
      }
      throw new Error("Unknown template function: " + name);
    }
    """
}
