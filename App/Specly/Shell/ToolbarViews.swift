import SwiftUI

/// "In sync with openapi.json · 2 min ago" or "Spec changed · 3 changes · review".
struct SpecSyncPill: View {
    @Bindable var model: AppModel
    var onOpenChanges: () -> Void = {}

    var body: some View {
        Button {
            if case .changed = model.specSync { onOpenChanges() }
        } label: {
            switch model.specSync {
            case _ where model.isLive && model.live == nil:
                StatusPill(tone: .neutral, text: String(localized: "No spec connected"), capsule: true)
            case let .inSync(ago):
                StatusPill(tone: .ok, text: String(localized: "In sync with \(fileName) · \(ago)"), capsule: true)
            case .checking:
                StatusPill(tone: .neutral, text: String(localized: "Checking \(fileName)…"), capsule: true)
            case let .checked(at):
                // The age moves on its own: re-rendered every 30 s from the real check time.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    StatusPill(tone: .ok, text: String(localized: "In sync with \(fileName) · \(Self.ago(at, now: context.date))"), capsule: true)
                }
            case let .changed(count):
                StatusPill(tone: .warn, text: count == 1 ? String(localized: "Spec changed · 1 change · review")
                           : String(localized: "Spec changed · \(count) changes · review"), systemImage: "arrow.triangle.2.circlepath", capsule: true)
            case .notChecked:
                StatusPill(tone: .neutral, text: String(localized: "Spec not checked"), systemImage: "exclamationmark.circle", capsule: true)
            }
        }
        .buttonStyle(.plain)
        .fixedSize()
        // Keyed on the kind of state: a poll that only moves the check time replays nothing (kn-motion).
        .motion(Motion.snappy, value: syncKind)
        .help(model.isLive && model.live == nil ? String(localized: "Open an API to follow its spec") : syncHelp)
        .accessibilityLabel("Spec sync status")
    }

    private var fileName: String { model.live?.specFileName ?? MockData.specFile }

    private var syncKind: String {
        switch model.specSync {
        case .inSync, .checked: "in-sync"
        case .checking: "checking"
        case let .changed(count): "changed-\(count)"
        case .notChecked: "not-checked"
        }
    }

    /// "just now" under a minute, then "2 min ago", "1 hr ago" (the system's short relative style).
    static func ago(_ date: Date, now: Date) -> String {
        if now.timeIntervalSince(date) < 60 { return String(localized: "just now") }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }

    /// Where the spec comes from (the docs page when one led to it) and what the pill means.
    private var syncHelp: String {
        if case let .notChecked(reason) = model.specSync {
            return String(localized: "Could not check the spec: \(reason)") + "\n" + String(localized: "Specly tries again on the interval set in Settings.")
        }
        let meaning = String(localized: "Whether this collection matches the latest spec; click to review changes")
        guard let live = model.live else { return meaning }
        if let page = live.pageURL {
            return String(localized: "From \(page.absoluteString) (spec read from \(live.specURL.absoluteString))") + "\n" + meaning
        }
        return String(localized: "From \(live.specURL.absoluteString)") + "\n" + meaning
    }
}
