import Foundation

/// Locates files in the repo-root `fixtures/` folder.
///
/// Fixtures are language-neutral (YAML/JSON): the Swift tests only run them, and any other core
/// implementation must pass the same set. Add a fixture for every new behaviour.
public enum Fixtures {
    public static let root: URL = {
        var url = URL(fileURLWithPath: #filePath)
        while url.path != "/" {
            url.deleteLastPathComponent()
            let candidate = url.appendingPathComponent("fixtures", isDirectory: true)
            if FileManager.default.fileExists(atPath: candidate.appendingPathComponent("README.md").path) {
                return candidate
            }
        }
        fatalError("fixtures/ not found above \(#filePath)")
    }()

    public static func url(_ relativePath: String) -> URL {
        root.appendingPathComponent(relativePath)
    }

    public static func data(_ relativePath: String) throws -> Data {
        try Data(contentsOf: url(relativePath))
    }

    /// All files under a fixtures subfolder with the given extension, sorted for stable test order.
    public static func files(in folder: String, ext: String) throws -> [URL] {
        let dir = url(folder)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        return names.filter { $0.hasSuffix(".\(ext)") }.sorted().map { dir.appendingPathComponent($0) }
    }
}
