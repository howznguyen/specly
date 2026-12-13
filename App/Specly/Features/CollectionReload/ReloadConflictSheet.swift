import SpeclyCore
import SwiftUI

/// Compact floating banner shown when an external YAML change conflicts with unsaved edits.
///
/// Mounted in an overlay above the content split so appearing and disappearing never shift
/// neighboring panes or controls (Zero-CLS). Uses `SurfaceRole.bar` (glass when floating).
/// Motion purpose & frequency (kn-motion): rare event. Enters and exits from the top edge on
/// `Motion.base`, collapsing to `.identity` under Reduce Motion.
struct ReloadConflictBanner: View {
    @Bindable var model: AppModel
    var onReview: () -> Void

    @SwiftUI.Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bannerTransition: AnyTransition {
        if reduceMotion { return .identity }
        return .asymmetric(
            insertion: .move(edge: .top).combined(with: .opacity),
            removal: .move(edge: .top).combined(with: .opacity)
        )
    }

    var body: some View {
        ZStack {
            if let pending = model.pendingReloadConflict {
                bannerContent(pending)
                    .transition(bannerTransition)
            }
        }
        .motion(Motion.base, value: model.pendingReloadConflict != nil)
    }

    private func bannerContent(_ pending: PendingReloadConflict) -> some View {
        let count = pending.conflictCount
        let headline = count == 1
            ? String(localized: "1 file conflict with disk changes")
            : String(localized: "\(count) file conflicts with disk changes")

        return HStack(spacing: Space.s) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Palette.warn.color)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)

            Text(verbatim: headline)
                .font(Typo.callout.weight(.medium))
                .foregroundStyle(Palette.ink.color)
                .lineLimit(1)

            if pending.cleanChangeCount > 0 {
                Text(verbatim: "·")
                    .font(Typo.caption)
                    .foregroundStyle(Palette.faint.color)
                    .accessibilityHidden(true)
                Text(pending.cleanChangeCount == 1
                     ? String(localized: "1 clean update")
                     : String(localized: "\(pending.cleanChangeCount) clean updates"))
                    .font(Typo.caption)
                    .foregroundStyle(Palette.muted.color)
                    .lineLimit(1)
            }

            Button("Review…", action: onReview)
                .buttonStyle(.specly(.primary, size: .small))
        }
        .padding(.leading, Space.m)
        .padding(.trailing, Space.s)
        .frame(minHeight: 36)
        .speclySurface(.bar, radius: Radius.l, tint: Palette.warn.color)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(headline)
    }
}

/// Sheet presenting every file conflict detected by `ReloadDiffer` when a YAML collection changes
/// outside Specly while unsaved edits exist. Each conflict defaults to "Keep my edits" so no edit
/// is ever dropped silently.
struct ReloadConflictSheet: View {
    @Bindable var model: AppModel
    var onLater: () -> Void = {}
    var onResolved: () -> Void = {}

    @State private var choices: [ReloadItem: ReloadConflictChoice] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(Space.xl)
            Divider().overlay(Palette.line.color)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.l) {
                    if let pending = model.pendingReloadConflict {
                        if pending.cleanChangeCount > 0 {
                            cleanUpdatesNote(pending)
                        }
                        conflictList(pending)
                    }
                }
                .padding(Space.xl)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 420)
            Divider().overlay(Palette.line.color)
            footer.padding(Space.xl)
        }
        .frame(width: 640)
        .sheetBackground()
        .onAppear { seedChoices() }
    }

    private func seedChoices() {
        guard let conflicts = model.pendingReloadConflict?.diff.conflicts else { return }
        for conflict in conflicts where choices[conflict.item] == nil {
            choices[conflict.item] = .keepMine
        }
    }

    // MARK: Header

    private var header: some View {
        let pending = model.pendingReloadConflict
        let count = pending?.conflictCount ?? 0
        let collectionName = model.diskStore?.collection.name ?? model.live?.title ?? String(localized: "Collection")
        let subtitleText = count == 1
            ? String(localized: "\(collectionName) · 1 item changed both in Specly and on disk")
            : String(localized: "\(collectionName) · \(count) items changed both in Specly and on disk")

        return HStack(alignment: .top, spacing: Space.m) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Palette.warn.color)
                .frame(width: 40, height: 40)
                .background(Palette.warnSoft.color, in: RoundedRectangle(cornerRadius: Radius.m, style: .continuous))
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Collection changed on disk")
                    .font(Typo.title)
                    .foregroundStyle(Palette.ink.color)
                Text(verbatim: subtitleText)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: Space.s)

            HStack(spacing: Space.xs) {
                countChip(
                    count,
                    tone: .warn,
                    symbol: "exclamationmark.triangle",
                    label: String(localized: "conflicts")
                )
                if let clean = pending?.cleanChangeCount, clean > 0 {
                    countChip(
                        clean,
                        tone: .ok,
                        symbol: "arrow.down.doc",
                        label: String(localized: "clean updates")
                    )
                }
            }
        }
    }

    private func countChip(_ value: Int, tone: Tone, symbol: String, label: String) -> some View {
        HStack(spacing: Space.xs) {
            Image(systemName: symbol)
                .font(.system(size: 9, weight: .semibold))
                .frame(width: 10, height: 10)
            Text(verbatim: "\(value)")
                .font(Typo.digits(11, weight: .semibold))
        }
        .foregroundStyle(tone.foreground)
        .padding(.horizontal, Space.xs + Space.xxs)
        .frame(height: 20)
        .background(tone.soft, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value) \(label)")
    }

    // MARK: Body

    private func cleanUpdatesNote(_ pending: PendingReloadConflict) -> some View {
        let count = pending.cleanChangeCount
        let message = count == 1
            ? String(localized: "1 other file changed cleanly on disk and will reload automatically.")
            : String(localized: "\(count) other files changed cleanly on disk and will reload automatically.")

        return HStack(spacing: Space.s) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.ok.color)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
            Text(verbatim: message)
                .font(Typo.callout)
                .foregroundStyle(Palette.muted.color)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(Space.m)
        .speclyCard()
    }

    private func conflictList(_ pending: PendingReloadConflict) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                SectionLabel(text: String(localized: "Conflicts"))
                Spacer(minLength: Space.s)
                if pending.diff.conflicts.count > 1 {
                    Button("Keep all my edits") {
                        setAllChoices(pending.diff.conflicts, to: .keepMine)
                    }
                    .buttonStyle(.specly(.ghost, size: .small))

                    Button("Use all disk versions") {
                        setAllChoices(pending.diff.conflicts, to: .useDisk)
                    }
                    .buttonStyle(.specly(.ghost, size: .small))
                }
            }

            ForEach(pending.diff.conflicts, id: \.item) { conflict in
                ConflictCard(
                    conflict: conflict,
                    choice: binding(for: conflict.item)
                )
            }
        }
    }

    private func setAllChoices(_ conflicts: [ReloadConflict], to choice: ReloadConflictChoice) {
        withMotion(Motion.fast) {
            for conflict in conflicts {
                choices[conflict.item] = choice
            }
        }
    }

    private func binding(for item: ReloadItem) -> Binding<ReloadConflictChoice> {
        Binding(
            get: { choices[item] ?? .keepMine },
            set: { choices[item] = $0 }
        )
    }

    // MARK: Footer

    private var footer: some View {
        let conflicts = model.pendingReloadConflict?.diff.conflicts ?? []
        let keepCount = conflicts.filter { (choices[$0.item] ?? .keepMine) == .keepMine }.count
        let diskCount = conflicts.count - keepCount

        let summaryText: String
        if diskCount == 0 {
            summaryText = String(localized: "Keeping your edits for all conflicts.")
        } else if keepCount == 0 {
            summaryText = String(localized: "Using the disk version for all conflicts.")
        } else {
            summaryText = String(localized: "Keeping \(keepCount) local, using \(diskCount) from disk.")
        }

        return HStack(spacing: Space.s) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Palette.ok.color)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)

            Text(verbatim: summaryText)
                .font(Typo.callout)
                .foregroundStyle(Palette.muted.color)
                .lineLimit(1)

            Spacer(minLength: Space.s)

            Button("Later", action: onLater)
                .buttonStyle(.speclySecondary)
                .keyboardShortcut(.cancelAction)

            Button("Apply resolution") {
                model.applyReloadConflictResolution(choices: choices)
                onResolved()
            }
            .buttonStyle(.speclyPrimary)
            .keyboardShortcut(.defaultAction)
        }
    }
}

private struct ConflictCard: View {
    let conflict: ReloadConflict
    @Binding var choice: ReloadConflictChoice

    private static let choiceItems: [SpeclySegmented<ReloadConflictChoice>.Item] = [
        .init(value: .keepMine, title: String(localized: "Keep my edits")),
        .init(value: .useDisk, title: String(localized: "Use disk version")),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack(spacing: Space.s) {
                TagBadge(text: kindBadgeText, tone: .neutral)
                Text(verbatim: displayPath)
                    .font(Typo.codeSmall.weight(.semibold))
                    .foregroundStyle(Palette.ink.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: Space.s)
                SpeclySegmented(selection: $choice, items: Self.choiceItems, compact: true)
                    .fixedSize()
            }

            HStack(spacing: Space.xs + Space.xxs) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.warn.color)
                    .frame(width: 12, height: 12)
                    .accessibilityHidden(true)
                Text(verbatim: conflictDescription)
                    .font(Typo.callout)
                    .foregroundStyle(Palette.muted.color)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !conflict.localFields.isEmpty || !conflict.diskFields.isEmpty {
                VStack(alignment: .leading, spacing: Space.xs) {
                    if !conflict.localFields.isEmpty {
                        fieldLine(
                            label: String(localized: "Your edits:"),
                            fields: conflict.localFields
                        )
                    }
                    if !conflict.diskFields.isEmpty {
                        fieldLine(
                            label: String(localized: "Disk changes:"),
                            fields: conflict.diskFields
                        )
                    }
                }
                .padding(.top, Space.xxs)
            }
        }
        .padding(Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .speclyCard()
    }

    private func fieldLine(label: String, fields: [String]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs + Space.xxs) {
            Text(verbatim: label)
                .font(Typo.caption.weight(.medium))
                .foregroundStyle(Palette.muted.color)
            Text(verbatim: fields.joined(separator: ", "))
                .font(Typo.codeSmall)
                .foregroundStyle(Palette.ink.color)
                .lineLimit(2)
        }
    }

    private var kindBadgeText: String {
        switch conflict.item.kind {
        case .collection: String(localized: "COLLECTION")
        case .folder: String(localized: "FOLDER")
        case .request: String(localized: "REQUEST")
        case .environment: String(localized: "ENV")
        }
    }

    private var displayPath: String {
        switch conflict.item.kind {
        case .collection:
            return CollectionFiles.collectionFileName
        case .folder:
            return conflict.item.path.isEmpty
                ? CollectionFiles.folderFileName
                : "\(conflict.item.path)/\(CollectionFiles.folderFileName)"
        case .request:
            return "\(conflict.item.path).yaml"
        case .environment:
            return "\(CollectionFiles.environmentsDirectory)/\(conflict.item.path).yaml"
        }
    }

    private var conflictDescription: String {
        switch conflict.kind {
        case .bothChanged:
            return String(localized: "Edited in Specly and changed on disk")
        case .editedRemovedOnDisk:
            return String(localized: "Edited in Specly, deleted on disk")
        case .removedEditedOnDisk:
            return String(localized: "Deleted in Specly, changed on disk")
        case .bothAdded:
            return String(localized: "Added in Specly and on disk with different content")
        }
    }
}
