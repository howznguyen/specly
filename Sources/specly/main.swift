// specly: the command line (run, mock, check, health, import, mcp). Runs on macOS and Linux.
import Foundation
import SpeclyCore

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "run":
    let subArgs = Array(arguments.dropFirst())
    final class ExitCodeBox: @unchecked Sendable {
        var code: Int32 = 0
    }
    let exitBox = ExitCodeBox()
    let group = DispatchGroup()
    group.enter()
    Task.detached {
        exitBox.code = await RunCommand.run(arguments: subArgs)
        group.leave()
    }
    group.wait()
    exit(exitBox.code)

case "mcp":
    let subArgs = Array(arguments.dropFirst())
    let group = DispatchGroup()
    group.enter()
    Task.detached {
        await MCPCommand.run(arguments: subArgs)
        group.leave()
    }
    group.wait()

case "dev-auth-server":
    // Hidden: a local server for live auth checks (see DevAuthServer.swift).
    do {
        try DevAuthServer.run(arguments: Array(arguments.dropFirst()))
    } catch {
        FileHandle.standardError.write(Data("dev-auth-server: \(error)\n".utf8))
        exit(1)
    }

default:
    print("specly (collection format \(CollectionFormat.current))")
    print("Subcommands: run, mcp")
}
