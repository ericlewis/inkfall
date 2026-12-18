import Foundation
import PackagePlugin

@main
struct Format: CommandPlugin {
    func performCommand(context: PluginContext, arguments: [String]) async throws {
        guard arguments.isEmpty else {
            Diagnostics.error("Usage: swift package format")
            return
        }
        let formatter = Process()
        formatter.executableURL = try context.tool(named: "swift-format").url
        formatter.currentDirectoryURL = context.package.directoryURL
        formatter.arguments = [
            "format", "--in-place", "--parallel", "--recursive", "--configuration", ".swift-format",
            "Package.swift", "Plugins", "Sources", "Tests", "adapters",
        ]
        try formatter.run()
        formatter.waitUntilExit()
        if formatter.terminationStatus != 0 {
            Diagnostics.error("swift-format failed with exit code \(formatter.terminationStatus)")
        }
    }
}
