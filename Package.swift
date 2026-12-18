// swift-tools-version: 6.0
import Foundation
import PackageDescription

// LLDB is provided by the active Apple developer tools, never downloaded.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let environment = ProcessInfo.processInfo.environment
// xcrun sets SDKROOT even when xcode-select chose the tools implicitly.
let selected = environment["DEVELOPER_DIR"] ?? environment["SDKROOT"] ?? ""
let clt = "/Library/Developer/CommandLineTools"
let standalone = clt + "/Library/PrivateFrameworks"
let app = selected.components(separatedBy: "/Contents/Developer").first ?? ""
let xcode = (app.hasSuffix(".app") ? app : "/Applications/Xcode.app") + "/Contents/SharedFrameworks"
let useStandalone = selected == clt || selected.hasPrefix(clt + "/")
    || !FileManager.default.fileExists(atPath: xcode + "/LLDB.framework")
let frameworks = useStandalone ? [standalone, xcode] : [xcode, standalone]

// Command Line Tools 27.2 can omit this subdirectory on incremental test builds.
let testingPlugins: [SwiftSetting] = useStandalone
    ? [.unsafeFlags(["-plugin-path", clt + "/usr/lib/swift/host/plugins/testing"])] : []

let package = Package(
    name: "Inkfall",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "InkfallCore", path: "shared"),
        // Executable dependencies build alongside their callers. Each helper
        // runs in its own process and only the capture helper links LLDB.
        .executableTarget(name: "InkfallWatchdog", path: "watchdog"),
        .executableTarget(
            name: "InkfallCapture", dependencies: ["InkfallWatchdog"], path: "capture",
            exclude: ["LLDB.h", "module.modulemap"],
            swiftSettings: [
                .interoperabilityMode(.Cxx),
                .unsafeFlags(["-I", root.appendingPathComponent("capture").path,
                              "-I", root.appendingPathComponent("vendor/lldb/include").path,
                              "-F", frameworks[0]])
            ],
            linkerSettings: [
                .linkedFramework("LLDB"),
                .unsafeFlags(["-F", frameworks[0]] + frameworks.flatMap { ["-Xlinker", "-rpath", "-Xlinker", $0] })
            ]
        ),
        .executableTarget(name: "SaySpeaker", dependencies: ["InkfallCore"], path: "adapters/say"),
        .executableTarget(name: "ElevenLabsSpeaker", dependencies: ["InkfallCore"], path: "adapters/elevenlabs"),
        .executableTarget(name: "inkfall", dependencies: [
            "InkfallCore", "InkfallCapture", "SaySpeaker", "ElevenLabsSpeaker"
        ], path: "cmd/inkfall"),
        .executableTarget(name: "InkfallMenu", dependencies: ["InkfallCore", "inkfall"],
                          path: "menu", exclude: ["Info.plist"]),
        .testTarget(name: "InkfallCoreTests", dependencies: ["InkfallCore"], path: "tests/PackageTests",
                    swiftSettings: testingPlugins)
    ],
    swiftLanguageModes: [.v5],
    cxxLanguageStandard: .cxx17
)
