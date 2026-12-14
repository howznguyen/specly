// specly: the command line (run, mock, check, health, import, mcp). Runs on macOS and Linux.
import Foundation
import SpeclyCore

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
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
    print("Subcommands: mcp")
}
