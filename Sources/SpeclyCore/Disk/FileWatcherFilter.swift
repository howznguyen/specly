import Foundation

/// Pure-Swift filtering and burst coalescing for file watcher events under a collection root.
///
/// Kept in `SpeclyCore` without platform imports so ignore rules and burst thresholds are
/// shared and unit-tested identically on macOS and Linux.
public enum FileWatcherFilter {
    /// More than this many non-ignored changes in a single batch coalesce into one `.rescan`.
    public static let defaultBurstThreshold = 30

    private static let ignoredDirectories: Set<String> = [".git", ".specly"]
    private static let ignoredFileNames: Set<String> = [".DS_Store", "4913"]
    private static let ignoredSuffixes: [String] = [
        "~",
        ".swp",
        ".swo",
        ".swx",
        ".tmp",
        ".temp",
        ".bak",
        ".part",
        ".crdownload",
    ]

    /// Returns `eventPath` relative to `rootPath` with forward slashes and no leading slash,
    /// or `nil` when `eventPath` is outside `rootPath`.
    public static func relativePath(of eventPath: String, under rootPath: String) -> String? {
        let normalizedRoot = normalizeSeparators(rootPath).trimmingTrailingSlashes()
        let normalizedEvent = normalizeSeparators(eventPath).trimmingTrailingSlashes()
        guard !normalizedRoot.isEmpty else { return nil }
        if normalizedEvent == normalizedRoot {
            return ""
        }
        let prefix = normalizedRoot == "/" ? "/" : normalizedRoot + "/"
        guard normalizedEvent.hasPrefix(prefix) else { return nil }
        return String(normalizedEvent.dropFirst(prefix.count))
    }

    /// True when a relative path should be ignored by the collection watcher.
    ///
    /// Ignores `.git/`, `.specly/`, `.DS_Store`, any hidden path segment starting with `.`,
    /// editor swap/backup/temp files (`.swp`, `.swo`, `.tmp`, `~`, `#...#`), and empty paths.
    public static func shouldIgnore(relativePath: String) -> Bool {
        let normalized = normalizeSeparators(relativePath)
            .trimmingLeadingSlashes()
            .trimmingTrailingSlashes()
        guard !normalized.isEmpty else { return true }

        let segments = normalized.split(separator: "/").map(String.init)
        guard !segments.isEmpty else { return true }

        for segment in segments {
            if ignoredDirectories.contains(segment) || ignoredFileNames.contains(segment) {
                return true
            }
            if segment.hasPrefix(".") {
                return true
            }
        }

        if let fileName = segments.last {
            if fileName.hasPrefix("#") && fileName.hasSuffix("#") {
                return true
            }
            let lowered = fileName.lowercased()
            for suffix in ignoredSuffixes where lowered.hasSuffix(suffix) {
                return true
            }
        }

        return false
    }

    /// Filters ignored paths, collapses duplicates per path, and coalesces large bursts or
    /// explicit rescan flags into a single `FileChange(kind: .rescan, path: "")`.
    public static func normalize(
        _ changes: [FileChange],
        forceRescan: Bool = false,
        burstThreshold: Int = defaultBurstThreshold
    ) -> [FileChange] {
        if forceRescan || changes.contains(where: { $0.kind == .rescan }) {
            return [FileChange(kind: .rescan, path: "")]
        }

        var kept: [FileChange] = []
        kept.reserveCapacity(changes.count)

        for change in changes {
            let cleanPath = normalizeSeparators(change.path)
                .trimmingLeadingSlashes()
                .trimmingTrailingSlashes()
            guard !shouldIgnore(relativePath: cleanPath) else { continue }
            kept.append(FileChange(kind: change.kind, path: cleanPath))
        }

        guard !kept.isEmpty else { return [] }

        let limit = max(1, burstThreshold)
        if kept.count > limit {
            return [FileChange(kind: .rescan, path: "")]
        }

        // Collapse multiple events on the same relative path within a single batch, keeping the latest kind.
        var order: [String] = []
        var latestByPath: [String: FileChange] = [:]
        for change in kept {
            if latestByPath[change.path] == nil {
                order.append(change.path)
            }
            latestByPath[change.path] = change
        }

        return order.compactMap { latestByPath[$0] }
    }

    private static func normalizeSeparators(_ path: String) -> String {
        var value = path.replacingOccurrences(of: "\\", with: "/")
        while value.hasPrefix("./") {
            value.removeFirst(2)
        }
        return value
    }
}

private extension String {
    func trimmingLeadingSlashes() -> String {
        var copy = self
        while copy.hasPrefix("/") {
            copy.removeFirst()
        }
        return copy
    }

    func trimmingTrailingSlashes() -> String {
        guard self != "/" else { return self }
        var copy = self
        while copy.count > 1 && copy.hasSuffix("/") {
            copy.removeLast()
        }
        return copy
    }
}
