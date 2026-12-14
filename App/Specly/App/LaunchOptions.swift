import AppKit

/// Launch arguments for review and testing.
///
/// - `--mock`: use the prototype's fixed mock data instead of the live core.
/// - `--live-snapshot <dir>`: drive the live flow against petstore and capture real windows.
/// - `--snapshot <dir>`: (mock data) render every signature screen, save PNGs, quit.
/// - `--select "POST /auth/login"`: with `--open`, select that operation once the API opens.
/// - `--open <url>`: open the main window and start Open server on this address (manual and AX checks).
/// - `--in-memory-secrets`: keep every secret in memory, never touch the Keychain (``SecretStoreChoice``;
///   also on for `--snapshot` and `--live-snapshot`). Use it for every test and scripted run.
/// - `--keychain-selftest`: run `KeychainSelfTest` on its own item, print the result (`PASS`), quit.
/// - `--perf-only`: with `--snapshot`, only measure the 5 MB JSON and write `perf.txt`.
/// - `--scenes a,b`: with `--snapshot`, only these scenes and only the base variants.
/// - `--no-window-capture`: with `--snapshot`, skip `screencapture -l` and keep cached renders only.
/// - `--glass fallback|automatic`: force the macOS 14-15 fallback or allow Liquid Glass.
/// - `--accent green|indigo|speclyBlue`: pick the accent (green ships).
/// - `--appearance light|dark`: override the system appearance.
/// - `--screen main|welcome`: which window opens first.
/// - `--live-auth-dir <path>`: with `--in-memory-secrets`, keep auth settings in this folder (relaunch checks).
/// - `--spec-refetch-seconds N`: check the open spec every N seconds this launch (checks; not saved).
/// - `--show-import postman|curl`: once an API opens, show the Import sheet on that tab (checks, screenshots).
/// - `--show-settings general|requests|spec`: also open the Settings window on that tab (checks, screenshots).
@MainActor
struct LaunchOptions {
    var snapshotDirectory: URL?
    var recordDemoDirectory: URL?
    var recordPlaygroundDirectory: URL?
    var captureWindows = true
    var glass: GlassMode?
    var accent: AccentChoice?
    var appearance: NSAppearance.Name?
    var screen = "welcome"
    /// With `--snapshot`: only run the large-JSON measurement.
    var perfOnly = false
    var mock = false
    var liveSnapshotDirectory: URL?
    /// Base URL for `--live-snapshot` (default `https://petstore.swagger.io/`).
    var liveURL = "https://petstore.swagger.io/"
    /// With `--snapshot`: only these scenes, in the four base variants (light/dark, glass/fallback).
    var scenes: Set<String>?
    /// `--keychain-selftest`: create, read, update and delete one Keychain item of its own, print, quit.
    var keychainSelfTest = false
    /// `--open <url>`: start Open server on this address at launch.
    var openURL: String?
    /// `--select "METHOD /path"`: the operation to select once an API opens.
    var selectOperation: String?
    /// `--spec-refetch-seconds N`: this launch's spec check interval.
    var specRefetchSeconds: Int?
    /// `--show-import <tab>`: show the Import sheet once an API opens.
    var importTab: String?
    /// `--show-settings <tab>`: open Settings on this tab at launch.
    var settingsTab: String?
    /// `--show-runner`: open the Collection Runner window at launch.
    var showRunner = false
    /// `--onboarding-step <step>`: open Onboarding directly on a specific step (`hero`, `howItWorks`, `liveCheck`, `connectAI`, `ready`).
    var onboardingStep: String?

    static func parse(_ arguments: [String]) -> LaunchOptions {
        var options = LaunchOptions()
        var iterator = arguments.dropFirst().makeIterator()
        while let argument = iterator.next() {
            switch argument {
            case "--snapshot":
                if let path = iterator.next() {
                    options.snapshotDirectory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
                }
            case "--record-demo":
                if let path = iterator.next() {
                    options.recordDemoDirectory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
                }
            case "--record-playground":
                if let path = iterator.next() {
                    options.recordPlaygroundDirectory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
                }
            case "--scenes":
                options.scenes = iterator.next().map { Set($0.split(separator: ",").map(String.init)) }
            case "--mock":
                options.mock = true
            case "--live-snapshot":
                if let path = iterator.next() {
                    options.liveSnapshotDirectory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
                }
            case "--live-url":
                if let url = iterator.next() { options.liveURL = url }
            case "--select":
                options.selectOperation = iterator.next()
            case "--open":
                options.openURL = iterator.next()
            case "--keychain-selftest":
                options.keychainSelfTest = true
            case "--perf-only":
                options.perfOnly = true
            case "--no-window-capture":
                options.captureWindows = false
            case "--glass":
                options.glass = iterator.next() == "fallback" ? .forceFallback : .automatic
            case "--accent":
                options.accent = iterator.next().flatMap(AccentChoice.init(rawValue:))
            case "--appearance":
                options.appearance = iterator.next() == "dark" ? .darkAqua : .aqua
            case "--live-auth-dir":
                if let path = iterator.next() { AuthSettingsStore.directoryOverride = URL(fileURLWithPath: path, isDirectory: true) }
            case "--spec-refetch-seconds":
                options.specRefetchSeconds = iterator.next().flatMap(Int.init)
            case "--postman-file":
                // Checks and screenshots: the Import sheet reads this Postman file instead of asking with a file panel.
                if let path = iterator.next() { ImportSheet.launchFile = URL(fileURLWithPath: path) }
            case "--show-import":
                options.importTab = iterator.next() ?? "postman"
            case "--show-settings":
                options.settingsTab = iterator.next() ?? "general"
            case "--show-runner":
                options.showRunner = true
            case "--onboarding-step":
                options.onboardingStep = iterator.next() ?? "hero"
            case "--screen":
                options.screen = iterator.next() ?? "welcome"
            default:
                break
            }
        }
        return options
    }

    /// Mock data for `--mock`, `--snapshot`, and `--record-demo` captures.
    var usesMock: Bool { mock || snapshotDirectory != nil || recordDemoDirectory != nil }

    func apply() {
        if let glass { Theme.shared.glassMode = glass }
        if let accent { Theme.shared.accentChoice = accent }
        if let appearance { NSApp.appearance = NSAppearance(named: appearance) }
    }
}
