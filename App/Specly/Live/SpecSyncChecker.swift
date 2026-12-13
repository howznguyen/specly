import Foundation
import SpeclyCore
import SpeclyOpenAPI

/// A newer copy of the spec that differs in operations: kept until the user reviews it in the
/// spec-change sheet (worker-0's `SpecDiff` and `RequestRebaser`).
struct PendingSpecChange: Sendable {
    let parsed: ParsedSpec
    let diff: SpecDiff
    let checkedAt: Date
    let validators: SpecValidators

    /// Operations added, removed and changed.
    var changeCount: Int { diff.added.count + diff.removed.count + diff.changed.count }
}

/// Live-mode spec checks: fetch the spec again when an API opens and on the Settings interval,
/// and set ``AppModel/specSync`` from the real result only (never a made-up "just now").
@MainActor
extension AppModel {
    /// Starts checking the open spec: once now, then every ``AppSettings/specRefetch`` interval.
    func startSpecChecks() {
        specCheckTask?.cancel()
        guard isLive, let live else { return }
        guard live.hasSpec else {
            specSync = .notChecked(reason: String(localized: "No OpenAPI spec linked to this collection"))
            return
        }
        specSync = .checking
        specCheckTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.checkSpecNow()
                // Re-read the interval each step, so a change in Settings applies without reopening.
                var waited = 0
                while !Task.isCancelled {
                    let step = min(15, AppSettings.shared.specRefetchSeconds ?? 15)
                    guard let interval = AppSettings.shared.specRefetchSeconds else {
                        try? await Task.sleep(for: .seconds(step)); continue
                    }
                    if waited >= interval { break }
                    try? await Task.sleep(for: .seconds(step))
                    waited += step
                }
            }
        }
    }

    func stopSpecChecks() {
        specCheckTask?.cancel()
        specCheckTask = nil
    }

    /// One check against the spec's source. Only GET requests are made.
    func checkSpecNow() async {
        guard let live else { return }
        let source: SpecSource = live.specURL.isFileURL ? .file(live.specURL) : .url(live.specURL)
        let refetcher = SpecRefetcher(fetcher: NIOSpecFetcher())
        let result = await refetcher.refetch(source, previous: live.parsed, validators: specValidators, headers: specHeaders)
        // The API may have been closed or replaced while the check ran.
        guard self.live?.specURL == live.specURL else { return }
        apply(result)
    }

    private func apply(_ result: SpecRefetchResult) {
        switch result {
        case let .unchanged(checkedAt, validators):
            specValidators = validators
            if pendingSpecChange == nil { specSync = .checked(at: checkedAt) }
        case let .changed(parsed, diff, checkedAt, validators):
            if diff.isEmpty {
                // Only text the diff ignores changed: keep the new copy quietly.
                specValidators = validators
                replaceSpecQuietly(with: parsed)
                if pendingSpecChange == nil { specSync = .checked(at: checkedAt) }
            } else {
                let pending = PendingSpecChange(parsed: parsed, diff: diff, checkedAt: checkedAt, validators: validators)
                pendingSpecChange = pending
                specSync = .changed(count: pending.changeCount)
            }
        case let .failed(failure):
            if failure.kind == .cancelled { return }
            // A change already found stays up for review; the failed check only replaces "In sync".
            if pendingSpecChange != nil { return }
            specSync = .notChecked(reason: failure.reason)
        }
    }

    /// The spec text changed but no operation did: swap the copy, keep drafts, responses and the selection.
    private func replaceSpecQuietly(with parsed: ParsedSpec) {
        guard let live else { return }
        var updated = LiveAPI(parsed: parsed, specURL: live.specURL)
        updated.pageURL = live.pageURL
        self.live = updated
    }

    /// A send could not reach the server: the spec cannot have been checked against it either.
    func noteSendCouldNotConnect(_ code: String) {
        guard isLive, live != nil, ["connect", "dns", "timeout", "tls", "tlsCertificate"].contains(code) else { return }
        if case .changed = specSync { return }
        specSync = .notChecked(reason: String(localized: "The server did not answer the last send"))
    }
}
