import AppKit
import SpeclyHTTP

/// The app's own preferences (Settings window, ⌘,), kept in the app's user defaults.
///
/// Launch arguments (`--appearance`, `--accent`) win for that launch and are not saved.
@MainActor
@Observable
final class AppSettings {
    static let shared = AppSettings()

    enum Appearance: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: String(localized: "Match System")
            case .light: String(localized: "Light")
            case .dark: String(localized: "Dark")
            }
        }
        var appearanceName: NSAppearance.Name? {
            switch self {
            case .system: nil
            case .light: .aqua
            case .dark: .darkAqua
            }
        }
    }

    /// How often an open spec is fetched again to check for changes.
    enum RefetchInterval: Int, CaseIterable, Identifiable {
        case onOpenOnly = 0, oneMinute = 60, fiveMinutes = 300, fifteenMinutes = 900, oneHour = 3600
        var id: Int { rawValue }
        var title: String {
            switch self {
            case .onOpenOnly: String(localized: "Only when the API opens")
            case .oneMinute: String(localized: "Every minute")
            case .fiveMinutes: String(localized: "Every 5 minutes")
            case .fifteenMinutes: String(localized: "Every 15 minutes")
            case .oneHour: String(localized: "Every hour")
            }
        }
        /// Seconds between checks, or nil for "only when the API opens".
        var seconds: Int? { rawValue == 0 ? nil : rawValue }
    }

    private enum Key {
        static let appearance = "settings.appearance"
        static let accent = "settings.accent"
        static let timeout = "settings.requestTimeoutSeconds"
        static let followRedirects = "settings.followRedirects"
        static let maxRedirects = "settings.maxRedirects"
        static let postmanGuideShown = "onboarding.postmanGuideShown"
        static let onboardingCompleted = "onboarding.completed"
        static let refetch = "settings.specRefetchSeconds"
        static let autoCheckUpdates = "settings.checkForUpdatesAutomatically"
        static let skippedUpdateVersion = "settings.skippedUpdateVersion"
    }

    private let defaults: UserDefaults
    /// Set by launch arguments: the saved value is not applied this launch.
    private var appearanceOverridden = false
    private var accentOverridden = false

    var appearance: Appearance { didSet { defaults.set(appearance.rawValue, forKey: Key.appearance); applyAppearance() } }
    var accent: AccentChoice { didSet { defaults.set(accent.rawValue, forKey: Key.accent); Theme.shared.accentChoice = accent } }
    /// Seconds for the whole send; 0 waits forever.
    var requestTimeoutSeconds: Int { didSet { defaults.set(requestTimeoutSeconds, forKey: Key.timeout) } }
    /// Off by default, so the response shown is the one the server sent.
    var followRedirects: Bool { didSet { defaults.set(followRedirects, forKey: Key.followRedirects) } }
    var maxRedirects: Int { didSet { defaults.set(maxRedirects, forKey: Key.maxRedirects) } }
    /// Coming from Postman was shown after a Postman import: it is shown once.
    var postmanGuideShown: Bool { didSet { defaults.set(postmanGuideShown, forKey: Key.postmanGuideShown) } }
    /// True once the user finished or skipped the first-launch welcome tour.
    var onboardingCompleted: Bool { didSet { defaults.set(onboardingCompleted, forKey: Key.onboardingCompleted) } }
    var specRefetch: RefetchInterval { didSet { defaults.set(specRefetch.rawValue, forKey: Key.refetch) } }
    /// Checks `api.github.com/repos/howznguyen/specly/releases/latest` once after launch (zero telemetry).
    var checkForUpdatesAutomatically: Bool { didSet { defaults.set(checkForUpdatesAutomatically, forKey: Key.autoCheckUpdates) } }
    /// Version tag the user chose "Skip This Version" on.
    var skippedUpdateVersion: String? { didSet { defaults.set(skippedUpdateVersion, forKey: Key.skippedUpdateVersion) } }
    /// `--spec-refetch-seconds`: this launch's interval, not saved (checks and scripted runs).
    var specRefetchOverride: Int?
    /// Seconds between spec checks, or nil for "only when the API opens".
    var specRefetchSeconds: Int? { specRefetchOverride ?? specRefetch.seconds }

    /// Test and scripted runs (``SecretStoreChoice/inMemory``) write to a throwaway suite that is
    /// removed when the app quits, so a check never changes the owner's saved settings.
    static func makeDefaults() -> UserDefaults {
        guard SecretStoreChoice.inMemory else { return .standard }
        removeStaleEphemeralSuites()
        let name = ephemeralPrefix + "\(ProcessInfo.processInfo.processIdentifier)"
        guard let suite = UserDefaults(suiteName: name) else { return .standard }
        suite.removePersistentDomain(forName: name)
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { _ in
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
        }
        return suite
    }

    static let ephemeralPrefix = "dev.specly.ephemeral."

    /// Removes throwaway suites left by test runs that crashed: only names with ``ephemeralPrefix``
    /// whose process is no longer running. Nothing else in Preferences is touched.
    static func removeStaleEphemeralSuites() {
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else { return }
        let folder = library.appendingPathComponent("Preferences", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for file in files where file.hasPrefix(ephemeralPrefix) && file.hasSuffix(".plist") {
            let name = String(file.dropLast(".plist".count))
            guard let pid = Int32(name.dropFirst(ephemeralPrefix.count)), pid > 0 else { continue }
            // kill(pid, 0) fails with ESRCH when no such process exists.
            if kill(pid, 0) == 0 || errno != ESRCH { continue }
            UserDefaults(suiteName: name)?.removePersistentDomain(forName: name)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(file))
        }
    }

    init(defaults: UserDefaults = AppSettings.makeDefaults()) {
        self.defaults = defaults
        appearance = defaults.string(forKey: Key.appearance).flatMap(Appearance.init(rawValue:)) ?? .system
        accent = defaults.string(forKey: Key.accent).flatMap(AccentChoice.init(rawValue:)) ?? .green
        requestTimeoutSeconds = defaults.object(forKey: Key.timeout) as? Int ?? 30
        followRedirects = defaults.bool(forKey: Key.followRedirects)
        maxRedirects = defaults.object(forKey: Key.maxRedirects) as? Int ?? 10
        postmanGuideShown = defaults.bool(forKey: Key.postmanGuideShown)
        onboardingCompleted = defaults.bool(forKey: Key.onboardingCompleted)
        specRefetch = (defaults.object(forKey: Key.refetch) as? Int).flatMap(RefetchInterval.init(rawValue:)) ?? .fiveMinutes
        checkForUpdatesAutomatically = defaults.object(forKey: Key.autoCheckUpdates) as? Bool ?? true
        skippedUpdateVersion = defaults.string(forKey: Key.skippedUpdateVersion)
    }

    /// Applies the saved appearance and accent, unless a launch argument set them.
    func applyAtLaunch(appearanceOverride: Bool, accentOverride: Bool) {
        appearanceOverridden = appearanceOverride
        accentOverridden = accentOverride
        if !appearanceOverride { applyAppearance() }
        if !accentOverride { Theme.shared.accentChoice = accent }
    }

    private func applyAppearance() {
        NSApp.appearance = appearance.appearanceName.map { NSAppearance(named: $0) } ?? nil
    }

    /// Transport options for a request sent from the request pane.
    func transportOptions() -> TransportOptions {
        TransportOptions(timeout: requestTimeoutSeconds > 0 ? .seconds(requestTimeoutSeconds) : nil,
                         followRedirects: followRedirects, maxRedirects: maxRedirects)
    }
}
