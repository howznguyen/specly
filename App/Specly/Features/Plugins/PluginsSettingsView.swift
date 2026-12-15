import AppKit
import SpeclyPlugins
import SwiftUI

/// Settings > Plugins tab: manages built-in extensions/starter packs and sandboxed QuickJS user plugins.
struct PluginsSettingsView: View {
    @Bindable private var manager = PluginManager.shared
    @State private var statusBanner: (message: String, isError: Bool)?
    @Environment(Theme.self) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            builtInSection
            userPluginsSection
            if !manager.loadIssues.isEmpty {
                loadIssuesSection
            }
        }
        .onAppear {
            manager.reload()
        }
    }

    // MARK: - Built-in Extensions & Starter Packs

    private var builtInSection: some View {
        SettingsSection(
            String(localized: "Built-in Extensions & Starter Packs"),
            footer: String(localized: "Built-in packs run locally with zero external network access. Toggle any extension off to hide its generators, template functions, or tools.")
        ) {
            let items = manager.builtInPlugins
            ForEach(Array(items.enumerated()), id: \.element.id) { index, plugin in
                builtInPluginRow(plugin, divider: index < items.count - 1)
            }
        }
    }

    private func builtInPluginRow(_ plugin: InstalledPlugin, divider: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: Space.m) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(spacing: Space.xs) {
                        Text(plugin.manifest.name)
                            .font(Typo.body.weight(.medium))
                            .foregroundStyle(plugin.isEnabled ? Palette.ink.color : Palette.muted.color)
                        versionBadge(plugin.manifest.version)
                        ForEach(plugin.manifest.capabilities, id: \.self) { cap in
                            capabilityBadge(cap)
                        }
                    }

                    Text(plugin.manifest.description)
                        .font(Typo.caption)
                        .foregroundStyle(Palette.muted.color)
                        .fixedSize(horizontal: false, vertical: true)

                    if let detail = pluginContentsSummary(plugin) {
                        Text(detail)
                            .font(Font.system(size: 11, design: .monospaced))
                            .foregroundStyle(Palette.faint.color)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Spacer(minLength: Space.s)

                Toggle("", isOn: Binding(
                    get: { plugin.isEnabled },
                    set: { enabled in
                        manager.setEnabled(enabled, for: plugin.id)
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .padding(.top, 2)
                .accessibilityLabel(String(localized: "Enable \(plugin.manifest.name)"))
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, 11)

            if divider {
                Rectangle()
                    .fill(Palette.line.color)
                    .frame(height: 1)
                    .padding(.leading, Space.m)
            }
        }
    }

    // MARK: - User Plugins (~/.specly/plugins)

    private var userPluginsSection: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .center, spacing: Space.s) {
                Text(String(localized: "User Plugins (~/.specly/plugins)"))
                    .font(Typo.captionStrong)
                    .foregroundStyle(Palette.muted.color)
                    .padding(.leading, 2)

                Spacer(minLength: Space.xs)

                Button {
                    manager.reload()
                    statusBanner = (String(localized: "Reloaded plugins from ~/.specly/plugins."), false)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .buttonStyle(.specly(.ghost, size: .small))
                .help(String(localized: "Reload user plugins"))
                .accessibilityLabel(String(localized: "Reload user plugins"))

                Button(String(localized: "Open Plugins Folder")) {
                    manager.openPluginsFolder()
                }
                .buttonStyle(.specly(.secondary, size: .small))
                .fixedSize()
            }

            VStack(spacing: 0) {
                if manager.userPlugins.isEmpty {
                    VStack(alignment: .leading, spacing: Space.s) {
                        HStack(spacing: Space.s) {
                            Image(systemName: "puzzlepiece.extension")
                                .font(.system(size: 14))
                                .foregroundStyle(Palette.faint.color)
                                .accessibilityHidden(true)
                            Text(String(localized: "No user plugins installed yet."))
                                .font(Typo.body.weight(.medium))
                                .foregroundStyle(Palette.ink.color)
                        }
                        Text(String(localized: "Drop a folder with plugin.yaml and a JavaScript entry file into ~/.specly/plugins, or create a sample plugin to get started. All user JS plugins run inside a QuickJS sandbox with a 250 ms CPU limit, 16 MB memory cap, and zero OS or network access."))
                            .font(Typo.caption)
                            .foregroundStyle(Palette.muted.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(Space.m)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    let items = manager.userPlugins
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, plugin in
                        userPluginRow(plugin, divider: index < items.count - 1)
                    }
                }

                Rectangle()
                    .fill(Palette.line.color)
                    .frame(height: 1)

                HStack(spacing: Space.s) {
                    Button {
                        installPluginFolder()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 11, weight: .medium))
                            Text(String(localized: "Install Plugin Folder…"))
                        }
                    }
                    .buttonStyle(.specly(.primary, size: .small))
                    .fixedSize()

                    Button {
                        createSamplePlugin()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text(String(localized: "Create Sample Plugin"))
                        }
                    }
                    .buttonStyle(.specly(.secondary, size: .small))
                    .fixedSize()

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Space.m)
                .padding(.vertical, Space.s)
                .background(Palette.codeBackground.color.opacity(0.65))
            }
            .clipShape(RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
            .background(Palette.pane.color, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.m, style: .continuous)
                    .strokeBorder(Palette.line.color, lineWidth: 1)
            )

            if let banner = statusBanner {
                Text(banner.message)
                    .font(Typo.caption)
                    .foregroundStyle(banner.isError ? Palette.bad.color : Palette.ok.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 2)
                    .padding(.top, 2)
            } else {
                Text(String(localized: "QuickJS plugins can implement speclyGenerateCode(generatorId, request) and speclyTemplateFunction(name, args)."))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.faint.color)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 2)
                    .padding(.top, 2)
            }
        }
    }

    private func userPluginRow(_ plugin: InstalledPlugin, divider: Bool) -> some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: Space.s) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    HStack(spacing: Space.xs) {
                        Text(plugin.manifest.name)
                            .font(Typo.body.weight(.medium))
                            .foregroundStyle(plugin.isEnabled ? Palette.ink.color : Palette.muted.color)
                        versionBadge(plugin.manifest.version)
                        ForEach(plugin.manifest.capabilities, id: \.self) { cap in
                            capabilityBadge(cap)
                        }
                    }

                    if !plugin.manifest.description.isEmpty {
                        Text(plugin.manifest.description)
                            .font(Typo.caption)
                            .foregroundStyle(Palette.muted.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: Space.xs) {
                        Text(plugin.manifest.id)
                            .font(Font.system(size: 11, design: .monospaced))
                            .foregroundStyle(Palette.faint.color)
                        if let author = plugin.manifest.author, !author.isEmpty {
                            Text("·")
                                .font(Typo.caption)
                                .foregroundStyle(Palette.faint.color)
                            Text(author)
                                .font(Typo.caption)
                                .foregroundStyle(Palette.faint.color)
                        }
                    }

                    if let detail = pluginContentsSummary(plugin) {
                        Text(detail)
                            .font(Font.system(size: 11, design: .monospaced))
                            .foregroundStyle(Palette.muted.color)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: Space.s)

                HStack(spacing: Space.s) {
                    Toggle("", isOn: Binding(
                        get: { plugin.isEnabled },
                        set: { enabled in
                            manager.setEnabled(enabled, for: plugin.id)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .accessibilityLabel(String(localized: "Enable \(plugin.manifest.name)"))

                    Button {
                        uninstallPlugin(plugin)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                    }
                    .buttonStyle(.specly(.ghost, size: .small))
                    .help(String(localized: "Uninstall \(plugin.manifest.name)"))
                    .accessibilityLabel(String(localized: "Uninstall \(plugin.manifest.name)"))
                }
                .padding(.top, 2)
            }
            .padding(.horizontal, Space.m)
            .padding(.vertical, 10)

            if divider {
                Rectangle()
                    .fill(Palette.line.color)
                    .frame(height: 1)
                    .padding(.leading, Space.m)
            }
        }
    }

    // MARK: - Load Diagnostics

    private var loadIssuesSection: some View {
        SettingsSection(
            String(localized: "Plugin Load Diagnostics"),
            footer: String(localized: "Fix the reported plugin.yaml or script path, then reload.")
        ) {
            let issues = manager.loadIssues
            ForEach(Array(issues.enumerated()), id: \.element.id) { index, issue in
                VStack(spacing: 0) {
                    HStack(alignment: .top, spacing: Space.s) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.warn.color)
                            .padding(.top, 2)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(issue.folderName)
                                .font(Typo.codeSmall.weight(.medium))
                                .foregroundStyle(Palette.ink.color)
                            Text(issue.message)
                                .font(Typo.caption)
                                .foregroundStyle(Palette.muted.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, Space.m)
                    .padding(.vertical, Space.s)

                    if index < issues.count - 1 {
                        Rectangle()
                            .fill(Palette.line.color)
                            .frame(height: 1)
                            .padding(.leading, Space.m)
                    }
                }
            }
        }
    }

    // MARK: - Badges & Summaries

    private func versionBadge(_ version: String) -> some View {
        Text("v\(version)")
            .font(Typo.badge)
            .foregroundStyle(Palette.muted.color)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(Palette.selection.color, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
    }

    private func capabilityBadge(_ capability: PluginCapability) -> some View {
        let title: String
        let foreground: Color
        let background: Color
        switch capability {
        case .codeGenerator:
            title = String(localized: "Code Generator")
            foreground = theme.accent.base.color
            background = theme.accent.soft.color
        case .templateFunction:
            title = String(localized: "Template Functions")
            foreground = Palette.ok.color
            background = Palette.okSoft.color
        case .extensionTool:
            title = String(localized: "Extension")
            foreground = Palette.muted.color
            background = Palette.selection.color
        }
        return Text(title)
            .font(Typo.badge)
            .foregroundStyle(foreground)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(background, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
    }

    private func pluginContentsSummary(_ plugin: InstalledPlugin) -> String? {
        var segments: [String] = []
        if !plugin.manifest.codeGenerators.isEmpty {
            let names = plugin.manifest.codeGenerators.map(\.name).joined(separator: ", ")
            segments.append(names)
        }
        if !plugin.manifest.templateFunctions.isEmpty {
            let funcs = plugin.manifest.templateFunctions.map { "\($0.name)()" }.joined(separator: ", ")
            segments.append(funcs)
        }
        return segments.isEmpty ? nil : segments.joined(separator: " · ")
    }

    // MARK: - Actions

    private func installPluginFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Install Plugin")
        panel.message = String(localized: "Select a plugin folder containing plugin.yaml and its JavaScript entry file.")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let installed = try manager.install(from: url)
            statusBanner = (String(localized: "Installed \(installed.manifest.name) (v\(installed.manifest.version))."), false)
        } catch {
            statusBanner = (error.localizedDescription, true)
        }
    }

    private func createSamplePlugin() {
        do {
            let sample = try manager.createSamplePlugin()
            statusBanner = (String(localized: "Created \(sample.manifest.name) in ~/.specly/plugins/hello-generator."), false)
        } catch {
            statusBanner = (error.localizedDescription, true)
        }
    }

    private func uninstallPlugin(_ plugin: InstalledPlugin) {
        do {
            try manager.uninstall(id: plugin.id)
            statusBanner = (String(localized: "Uninstalled \(plugin.manifest.name)."), false)
        } catch {
            statusBanner = (error.localizedDescription, true)
        }
    }
}
