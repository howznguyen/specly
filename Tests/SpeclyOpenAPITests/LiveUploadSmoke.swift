#if canImport(CryptoKit)
import CryptoKit
import Foundation
import SpeclyCore
import SpeclyOpenAPI
import Testing

/// Opt-in live check against our own dev auth server (`specly dev-auth-server --port <p>`), loopback hosts only:
/// `SPECLY_LIVE_UPLOAD=http://127.0.0.1:<p> swift test --filter liveUpload`.
/// Builds the upload templates from the served spec, fills them with files made in a temp dir (deleted after),
/// checks them, POSTs them to `/api/upload` and compares the server's echo (names, sizes, sha256).
@Test(.enabled(if: ProcessInfo.processInfo.environment["SPECLY_LIVE_UPLOAD"] != nil))
func liveUpload() async throws {
    let base = try #require(URL(string: ProcessInfo.processInfo.environment["SPECLY_LIVE_UPLOAD"] ?? ""))
    // This check sends POST requests: only ever to our own dev server on this machine.
    let host = (base.host ?? "").lowercased()
    try #require(["localhost", "127.0.0.1", "::1", "[::1]"].contains(host), "SPECLY_LIVE_UPLOAD must be a loopback URL (localhost, 127.0.0.1 or ::1), got \(base.absoluteString)")
    let found = await SpecDiscovery(fetcher: URLSessionFetcher()).fetchSpec(base.appendingPathComponent("openapi.json"))
    let parsed = try #require(found.spec)
    let templates = UploadAdvisor(parsed).templates(method: .post, path: "/api/upload")
    print("[live upload] templates: " + templates.map { "\($0.mediaType)=\($0.kind.rawValue) parts \($0.parts.map { "\($0.name):\($0.kind.rawValue)" })" }.joined(separator: "; "))
    let multipart = try #require(templates.first { $0.kind == .multipart })
    let fileBody = try #require(templates.first { $0.kind == .file })

    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("specly-live-upload-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) + Data((0..<4096).map { UInt8($0 % 251) })
    let blob = Data((0..<(3 * 1024 * 1024)).map { UInt8(($0 * 31) % 256) })
    try png.write(to: dir.appendingPathComponent("pixel.png"))
    try blob.write(to: dir.appendingPathComponent("blob.bin"))

    // 1. The prefill: a required file slot, not ready yet.
    guard case .multipart(var parts) = multipart.body() else { Issue.record("multipart template gave another body"); return }
    let before = UploadChecker.check(.multipart(parts), against: multipart)
    print("[live upload] prefill findings: \(before.map(\.message))")
    #expect(before.map(\.code) == [.missingFile])

    // 2. Filled: no findings, and the server sees what we sent.
    for index in parts.indices {
        switch parts[index].content {
        case .file: parts[index].content = .file(path: "pixel.png", filename: nil)
        case .text: parts[index].content = .text("live check")
        }
        parts[index].enabled = true
    }
    let filled = Body.multipart(parts)
    #expect(UploadChecker.check(filled, against: multipart).isEmpty)
    let echo = try await send(filled, to: base.appendingPathComponent("api/upload"), root: dir)
    print("[live upload] multipart echo: \(echo.jsonText())")
    let echoed = echo["parts"]?.arrayValue ?? []
    #expect(echoed.compactMap { $0["name"]?.stringValue } == parts.map(\.name))
    let filePart = echoed.first { $0["name"]?.stringValue == "file" }
    #expect(filePart?["filename"]?.stringValue == "pixel.png")
    #expect(filePart?["contentType"]?.stringValue == "image/png")
    #expect(filePart?["size"]?.intValue == png.count)
    #expect(filePart?["sha256"]?.stringValue == hex(png))
    #expect(echo["via"]?.stringValue == "apiKey")

    // 3. The octet-stream alternative: a 3 MiB file as the whole body.
    let whole = Body.file(path: "blob.bin", contentType: nil)
    #expect(UploadChecker.check(whole, against: fileBody).isEmpty)
    let wholeEcho = try await send(whole, to: base.appendingPathComponent("api/upload"), root: dir)
    print("[live upload] file echo: \(wholeEcho.jsonText())")
    #expect(wholeEcho["size"]?.intValue == blob.count)
    #expect(wholeEcho["sha256"]?.stringValue == hex(blob))

    // 4. A wrong body is caught before sending.
    let wrong = Body.multipart([MultipartPart(name: "file", content: .text("not a file")), MultipartPart(name: "title", content: .file(path: "pixel.png", filename: nil))])
    let findings = UploadChecker.check(wrong, against: multipart)
    print("[live upload] wrong body findings: \(findings.map(\.message))")
    #expect(findings.map(\.code) == [.textInFilePart, .fileInTextPart])
}

/// A small multipart writer for this check only (the app sends through SpeclyHTTP). Authenticates with the dev API key.
private func send(_ body: Body, to url: URL, root: URL) async throws -> JSONNode {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("specly-dev-key", forHTTPHeaderField: "X-API-Key")
    switch body {
    case .multipart(let parts):
        let boundary = "specly-live-\(UUID().uuidString)"
        var data = Data()
        for part in parts where part.enabled {
            data += Data("--\(boundary)\r\n".utf8)
            switch part.content {
            case .text(let value):
                data += Data("Content-Disposition: form-data; name=\"\(part.name)\"\r\n\r\n\(value)\r\n".utf8)
            case .file(let path, let filename):
                let type = part.contentType ?? (path.lowercased().hasSuffix(".png") ? "image/png" : "application/octet-stream")
                data += Data("Content-Disposition: form-data; name=\"\(part.name)\"; filename=\"\(filename ?? path)\"\r\nContent-Type: \(type)\r\n\r\n".utf8)
                data += try Data(contentsOf: root.appendingPathComponent(path))
                data += Data("\r\n".utf8)
            }
        }
        data += Data("--\(boundary)--\r\n".utf8)
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
    case .file(let path, let contentType):
        request.setValue(contentType ?? "application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.httpBody = try Data(contentsOf: root.appendingPathComponent(path))
    default:
        throw URLError(.unsupportedURL)
    }
    let (data, response) = try await URLSession.shared.data(for: request)
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
    return try JSONNode.parseJSON(data)
}

private func hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
#endif
