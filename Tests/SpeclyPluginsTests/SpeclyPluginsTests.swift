import Foundation
import SpeclyCore
import SpeclyPlugins
import Testing

@Suite("SpeclyPlugins Core, Sandbox, Built-in Generators, and Template Functions")
struct SpeclyPluginsTests {

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("specly-plugins-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Manifest Parsing & Validation

    @Test("Parses and validates a complete plugin.yaml manifest")
    func parseValidManifest() throws {
        let yaml = """
        id: com.acme.http-helpers
        name: Acme HTTP Helpers
        version: 1.2.3
        description: Custom code generator and signature helper.
        author: Acme Corp
        homepage: https://acme.example.com
        kind: quickJS
        entry: index.js
        capabilities:
          - codeGenerator
          - templateFunction
        codeGenerators:
          - id: acme-cli
            name: Acme CLI
            language: Shell
            syntax: bash
        templateFunctions:
          - name: acmeSig
            description: Computes an Acme request signature.
            example: "{{acmeSig(abc)}}"
        """

        let manifest = try PluginManifest.parse(yaml: yaml)
        #expect(manifest.id == "com.acme.http-helpers")
        #expect(manifest.name == "Acme HTTP Helpers")
        #expect(manifest.version == "1.2.3")
        #expect(manifest.author == "Acme Corp")
        #expect(manifest.kind == .quickJS)
        #expect(manifest.entry == "index.js")
        #expect(manifest.capabilities == [.codeGenerator, .templateFunction])
        #expect(manifest.codeGenerators.count == 1)
        #expect(manifest.codeGenerators.first?.id == "acme-cli")
        #expect(manifest.templateFunctions.count == 1)
        #expect(manifest.templateFunctions.first?.name == "acmeSig")
    }

    @Test("Rejects invalid manifest IDs, missing entry, path traversal, and missing script file")
    func manifestValidationRejectsBadInputs() throws {
        let badID = """
        id: ../escape
        name: Bad Plugin
        version: 1.0.0
        kind: quickJS
        entry: index.js
        """
        #expect(throws: PluginManifestError.invalidID("../escape")) {
            _ = try PluginManifest.parse(yaml: badID)
        }

        let missingEntry = """
        id: com.acme.no-entry
        name: No Entry
        version: 1.0.0
        kind: quickJS
        """
        #expect(throws: PluginManifestError.missingEntry) {
            _ = try PluginManifest.parse(yaml: missingEntry)
        }

        let unsafeEntry = """
        id: com.acme.escape
        name: Escape
        version: 1.0.0
        kind: quickJS
        entry: ../secret.js
        """
        #expect(throws: PluginManifestError.unsafeEntryPath("../secret.js")) {
            _ = try PluginManifest.parse(yaml: unsafeEntry)
        }

        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let missingFileYAML = """
        id: com.acme.missing-file
        name: Missing File
        version: 1.0.0
        kind: quickJS
        entry: index.js
        """
        #expect(throws: PluginManifestError.missingEntryFile("index.js")) {
            _ = try PluginManifest.parse(yaml: missingFileYAML, pluginDirectory: dir)
        }
    }

    // MARK: - 2. Real QuickJS Plugin Loading, Codegen & Template Functions

    @Test("Discovers and executes a real QuickJS user plugin for codeGenerator and templateFunction")
    func loadAndExecuteQuickJSPluginFromDisk() async throws {
        let pluginsDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: pluginsDir) }

        let pluginFolder = pluginsDir.appendingPathComponent("acme-plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginFolder, withIntermediateDirectories: true)

        let yaml = """
        id: com.acme.custom
        name: Acme Custom Plugin
        version: 0.9.0
        description: Custom JS code generator and template helper.
        author: Acme
        kind: quickJS
        entry: index.js
        capabilities:
          - codeGenerator
          - templateFunction
        codeGenerators:
          - id: acme-fetch
            name: Acme Fetch
            language: JavaScript
            syntax: javascript
        templateFunctions:
          - name: shout
            description: Uppercases and appends an exclamation mark.
            example: "{{shout(specly)}}"
        """

        let js = """
        function speclyGenerateCode(generatorId, request) {
          if (generatorId !== "acme-fetch") {
            throw new Error("Unexpected generator: " + generatorId);
          }
          var auth = "";
          for (var i = 0; i < request.headers.length; i++) {
            if (request.headers[i].name.toLowerCase() === "authorization") {
              auth = request.headers[i].value;
            }
          }
          return "ACME " + request.method + " " + request.url + " auth=" + auth + " body=" + (request.body || "");
        }

        function speclyTemplateFunction(name, args) {
          if (name === "shout") {
            return String(args[0] || "").toUpperCase() + "!";
          }
          throw new Error("Unknown function: " + name);
        }
        """

        try yaml.write(to: pluginFolder.appendingPathComponent("plugin.yaml"), atomically: true, encoding: .utf8)
        try js.write(to: pluginFolder.appendingPathComponent("index.js"), atomically: true, encoding: .utf8)

        let registry = PluginRegistry(pluginsDirectory: pluginsDir, stateStore: .inMemory())
        #expect(registry.loadIssues.isEmpty)
        #expect(registry.userPlugins.count == 1)
        #expect(registry.userPlugins.first?.id == "com.acme.custom")

        let req = CodeGenRequest(
            method: "POST",
            url: "https://api.acme.dev/v1/items?limit=10",
            headers: [CodeGenKeyValue(name: "Authorization", value: "Bearer {{accessToken}}")],
            body: #"{"name":"widget"}"#,
            contentType: "application/json"
        )
        let generated = try await registry.generateCode(generatorID: "acme-fetch", request: req)
        #expect(generated == #"ACME POST https://api.acme.dev/v1/items?limit=10 auth=Bearer {{accessToken}} body={"name":"widget"}"#)

        let expanded = await PluginTemplateExpander.expand(
            "Hello {{shout(specly)}} at {{baseUrl}}",
            registry: registry
        )
        #expect(expanded == "Hello SPECLY! at {{baseUrl}}")
    }

    @Test("Installs a plugin directory into pluginsDirectory and uninstalls user plugins without allowing built-in deletion")
    func installAndUninstallUserPlugin() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let pluginsDir = root.appendingPathComponent("installed", isDirectory: true)
        let sourceDir = root.appendingPathComponent("staging-plugin", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)

        let yaml = """
        id: com.example.tiny
        name: Tiny Plugin
        version: 1.0.0
        description: Minimal test plugin.
        kind: quickJS
        entry: main.js
        capabilities:
          - templateFunction
        templateFunctions:
          - name: ping
            description: Returns pong.
            example: "{{ping()}}"
        """
        let js = """
        module.exports = {
          speclyTemplateFunction: function(name) { return name === "ping" ? "pong" : ""; }
        };
        """
        try yaml.write(to: sourceDir.appendingPathComponent("plugin.yaml"), atomically: true, encoding: .utf8)
        try js.write(to: sourceDir.appendingPathComponent("main.js"), atomically: true, encoding: .utf8)

        let registry = PluginRegistry(pluginsDirectory: pluginsDir, stateStore: .inMemory())
        let installed = try registry.install(from: sourceDir)
        #expect(installed.id == "com.example.tiny")
        #expect(FileManager.default.fileExists(atPath: pluginsDir.appendingPathComponent("com.example.tiny/main.js").path))

        // Built-in plugins cannot be uninstalled.
        #expect(throws: PluginRegistryError.cannotUninstallBuiltIn(BuiltInCodeGenerators.pluginID)) {
            try registry.uninstall(id: BuiltInCodeGenerators.pluginID)
        }

        // User plugin uninstalls cleanly and deletes its folder.
        try registry.uninstall(id: "com.example.tiny")
        #expect(registry.userPlugins.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: pluginsDir.appendingPathComponent("com.example.tiny").path))
    }

    @Test("Scaffolds and executes the sample hello-generator plugin")
    func createAndRunSamplePlugin() async throws {
        let pluginsDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: pluginsDir) }

        let registry = PluginRegistry(pluginsDirectory: pluginsDir, stateStore: .inMemory())
        let sample = try registry.createSamplePlugin()
        #expect(sample.id == PluginRegistry.samplePluginID)
        #expect(sample.isEnabled)

        let req = CodeGenRequest(
            method: "POST",
            url: "https://api.example.com/hello",
            headers: [CodeGenKeyValue(name: "X-Demo", value: "1")],
            body: #"{"hi":true}"#,
            contentType: "application/json"
        )
        let code = try await registry.generateCode(generatorID: "httpie", request: req)
        #expect(code.contains("http POST 'https://api.example.com/hello'"))
        #expect(code.contains("X-Demo:1"))

        let text = await PluginTemplateExpander.expand("{{greeting(Specly)}}", registry: registry)
        #expect(text == "Hello, Specly!")
    }

    // MARK: - 3. QuickJS Sandbox Safety & Timeout

    @Test("QuickJS sandbox aborts infinite loops cleanly on CPU timeout")
    func quickJSTimeoutAbortsInfiniteLoop() async {
        let host = QuickJSPluginHost(memoryLimitBytes: 16 * 1024 * 1024, timeLimitMs: 80)
        let infiniteJS = """
        function speclyTemplateFunction(name, args) {
          while (true) {}
        }
        """

        do {
            _ = try await host.evaluateTemplateFunction(
                pluginSource: infiniteJS,
                filename: "infinite.js",
                name: "hang",
                args: []
            )
            Issue.record("Expected QuickJS timeout error for infinite loop")
        } catch let error as PluginExecutionError {
            #expect(error == .timedOut(limitMs: 80))
        } catch {
            Issue.record("Unexpected error type: \(error)")
        }
    }

    @Test("QuickJS sandbox exposes no OS, filesystem, or network globals")
    func quickJSSandboxHasNoHostBindings() async throws {
        let host = QuickJSPluginHost()
        let probeJS = """
        function speclyTemplateFunction(name, args) {
          var globals = [typeof require, typeof process, typeof fetch, typeof XMLHttpRequest, typeof Deno, typeof Bun];
          return globals.join(",");
        }
        """

        let result = try await host.evaluateTemplateFunction(
            pluginSource: probeJS,
            name: "probe",
            args: []
        )
        #expect(result == "undefined,undefined,undefined,undefined,undefined,undefined")
    }

    // MARK: - 4. All 6 Built-in Code Generators

    @Test("Generates valid code across all 6 built-in generators with escaping and secret redaction")
    func allSixBuiltInCodeGenerators() async throws {
        let pluginsDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: pluginsDir) }
        let registry = PluginRegistry(pluginsDirectory: pluginsDir, stateStore: .inMemory())

        let rawRequest = CodeGenRequest(
            method: "POST",
            url: "https://api.example.com/v1/users?role=admin",
            headers: [
                CodeGenKeyValue(name: "Authorization", value: "Bearer super-secret-token-123"),
                CodeGenKeyValue(name: "X-Note", value: "it's \"quoted\""),
            ],
            body: #"{"name":"Ada Lovelace","active":true,"score":42}"#,
            contentType: "application/json"
        )
        let redacted = rawRequest.redacting(secrets: ["accessToken": "super-secret-token-123"])
        #expect(!redacted.headers[0].value.contains("super-secret-token-123"))
        #expect(redacted.headers[0].value == "Bearer {{accessToken}}")

        // 1. cURL
        let curl = try await registry.generateCode(generatorID: "curl", request: redacted)
        #expect(curl.contains("curl 'https://api.example.com/v1/users?role=admin'"))
        #expect(curl.contains("Bearer {{accessToken}}"))
        #expect(curl.contains("Content-Type: application/json"))
        #expect(curl.contains("--data-raw"))
        #expect(curl.contains("'\\''"))
        #expect(!curl.contains("super-secret-token-123"))

        // 2. JavaScript (fetch)
        let fetch = try await registry.generateCode(generatorID: "js-fetch", request: redacted)
        #expect(fetch.contains("await fetch(\"https://api.example.com/v1/users?role=admin\""))
        #expect(fetch.contains("method: \"POST\""))
        #expect(fetch.contains("\"Authorization\": \"Bearer {{accessToken}}\""))
        #expect(fetch.contains("JSON.stringify(payload)"))
        #expect(fetch.contains("Ada Lovelace"))

        // 3. Node.js (axios)
        let axios = try await registry.generateCode(generatorID: "node-axios", request: redacted)
        #expect(axios.contains("import axios from \"axios\";"))
        #expect(axios.contains("method: \"post\""))
        #expect(axios.contains("url: \"https://api.example.com/v1/users?role=admin\""))
        #expect(axios.contains("\"Authorization\": \"Bearer {{accessToken}}\""))
        #expect(axios.contains("data: data"))

        // 4. Python (requests)
        let python = try await registry.generateCode(generatorID: "python-requests", request: redacted)
        #expect(python.contains("import requests"))
        #expect(python.contains("\"POST\""))
        #expect(python.contains("\"Authorization\": \"Bearer {{accessToken}}\""))
        #expect(python.contains("\"active\": True"))
        #expect(python.contains("json=payload"))

        // 5. Go (net/http)
        let go = try await registry.generateCode(generatorID: "go-http", request: redacted)
        #expect(go.contains("package main"))
        #expect(go.contains("http.NewRequest(\"POST\", \"https://api.example.com/v1/users?role=admin\", payload)"))
        #expect(go.contains("req.Header.Set(\"Authorization\", \"Bearer {{accessToken}}\")"))
        #expect(go.contains("http.DefaultClient.Do(req)"))

        // 6. Swift (URLSession)
        let swift = try await registry.generateCode(generatorID: "swift-urlsession", request: redacted)
        #expect(swift.contains("import Foundation"))
        #expect(swift.contains("request.httpMethod = \"POST\""))
        #expect(swift.contains("request.setValue(\"Bearer {{accessToken}}\", forHTTPHeaderField: \"Authorization\")"))
        #expect(swift.contains("URLSession.shared.data(for: request)"))
    }

    @Test("Built-in generators handle form-urlencoded bodies cleanly")
    func builtInGeneratorsFormBody() async throws {
        let pluginsDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: pluginsDir) }
        let registry = PluginRegistry(pluginsDirectory: pluginsDir, stateStore: .inMemory())

        let formReq = CodeGenRequest(
            resolved: ResolvedRequest(
                method: "POST",
                url: "https://auth.example.com/oauth/token",
                headers: [],
                body: .formURLEncoded([
                    Parameter(name: "grant_type", value: "client_credentials"),
                    Parameter(name: "client_secret", value: "{{clientSecret}}"),
                ])
            )
        )

        let curl = try await registry.generateCode(generatorID: "curl", request: formReq)
        #expect(curl.contains("--data-urlencode"))
        #expect(curl.contains("client_secret={{clientSecret}}"))

        let fetch = try await registry.generateCode(generatorID: "js-fetch", request: formReq)
        #expect(fetch.contains("new URLSearchParams()"))

        let python = try await registry.generateCode(generatorID: "python-requests", request: formReq)
        #expect(python.contains("data=data"))

        let go = try await registry.generateCode(generatorID: "go-http", request: formReq)
        #expect(go.contains("url.Values{}"))

        let swift = try await registry.generateCode(generatorID: "swift-urlsession", request: formReq)
        #expect(swift.contains("URLQueryItem(name: \"grant_type\""))
    }

    // MARK: - 5. Built-in Dynamic Template Functions & Expander

    @Test("Evaluates all built-in dynamic template functions and leaves plain {{variables}} untouched")
    func allBuiltInDynamicTemplateFunctions() async throws {
        let pluginsDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: pluginsDir) }

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000.123)
        let fixedUUID = UUID(uuidString: "11223344-5566-4777-8888-99AABBCCDDEE")!
        let env = DynamicFunctionEnvironment(
            now: { fixedDate },
            uuid: { fixedUUID },
            randomIntInRange: { range in range.lowerBound + min(5, range.upperBound - range.lowerBound) },
            randomBytes: { count in (0..<count).map { UInt8(($0 * 17 + 10) & 0xFF) } }
        )

        let registry = PluginRegistry(
            pluginsDirectory: pluginsDir,
            stateStore: .inMemory(),
            dynamicEnvironment: env
        )

        let uuidOut = await PluginTemplateExpander.expand("{{uuid()}}", registry: registry)
        #expect(uuidOut == "11223344-5566-4777-8888-99aabbccddee")

        let tsOut = await PluginTemplateExpander.expand("{{timestamp()}}", registry: registry)
        #expect(tsOut == "1700000000")

        let tsMsOut = await PluginTemplateExpander.expand("{{timestampMs()}}", registry: registry)
        #expect(tsMsOut == "1700000000123")

        let isoOut = await PluginTemplateExpander.expand("{{isoDate()}}", registry: registry)
        #expect(isoOut == "2023-11-14T22:13:20.123Z")

        let randIntOut = await PluginTemplateExpander.expand("{{randomInt(10, 20)}}", registry: registry)
        #expect(randIntOut == "15")

        let randEmailOut = await PluginTemplateExpander.expand("{{randomEmail()}}", registry: registry)
        #expect(randEmailOut.hasPrefix("user."))
        #expect(randEmailOut.hasSuffix("@example.com"))

        let randStrOut = await PluginTemplateExpander.expand("{{randomString(16)}}", registry: registry)
        #expect(randStrOut.count == 16)
        #expect(randStrOut.allSatisfy { $0.isLetter || $0.isNumber })

        let base64Out = await PluginTemplateExpander.expand("{{base64(hello world)}}", registry: registry)
        #expect(base64Out == "aGVsbG8gd29ybGQ=")

        let urlEncOut = await PluginTemplateExpander.expand("{{urlEncode('a b/c?d=1&e=2')}}", registry: registry)
        #expect(urlEncOut == "a%20b%2Fc%3Fd%3D1%26e%3D2")

        // Known SHA-256 test vector for "abc"
        let shaOut = await PluginTemplateExpander.expand("{{sha256(abc)}}", registry: registry)
        #expect(shaOut == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")

        // Known RFC 4231 HMAC-SHA256 test vector: key="key", message="The quick brown fox jumps over the lazy dog"
        let hmacOut = await PluginTemplateExpander.expand(
            "{{hmacSha256(signingKey, 'The quick brown fox jumps over the lazy dog')}}",
            registry: registry,
            secretLookup: { name in name == "signingKey" ? "key" : nil }
        )
        #expect(hmacOut == "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")

        // Ordinary variables stay completely untouched alongside dynamic calls.
        let mixed = await PluginTemplateExpander.expand(
            "{{baseUrl}}/orders/{{uuid()}}?env={{envName}}&ts={{timestamp()}}",
            registry: registry
        )
        #expect(mixed == "{{baseUrl}}/orders/11223344-5566-4777-8888-99aabbccddee?env={{envName}}&ts=1700000000")
    }

    @Test("Expands dynamic template functions across URL, headers, and body of a ResolvedRequest")
    func expandResolvedRequest() async throws {
        let pluginsDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: pluginsDir) }
        let registry = PluginRegistry(pluginsDirectory: pluginsDir, stateStore: .inMemory())

        let request = ResolvedRequest(
            method: "POST",
            url: "{{baseUrl}}/events?id={{uuid()}}",
            headers: [
                HTTPHeader("X-Hash", "{{sha256(abc)}}"),
                HTTPHeader("Authorization", "Bearer {{token}}"),
            ],
            body: .json(#"{"email":"{{randomEmail()}}","encoded":"{{base64(specly)}}"}"#)
        )

        let expanded = await PluginTemplateExpander.expandRequest(request, registry: registry)
        #expect(expanded.url.hasPrefix("{{baseUrl}}/events?id="))
        #expect(!expanded.url.contains("{{uuid()}}"))
        #expect(expanded.headers[0].value == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(expanded.headers[1].value == "Bearer {{token}}")
        if case let .json(bodyText) = expanded.body {
            #expect(bodyText.contains("@example.com"))
            #expect(bodyText.contains("c3BlY2x5"))
        } else {
            Issue.record("Expected JSON body")
        }
    }

    // MARK: - 6. Enabling & Disabling Plugins + Persistence

    @Test("Toggling plugins updates available generators, template expansion, Capture Proxy state, and persists via store")
    func enableDisablePersistence() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let pluginsDir = root.appendingPathComponent("plugins", isDirectory: true)
        let stateFile = root.appendingPathComponent("plugin-state.json")
        let store = PluginStateStore.file(at: stateFile)

        let registry = PluginRegistry(pluginsDirectory: pluginsDir, stateStore: store)
        #expect(registry.isEnabled(BuiltInCodeGenerators.pluginID))
        #expect(registry.isEnabled(DynamicTemplateFunctions.pluginID))
        #expect(registry.isEnabled(BuiltInExtensions.captureProxyPluginID))
        #expect(registry.enabledCodeGenerators().count == 6)

        // Disable Code Generators Pack, Dynamic Variables Pack, and Capture Proxy
        registry.setEnabled(false, for: BuiltInCodeGenerators.pluginID)
        registry.setEnabled(false, for: DynamicTemplateFunctions.pluginID)
        registry.setEnabled(false, for: BuiltInExtensions.captureProxyPluginID)

        #expect(registry.enabledCodeGenerators().isEmpty)
        #expect(!registry.isEnabled(BuiltInExtensions.captureProxyPluginID))

        // Disabled Dynamic Variables Pack leaves {{uuid()}} untouched.
        let untouched = await PluginTemplateExpander.expand("{{uuid()}}", registry: registry)
        #expect(untouched == "{{uuid()}}")

        // Disabled Code Generators Pack throws generatorNotFound.
        let req = CodeGenRequest(method: "GET", url: "https://example.com")
        do {
            _ = try await registry.generateCode(generatorID: "curl", request: req)
            Issue.record("Expected generatorNotFound when Code Generators Pack is disabled")
        } catch let error as PluginRegistryError {
            #expect(error == .generatorNotFound("curl"))
        }

        // Fresh registry instance loads persisted disabled IDs from stateFile.
        let reloadedRegistry = PluginRegistry(pluginsDirectory: pluginsDir, stateStore: store)
        #expect(!reloadedRegistry.isEnabled(BuiltInCodeGenerators.pluginID))
        #expect(!reloadedRegistry.isEnabled(DynamicTemplateFunctions.pluginID))
        #expect(!reloadedRegistry.isEnabled(BuiltInExtensions.captureProxyPluginID))

        // Re-enable Code Generators Pack.
        reloadedRegistry.setEnabled(true, for: BuiltInCodeGenerators.pluginID)
        #expect(reloadedRegistry.enabledCodeGenerators().count == 6)
    }
}
