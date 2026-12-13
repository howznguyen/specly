import Foundation
import SpeclyCore

/// Where a variable is defined, the levels auth uses plus the account and the server. Precedence is the
/// core's (`VariableResolver`): this session's captures, request, category (the request's tag, a folder in
/// a collection), account, server, whole API (the collection).
enum VariableLevel: Hashable, Sendable {
    case request(String)
    case category(String)
    case api
    case identity(String)
    case server

    var identity: String? {
        if case let .identity(name) = self { return name }
        return nil
    }

    /// Only the account and the server keep secrets (the Keychain), as environment files do; request,
    /// category and whole-API values are plain, like a collection's variables.
    var allowsSecrets: Bool {
        switch self {
        case .identity, .server: true
        case .request, .category, .api: false
        }
    }

    /// Postman's names: "Request", "Tag pets" (a folder in a collection), "Account admin", "Environment", "Collection".
    var title: String {
        switch self {
        case .request: String(localized: "Request")
        case let .category(tag): String(localized: "Tag \(tag)")
        case .api: String(localized: "Collection")
        case let .identity(name): String(localized: "Account \(name)")
        case .server: String(localized: "Environment")
        }
    }
}

/// Where a value comes from when `{{name}}` resolves: a level, or this session's captures.
enum VariableSource: Hashable, Sendable {
    case run
    case level(VariableLevel)

    var title: String {
        switch self {
        case .run: String(localized: "This session")
        case let .level(level): level.title
        }
    }
}

/// One definition of a name at one level.
struct VariableDefinition: Sendable {
    var source: VariableSource
    var value: String?
    var secret: Bool
}

/// Variables at every level, and the "save from response" rules per request, for live mode. Plain values
/// live in the settings file; secret values (account and server only) in the `SecretStore`, under the same
/// keys as credentials (`(source, environment[, identity], name)`), so a credential field and a variable of
/// the same name are one value.
extension AuthSettingsStore {
    /// Name, plain value and secret flag of each variable at a level, in order.
    func variables(_ level: VariableLevel, environment: String) -> [EnvironmentVariable] {
        let env = self.environment(environment)
        func plain(_ list: [Variable]?) -> [EnvironmentVariable] { (list ?? []).map { EnvironmentVariable(name: $0.name, value: $0.value) } }
        switch level {
        case .server: return env.variables
        case let .identity(name): return env.identities.first { $0.name == name }?.variables ?? []
        case let .request(operation): return plain(settings.operationVariables?[operation])
        case let .category(tag): return plain(settings.tagVariables?[tag])
        case .api: return plain(settings.apiVariables)
        }
    }

    func secretKey(_ name: String, level: VariableLevel, environment: String) -> SecretKey {
        if let identity = level.identity {
            return .identity(collection: sourceID, environment: environment, identity: identity, name: name)
        }
        return SecretKey(collection: sourceID, environment: environment, name: name)
    }

    /// The value as stored: a secret's value comes from the secret store ("" when not set).
    func value(of variable: EnvironmentVariable, level: VariableLevel, environment: String) -> String {
        guard variable.secret else { return variable.value ?? "" }
        return ((try? secrets.secret(for: secretKey(variable.name, level: level, environment: environment))) ?? nil) ?? ""
    }

    /// Adds or replaces `name` (renamed from `previous`). A secret's value goes to the secret store only.
    /// A value typed here is a template like any other (`literal` is for captured values).
    func putVariable(_ name: String, value: String, secret wanted: Bool, level: VariableLevel, environment: String,
                     replacing previous: String? = nil) {
        let secret = wanted && level.allowsSecrets
        let old = previous ?? name
        if let existing = variables(level, environment: environment).first(where: { $0.name == old }), existing.secret,
           old != name || !secret {
            try? secrets.removeSecret(for: secretKey(old, level: level, environment: environment))
        }
        if secret {
            let key = secretKey(name, level: level, environment: environment)
            if value.isEmpty { try? secrets.removeSecret(for: key) } else { try? secrets.setSecret(value, for: key) }
            secretsVersion += 1
        }
        let variable = secret ? EnvironmentVariable(name: name, value: nil, secret: true)
            : EnvironmentVariable(name: name, value: value, secret: false)
        edit(level, environment: environment) { list in
            // Renaming onto another variable replaces it.
            if old != name { list.removeAll { $0.name == name } }
            if let index = list.firstIndex(where: { $0.name == old }) { list[index] = variable } else { list.append(variable) }
        }
    }

    /// Removes the variable and its secret.
    func removeVariable(_ name: String, level: VariableLevel, environment: String) {
        if variables(level, environment: environment).first(where: { $0.name == name })?.secret == true {
            try? secrets.removeSecret(for: secretKey(name, level: level, environment: environment))
            secretsVersion += 1
        }
        edit(level, environment: environment) { $0.removeAll { $0.name == name } }
    }

    private func edit(_ level: VariableLevel, environment: String, _ change: (inout [EnvironmentVariable]) -> Void) {
        func plain(_ list: inout [Variable]) {
            var rich = list.map { EnvironmentVariable(name: $0.name, value: $0.value) }
            change(&rich)
            list = rich.map { Variable(name: $0.name, value: $0.value ?? "") }
        }
        switch level {
        case .server, .identity:
            updateEnvironment(environment) { env in
                if let name = level.identity {
                    guard let index = env.identities.firstIndex(where: { $0.name == name }) else { return }
                    change(&env.identities[index].variables)
                } else {
                    change(&env.variables)
                }
            }
            return
        case let .request(operation):
            var all = settings.operationVariables ?? [:]
            var list = all[operation] ?? []
            plain(&list)
            all[operation] = list.isEmpty ? nil : list
            settings.operationVariables = all.isEmpty ? nil : all
        case let .category(tag):
            var all = settings.tagVariables ?? [:]
            var list = all[tag] ?? []
            plain(&list)
            all[tag] = list.isEmpty ? nil : list
            settings.tagVariables = all.isEmpty ? nil : all
        case .api:
            var list = settings.apiVariables ?? []
            plain(&list)
            settings.apiVariables = list.isEmpty ? nil : list
        }
        save()
    }

    /// The levels a request sees, highest precedence first (the core's order), without this session's captures.
    static func levels(operation: String?, tag: String?, identity: String?) -> [VariableLevel] {
        var levels: [VariableLevel] = []
        if let operation { levels.append(.request(operation)) }
        if let tag { levels.append(.category(tag)) }
        if let identity { levels.append(.identity(identity)) }
        levels.append(.server)
        levels.append(.api)
        return levels
    }

    /// Every definition of `name` a request sees, highest precedence first: the first one is used, the
    /// rest are overridden by it.
    func definitions(of name: String, operation: String?, tag: String?, identity: String?, environment: String,
                     run: RunVariables) -> [VariableDefinition] {
        var found: [VariableDefinition] = []
        if let value = run[name] { found.append(VariableDefinition(source: .run, value: value.value, secret: value.secret)) }
        for level in Self.levels(operation: operation, tag: tag, identity: identity) {
            guard let variable = variables(level, environment: environment).first(where: { $0.name == name }) else { continue }
            if variable.secret {
                let stored = (try? secrets.secret(for: secretKey(name, level: level, environment: environment))) ?? nil
                found.append(VariableDefinition(source: .level(level), value: stored, secret: true))
            } else {
                found.append(VariableDefinition(source: .level(level), value: variable.value ?? "", secret: false))
            }
        }
        return found
    }

    // MARK: Captures

    func captures(operation: String) -> [CaptureRule] { settings.captures?[operation] ?? [] }

    func setCaptures(_ rules: [CaptureRule], operation: String) {
        var all = settings.captures ?? [:]
        all[operation] = rules.isEmpty ? nil : rules
        settings.captures = all.isEmpty ? nil : all
        save()
    }

    /// Stores captured values (SpeclyCore's `CaptureStore`): `run` in memory, `environment` and `identity`
    /// into this server's variables as literals, secrets into the secret store.
    func storeCaptures(_ values: [CapturedValue], run: inout RunVariables, identity: String?, environment: String) -> [StoredCapture] {
        guard !values.isEmpty else { return [] }
        let live = self.environment(environment)
        var env: Environment? = Environment(name: live.name, variables: live.variables, identities: live.identities,
                                            defaultIdentity: live.defaultIdentity)
        let stored = CaptureStore.store(values, run: &run, environment: &env, identity: identity, secrets: secrets,
                                        collectionID: sourceID)
        if stored.contains(where: \.environmentChanged), let env {
            updateEnvironment(environment) {
                $0.variables = env.variables
                $0.identities = env.identities
            }
        }
        if stored.contains(where: \.secret) { secretsVersion += 1 }
        return stored
    }
}

/// What the captures of one send did, for the Captures list and the Timeline.
struct CaptureRun: Sendable {
    struct Line: Sendable, Identifiable {
        var name: String
        /// `set`, `notFound`, …
        var kind: CaptureOutcome.Kind
        /// The value, masked when secret; nil when nothing was taken.
        var shown: String?
        /// Where it went (`run`, `environment`, `identity`), or why it did not.
        var note: String
        var ok: Bool
        var id: String { name }
    }

    var lines: [Line]
    var at: Date

    static let mask = "••••••••"

    init(outcomes: [CaptureOutcome], rules: [CaptureRule], stored: [StoredCapture], at: Date = Date()) {
        self.at = at
        lines = outcomes.map { outcome in
            let rule = rules.first { $0.name == outcome.name }
            let place = stored.last { $0.name == outcome.name }
            let secret = (rule?.secret ?? false) || (place?.secret ?? false)
            let shown = outcome.value.map { secret ? Self.mask : $0 }
            let note: String
            var ok = true
            switch outcome.kind {
            case .set, .multipleMatches:
                switch place?.kind {
                case .some(.fellBackToRun): note = String(localized: "kept this session: no account or environment to store in")
                case .some(.secretStoreFailed): note = place?.message ?? String(localized: "could not store the secret"); ok = false
                default: note = Self.scopeTitle(place?.scope ?? rule?.scope ?? .run)
                }
                if outcome.kind == .multipleMatches, let count = outcome.count {
                    return Line(name: outcome.name, kind: outcome.kind, shown: shown,
                                note: note + " · " + String(localized: "first of \(count) matches"), ok: ok)
                }
            case .notFound: note = String(localized: "not found"); ok = false
            case .notJSON: note = String(localized: "the body is not JSON"); ok = false
            case .invalidPath: note = outcome.message ?? String(localized: "invalid JSONPath"); ok = false
            case .disabled: note = String(localized: "off")
            case .skipped: note = String(localized: "skipped: status \(outcome.status ?? 0) is not 2xx")
            }
            return Line(name: outcome.name, kind: outcome.kind, shown: shown, note: note, ok: ok)
        }
    }

    static func scopeTitle(_ scope: CaptureRule.Scope) -> String {
        switch scope {
        case .run: String(localized: "this session")
        case .environment: String(localized: "environment")
        case .identity: String(localized: "account")
        }
    }
}

extension CaptureRule.Source {
    /// `$.id`, `header Location`, `status`, `cookie session`.
    var summary: String {
        switch self {
        case let .body(path): path
        case let .header(name): String(localized: "header \(name)")
        case .status: String(localized: "status")
        case let .cookie(name): String(localized: "cookie \(name)")
        }
    }
}

extension AppModel {
    /// The selected request's capture rules.
    var currentCaptures: [CaptureRule] {
        get { authStore?.captures(operation: selectedRequestID) ?? [] }
        set { authStore?.setCaptures(newValue, operation: selectedRequestID) }
    }

    /// Runs the request's rules on a response and stores what they took. Called after every send.
    func runCaptures(on record: ResponseRecord, operation id: String) -> CaptureRun? {
        guard let authStore else { return nil }
        let rules = authStore.captures(operation: id)
        guard !rules.isEmpty else { return nil }
        let result = Captures.apply(rules, to: record)
        let stored = authStore.storeCaptures(result.values, run: &runVariables, identity: activeIdentity, environment: baseURL)
        let run = CaptureRun(outcomes: result.outcomes, rules: rules, stored: stored)
        captureRuns[id] = run
        return run
    }

    /// Save as variable: adds a capture rule to the selected request and stores `value` now (when the path
    /// found one).
    func saveAsVariable(name: String, source: CaptureRule.Source, scope: CaptureRule.Scope, secret: Bool, value: String?) {
        guard let authStore else { return }
        let rule = CaptureRule(name: name, source: source, scope: scope, secret: secret)
        var rules = currentCaptures
        if let index = rules.firstIndex(where: { $0.name == name }) { rules[index] = rule } else { rules.append(rule) }
        currentCaptures = rules
        guard let value else { return }
        let stored = authStore.storeCaptures([CapturedValue(name: name, value: value, scope: scope, secret: secret)],
                                             run: &runVariables, identity: activeIdentity, environment: baseURL)
        var run = captureRuns[selectedRequestID] ?? CaptureRun(outcomes: [], rules: [], stored: [])
        run.lines.removeAll { $0.name == name }
        run.lines += CaptureRun(outcomes: [CaptureOutcome(name: name, kind: .set, value: value)], rules: [rule], stored: stored).lines
        captureRuns[selectedRequestID] = run
    }

    /// Every name a template can use here, for the Variables panel's "captured this session" list.
    var runVariableNames: [String] { runVariables.values.keys.sorted() }
}
