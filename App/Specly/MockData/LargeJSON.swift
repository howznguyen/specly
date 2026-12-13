import Foundation

/// Builds a large pretty-printed JSON response for the performance check (default 5 MB).
enum LargeJSON {
    /// A large body plus annotations on a few rows deep in the file, so inline highlights are
    /// exercised far from the top.
    struct Result: Sendable {
        let text: String
        let annotations: [LineAnnotation]
        let userCount: Int
    }

    static func make(targetBytes: Int = 5 * 1024 * 1024) -> Result {
        var out = String()
        out.reserveCapacity(targetBytes + 4096)
        out += "{\n  \"data\": [\n"
        // Each user object spans 13 lines; the first starts on line 2.
        var objectStart = 2
        var annotations: [LineAnnotation] = []
        var index = 0
        let roles = ["admin", "member", "member", "member", "viewer"]
        let cities = ["Hà Nội", "Đà Nẵng", "Sài Gòn", "Huế", "Cần Thơ"]
        while out.utf8.count < targetBytes {
            let drifting = index % 997 == 41
            if index > 0 { out += ",\n" }
            out += "    {\n"
            if drifting {
                out += "      \"id\": \"\(index + 1)\",\n"
                annotations.append(LineAnnotation(line: objectStart + 1, kind: .mismatch, note: "spec: integer"))
            } else {
                out += "      \"id\": \(index + 1),\n"
            }
            out += "      \"email\": \"user\(index + 1)@acme.dev\",\n"
            out += "      \"name\": \"User \(index + 1)\",\n"
            out += "      \"avatar\": \"https://cdn.acme.dev/u/\(index + 1).png\",\n"
            out += "      \"role\": \"\(roles[index % roles.count])\",\n"
            out += "      \"active\": \(index % 7 != 0),\n"
            out += "      \"score\": \(Double(index % 1000) / 10),\n"
            out += "      \"manager\": null,\n"
            out += "      \"address\": { \"city\": \"\(cities[index % cities.count])\", \"zip\": \"\(10000 + index % 9000)\" },\n"
            out += "      \"tags\": [\"beta\", \"team-\(index % 40)\", \"wave-\(index % 3)\"],\n"
            out += "      \"createdAt\": \"2026-\(String(format: "%02d", index % 12 + 1))-\(String(format: "%02d", index % 28 + 1))T08:14:00Z\"\n"
            out += "    }"
            objectStart += 13
            index += 1
        }
        out += "\n  ],\n  \"page\": { \"cursor\": \"eyJvZmZzZXQiOjE1MDAwfQ\", \"limit\": \(index) }\n}\n"
        return Result(text: out, annotations: annotations, userCount: index)
    }
}
