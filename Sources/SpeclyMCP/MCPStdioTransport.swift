import Foundation
import SpeclyCore

/// Newline-delimited JSON-RPC 2.0 stdio runner for `SpeclyMCPServer`.
///
/// Protocol messages are written exclusively to `output` (`stdout` by default). Diagnostic logs
/// go only to `errorOutput` (`stderr`) so the JSON-RPC stream is never corrupted.
public struct MCPStdioTransport: Sendable {
    public let server: SpeclyMCPServer

    public init(server: SpeclyMCPServer) {
        self.server = server
    }

    /// Processes a single raw JSON-RPC payload and returns the compact JSON response bytes (without trailing newline),
    /// or `nil` for notifications.
    public func handleMessage(_ data: Data) async -> Data? {
        let decoder = JSONDecoder()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]

        let request: MCPRequest
        do {
            request = try decoder.decode(MCPRequest.self, from: data)
        } catch {
            let errResp = MCPResponse(
                id: nil,
                error: MCPErrorObject(code: MCPErrorObject.parseError, message: "Invalid JSON-RPC message: \(error.localizedDescription)")
            )
            return try? encoder.encode(errResp)
        }

        guard let response = await server.handle(request) else {
            return nil
        }
        return try? encoder.encode(response)
    }

    /// Runs the blocking stdio read/dispatch loop until stdin reaches EOF.
    public func runStdio(
        input: FileHandle = .standardInput,
        output: FileHandle = .standardOutput,
        errorOutput: FileHandle = .standardError
    ) async {
        // Read raw bytes from stdin line-by-line (newline-delimited JSON-RPC 2.0 per MCP stdio spec).
        var buffer = Data()
        let newline = UInt8(ascii: "\n")

        while true {
            let chunk: Data
            do {
                guard let read = try input.read(upToCount: 65536), !read.isEmpty else {
                    break
                }
                chunk = read
            } catch {
                let msg = "specly-mcp: stdin read error: \(error.localizedDescription)\n"
                try? errorOutput.write(contentsOf: Data(msg.utf8))
                break
            }
            buffer.append(chunk)

            while let nlIndex = buffer.firstIndex(of: newline) {
                var lineData = Data(buffer[..<nlIndex])
                buffer.removeSubrange(...nlIndex)
                if lineData.last == UInt8(ascii: "\r") {
                    lineData.removeLast()
                }
                // Skip empty lines
                if lineData.allSatisfy({ $0 == UInt8(ascii: " ") || $0 == UInt8(ascii: "\t") }) {
                    continue
                }
                if let responseBytes = await handleMessage(lineData) {
                    var framed = responseBytes
                    framed.append(newline)
                    do {
                        try output.write(contentsOf: framed)
                    } catch {
                        let msg = "specly-mcp: stdout write error: \(error.localizedDescription)\n"
                        try? errorOutput.write(contentsOf: Data(msg.utf8))
                        return
                    }
                }
            }
        }
    }
}
