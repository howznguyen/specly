import AppKit
import SwiftUI

/// The Settings window (⌘,): a native toolbar-tab window with General, Requests and Spec.
@MainActor
final class SettingsWindowController: NSWindowController {
    static let shared = SettingsWindowController()

    private init() {
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.canPropagateSelectedChildViewControllerTitle = true
        for (title, symbol, view) in [
            (String(localized: "General"), "gearshape", AnyView(GeneralSettingsView())),
            (String(localized: "Requests"), "paperplane", AnyView(RequestSettingsView())),
            (String(localized: "Spec"), "doc.text.magnifyingglass", AnyView(SpecSettingsView())),
        ] {
            let host = NSHostingController(rootView: view.speclyTheme())
            host.sizingOptions = [.preferredContentSize]
            host.title = title
            let item = NSTabViewItem(viewController: host)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.title = String(localized: "General")
        // Centre only the first time; later launches reopen where the user left it.
        if !window.setFrameUsingName("SpeclySettings") { window.center() }
        window.setFrameAutosaveName("SpeclySettings")
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Shows the window on `tab` (`general`, `requests`, `spec`), without activating the app.
    func show(tab: String?) {
        if let tab, let tabs = contentViewController as? NSTabViewController {
            tabs.selectedTabViewItemIndex = ["general", "requests", "spec"].firstIndex(of: tab) ?? 0
        }
        window?.orderFront(nil)
    }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }
}

/// Appearance and accent.
struct GeneralSettingsView: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Picker("Appearance", selection: $settings.appearance) {
                    ForEach(AppSettings.Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                LabeledContent("Accent") {
                    AccentSwatches(selection: $settings.accent)
                }
            } footer: {
                Text("The accent colours Send, links and the selected row's leading bar. Status colours do not change.")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.muted.color)
            }

            Section {
                Toggle("Check for updates automatically", isOn: $settings.checkForUpdatesAutomatically)
                LabeledContent("Version \(UpdateCoordinator.shared.currentVersion)") {
                    Button(UpdateCoordinator.shared.isChecking ? String(localized: "Checking…") : String(localized: "Check Now…")) {
                        UpdateCoordinator.shared.checkForUpdates(interactive: true)
                    }
                    .buttonStyle(.specly(.secondary, size: .small))
                    .disabled(UpdateCoordinator.shared.isChecking)
                }
            } header: {
                Text("Updates")
            } footer: {
                Text("Checks GitHub Releases directly. No machine identifiers or telemetry are sent.")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.muted.color)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Timeout and redirects for requests sent from the request pane.
struct RequestSettingsView: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                LabeledContent("Timeout") {
                    HStack(spacing: Space.s) {
                        Text(settings.requestTimeoutSeconds == 0 ? String(localized: "None")
                             : String(localized: "\(settings.requestTimeoutSeconds) s"))
                            .font(Typo.digits(13))
                        Stepper("Timeout", value: $settings.requestTimeoutSeconds, in: 0...600, step: 5).labelsHidden()
                    }
                }
            } footer: {
                Text("How long a send may take, redirects included. 0 waits until the server answers.")
                    .font(Typo.caption).foregroundStyle(Palette.muted.color)
            }
            Section {
                Toggle("Follow redirects", isOn: $settings.followRedirects)
                LabeledContent("At most") {
                    HStack(spacing: Space.s) {
                        Text(String(localized: "\(settings.maxRedirects) redirects")).font(Typo.digits(13))
                        Stepper("At most", value: $settings.maxRedirects, in: 1...30).labelsHidden()
                    }
                }
                .disabled(!settings.followRedirects)
            } footer: {
                Text("Off: the response shown is the 3xx the server sent, with its Location header.")
                    .font(Typo.caption).foregroundStyle(Palette.muted.color)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// How often the open spec is checked again.
struct SpecSettingsView: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Form {
            Section {
                Picker("Check the spec for changes", selection: $settings.specRefetch) {
                    ForEach(AppSettings.RefetchInterval.allCases) { Text($0.title).tag($0) }
                }
            } footer: {
                Text("Specly fetches the spec again when an API opens and on this interval. The toolbar shows when it last checked.")
                    .font(Typo.caption).foregroundStyle(Palette.muted.color)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// One swatch per accent, the selected one ringed: menu pickers drop the colour of their symbols.
private struct AccentSwatches: View {
    @Binding var selection: AccentChoice

    var body: some View {
        HStack(spacing: Space.m) {
            ForEach(AccentChoice.allCases, id: \.self) { choice in
                let selected = choice == selection
                Button { selection = choice } label: {
                    VStack(spacing: Space.xs) {
                        Circle()
                            .fill(choice.palette.base.color)
                            .frame(width: 18, height: 18)
                            .padding(3)
                            .overlay(Circle().strokeBorder(selected ? Palette.ink.color.opacity(0.6) : .clear, lineWidth: 1.5))
                        Text(choice.title)
                            .font(Typo.caption.weight(selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Palette.ink.color : Palette.muted.color)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(choice.title)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }
}
