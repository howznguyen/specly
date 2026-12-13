import SwiftUI

/// "openapi.json changed": endpoint diff (added, changed, removed), notes on what of the
/// user's own edits is kept, and Apply / Later.
struct SpecChangedSheet: View {
    var changes: [SpecChange] = MockData.specChanges
    var onLater: () -> Void = {}
    var onApply: () -> Void = {}
    /// Show every row at once (snapshots).
    var staticRows = false

    @State private var shown = 0
    @Environment(Theme.self) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(Space.xl)
            VStack(spacing: Space.s) {
                ForEach(Array(changes.enumerated()), id: \.element.id) { index, change in
                    if staticRows || index < shown {
                        DiffRow(change: change)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
            }
            .padding(.horizontal, Space.xl)
            .motion(Motion.gentle, value: shown)
            footer
                .padding(Space.xl)
        }
        .frame(width: 600)
        .sheetBackground()
        .task {
            guard !staticRows else { return }
            for index in changes.indices {
                try? await Task.sleep(for: .seconds(Motion.reduceMotion ? 0 : Motion.staggerStep(count: 4)))
                shown = index + 1
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Image(systemName: "arrow.triangle.2.circlepath.doc.on.clipboard")
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(Palette.warn.color)
                .frame(width: 40, height: 40)
                .background(Palette.warnSoft.color, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text("openapi.json changed").font(Typo.title)
                Text("localhost:3000/openapi.json · detected at 10:42 · \(changes.count) changes affect the collection")
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            HStack(spacing: Space.xs) {
                count(kind: .added, tone: .ok, symbol: "plus")
                count(kind: .changed, tone: .warn, symbol: "pencil")
                count(kind: .removed, tone: .bad, symbol: "minus")
            }
        }
    }

    private func count(kind: SpecChange.Kind, tone: Tone, symbol: String) -> some View {
        let value = changes.filter { $0.kind == kind }.count
        return HStack(spacing: 3) {
            Image(systemName: symbol).font(.system(size: 9, weight: .bold))
            Text("\(value)").font(Typo.digits(11, weight: .semibold))
        }
        .foregroundStyle(tone.foreground)
        .padding(.horizontal, 6)
        .frame(height: 20)
        .background(tone.soft, in: Capsule())
    }

    private var footer: some View {
        HStack(spacing: Space.s) {
            Image(systemName: "lock.shield").foregroundStyle(Palette.ok.color)
            Text("Your edits are always kept.")
                .font(Typo.callout)
                .foregroundStyle(Palette.muted.color)
            Spacer()
            Button("Later", action: onLater)
                .buttonStyle(.speclySecondary)
                .keyboardShortcut(.cancelAction)
            Button("Apply \(changes.count) changes", action: onApply)
                .buttonStyle(.speclyPrimary)
                .keyboardShortcut(.defaultAction)
        }
    }
}

/// One endpoint change row.
private struct DiffRow: View {
    let change: SpecChange

    private var tone: Tone {
        switch change.kind {
        case .added: .ok
        case .changed: .warn
        case .removed: .bad
        }
    }

    private var label: String {
        switch change.kind {
        case .added: String(localized: "NEW")
        case .changed: String(localized: "EDIT")
        case .removed: String(localized: "GONE")
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: Space.m) {
            Text(label)
                .font(Typo.badge)
                .tracking(0.5)
                .foregroundStyle(tone.foreground)
                .frame(width: 40, height: 20)
                .background(tone.soft, in: RoundedRectangle(cornerRadius: Radius.xs, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: Space.s) {
                    MethodBadge(method: change.method, width: nil)
                    Text(change.path)
                        .font(Typo.code)
                        .strikethrough(change.kind == .removed, color: Palette.bad.color.opacity(0.6))
                }
                Text(change.summary)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
                if let kept = change.keptNote {
                    Label(kept, systemImage: "checkmark.shield")
                        .font(Typo.caption.weight(.medium))
                        .foregroundStyle(Palette.ok.color)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(Space.m)
        .speclyCard()
        .accessibilityElement(children: .combine)
    }
}

extension View {
    /// Background for sheet content: lets the system glass sheet show through when glass is on,
    /// and paints the fallback surface otherwise.
    func sheetBackground() -> some View {
        modifier(SheetBackground())
    }
}

private struct SheetBackground: ViewModifier {
    @Environment(Theme.self) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        switch theme.rendering(reduceTransparency: reduceTransparency, increaseContrast: contrast == .increased) {
        // Liquid Glass on a sheet took a warm tint from what was behind the window (#28231F in dark):
        // sheets are drawn on the neutral window colour, as the solid fallback is.
        case .glass: content.background(Palette.window.color)
        case .material: content.background(Palette.window.color.opacity(0.92)).background(.regularMaterial)
        case .solid: content.background(Palette.window.color)
        }
    }
}
