import Foundation
import Testing
@testable import SpeclyCore

@Test
func ignoresGitSpeclyHiddenAndTempPaths() {
    let ignored = [
        "",
        ".git",
        ".git/HEAD",
        ".git/objects/ab/123456",
        "nested/.git/config",
        ".specly",
        ".specly/import-source.json",
        ".DS_Store",
        "users/.DS_Store",
        ".gitignore",
        ".hidden.yaml",
        "users/.cache/get-user.yaml",
        "users/.#get-user.yaml",
        "users/get-user.yaml.swp",
        "users/get-user.yaml.swo",
        "users/get-user.yaml~",
        "users/get-user.yaml.tmp",
        "users/get-user.yaml.TEMP",
        "users/get-user.yaml.bak",
        "users/get-user.yaml.part",
        "users/#get-user.yaml#",
        "users/4913",
    ]

    for path in ignored {
        #expect(FileWatcherFilter.shouldIgnore(relativePath: path), "Expected to ignore '\(path)'")
    }
}

@Test
func keepsValidCollectionPaths() {
    let kept = [
        "collection.yaml",
        "users/get-user.yaml",
        "users/admin/folder.yaml",
        "environments/local.yaml",
        "environments/prod.yml",
        "files/avatar.png",
        "orders/create-order.yml",
    ]

    for path in kept {
        #expect(!FileWatcherFilter.shouldIgnore(relativePath: path), "Expected to keep '\(path)'")
    }
}

@Test
func computesRelativePathWithBoundarySafety() {
    #expect(FileWatcherFilter.relativePath(of: "/tmp/api/users/get.yaml", under: "/tmp/api") == "users/get.yaml")
    #expect(FileWatcherFilter.relativePath(of: "/tmp/api/collection.yaml", under: "/tmp/api/") == "collection.yaml")
    #expect(FileWatcherFilter.relativePath(of: "/tmp/api", under: "/tmp/api/") == "")
    #expect(FileWatcherFilter.relativePath(of: "/tmp/api-other/get.yaml", under: "/tmp/api") == nil)
    #expect(FileWatcherFilter.relativePath(of: "/other/path.yaml", under: "/tmp/api") == nil)
}

@Test
func normalizeFiltersIgnoredAndDeduplicatesBatch() {
    let raw: [FileChange] = [
        FileChange(kind: .modified, path: ".git/index"),
        FileChange(kind: .created, path: "users/get.yaml.swp"),
        FileChange(kind: .created, path: "users/get.yaml"),
        FileChange(kind: .modified, path: ".DS_Store"),
        FileChange(kind: .modified, path: "users/get.yaml"),
        FileChange(kind: .modified, path: ".specly/import-source.json"),
        FileChange(kind: .removed, path: "orders/delete.yaml"),
    ]

    let normalized = FileWatcherFilter.normalize(raw)
    #expect(normalized == [
        FileChange(kind: .modified, path: "users/get.yaml"),
        FileChange(kind: .removed, path: "orders/delete.yaml"),
    ])
}

@Test
func normalizeIgnoresLargeBurstOfOnlyIgnoredEvents() {
    let gitBurst = (0..<50).map { index in
        FileChange(kind: .modified, path: ".git/objects/pack/file-\(index)")
    }

    let normalized = FileWatcherFilter.normalize(gitBurst)
    #expect(normalized.isEmpty)
}

@Test
func normalizeCoalescesLargeValidBurstIntoRescan() {
    let burst = (0...FileWatcherFilter.defaultBurstThreshold).map { index in
        FileChange(kind: .modified, path: "requests/req-\(index).yaml")
    }

    let normalized = FileWatcherFilter.normalize(burst)
    #expect(normalized == [FileChange(kind: .rescan, path: "")])
}

@Test
func normalizeRespectsThresholdAndForceRescan() {
    let smallBatch = [
        FileChange(kind: .modified, path: "a.yaml"),
        FileChange(kind: .modified, path: "b.yaml"),
        FileChange(kind: .modified, path: "c.yaml"),
    ]

    #expect(FileWatcherFilter.normalize(smallBatch, burstThreshold: 3).count == 3)
    #expect(FileWatcherFilter.normalize(smallBatch, burstThreshold: 2) == [FileChange(kind: .rescan, path: "")])
    #expect(FileWatcherFilter.normalize([], forceRescan: true) == [FileChange(kind: .rescan, path: "")])
    #expect(FileWatcherFilter.normalize([
        FileChange(kind: .modified, path: "a.yaml"),
        FileChange(kind: .rescan, path: ""),
    ]) == [FileChange(kind: .rescan, path: "")])
}
