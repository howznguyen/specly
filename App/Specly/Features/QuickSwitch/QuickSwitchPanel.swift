import AppKit
import SwiftUI

/// ⌘K quick switcher: a borderless `NSPanel` floating over the main window with a glass
/// surface (fallback: material, solid under Reduce Transparency).
@MainActor
final class QuickSwitchPanel: NSObject, NSWindowDelegate {
    private let model: AppModel
    private var panel: NSPanel?

    init(model: AppModel) {
        self.model = model
    }

    var window: NSPanel? { panel }

    func toggle(over parent: NSWindow, query: String = "") {
        if let panel, panel.isVisible { close(); return }
        show(over: parent, query: query)
    }

    func show(over parent: NSWindow, query: String = "") {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let view = QuickSwitchView(model: model, initialQuery: query, onPick: { [weak self] id in
            self?.model.selectedRequestID = id
            self?.close()
        }, onCancel: { [weak self] in self?.close() })
        panel.contentViewController = NSHostingController(rootView: view.speclyTheme())
        let size = NSSize(width: 560, height: 380)
        let frame = parent.frame
        panel.setFrame(NSRect(x: frame.midX - size.width / 2, y: frame.maxY - size.height - 120, width: size.width, height: size.height), display: true)
        parent.addChildWindow(panel, ordered: .above)
        panel.makeKeyAndOrderFront(nil)
    }

    func close() {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    private func makePanel() -> NSPanel {
        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 380),
            styleMask: [.borderless, .fullSizeContentView],
            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = true
        panel.delegate = self
        return panel
    }

    func windowDidResignKey(_ notification: Notification) {
        close()
    }
}

/// Borderless panels refuse key status by default; the switcher needs it for typing.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct QuickSwitchView: View {
    @Bindable var model: AppModel
    var initialQuery: String
    var onPick: (String) -> Void
    var onCancel: () -> Void

    @State private var query = ""
    @State private var highlighted = 0
    @FocusState private var focused: Bool

    private var results: [(RequestGroup, RequestItem)] {
        let all = model.groups.flatMap { group in group.items.map { (group, $0) } }
        let trimmed = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !trimmed.isEmpty else { return all }
        return all.filter { "\($0.1.method.rawValue) \($0.1.path) \($0.0.tag)".lowercased().contains(trimmed) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Space.s) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted.color)
                TextField("Search requests, tags or paths", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($focused)
                    .noWritingTools()
                    .onSubmit { pick() }
                Keycaps(keys: ["esc"])
            }
            .padding(.horizontal, Space.l)
            .frame(height: 50)
            Divider().overlay(Palette.line.color)
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(Array(results.enumerated()), id: \.element.1.id) { index, pair in
                        Button { onPick(pair.1.id) } label: {
                            HStack(spacing: Space.s) {
                                MethodBadge(method: pair.1.method)
                                Text(pair.1.path).font(Typo.codeSmall)
                                Text(pair.0.tag).font(Typo.caption).foregroundStyle(Palette.faint.color)
                                Spacer()
                                SpecDot(status: pair.1.status)
                                if index == highlighted { Keycaps(keys: ["↩"]) }
                            }
                            .padding(.horizontal, Space.m)
                            .frame(height: 30)
                            .background(index == highlighted ? Theme.shared.accent.soft.color : .clear,
                                        in: RoundedRectangle(cornerRadius: Radius.s, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(Space.s)
            }
        }
        .frame(width: 560, height: 380)
        .speclySurface(.sheet, radius: Radius.l)
        .onAppear {
            query = initialQuery
            focused = true
        }
        .onChange(of: query) { highlighted = 0 }
        .onKeyPress(.downArrow) { highlighted = min(highlighted + 1, max(results.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { highlighted = max(highlighted - 1, 0); return .handled }
        .onExitCommand(perform: onCancel)
    }

    private func pick() {
        guard results.indices.contains(highlighted) else { return }
        onPick(results[highlighted].1.id)
    }
}
