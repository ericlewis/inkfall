// swift-tools-version: 6.4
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
let xcode =
    (app.hasSuffix(".app") ? app : "/Applications/Xcode.app")
    + "/Contents/SharedFrameworks"
let useStandalone =
    selected == clt || selected.hasPrefix(clt + "/")
    || !FileManager.default.fileExists(atPath: xcode + "/LLDB.framework")
let frameworks = useStandalone ? [standalone, xcode] : [xcode, standalone]

// Command Line Tools 27.2 can omit this subdirectory on incremental test builds.
let testingPlugins: [SwiftSetting] =
    useStandalone
    ? [
        .unsafeFlags([
            "-plugin-path", clt + "/usr/lib/swift/host/plugins/testing",
        ])
    ] : []

let lldbSwiftSettings: [SwiftSetting] = [
    .interoperabilityMode(.Cxx),
    .unsafeFlags([
        "-I", root.appendingPathComponent("Sources/InkfallCaptureLLDB").path,
        "-I", root.appendingPathComponent("vendor/lldb/include").path,
        "-F", frameworks[0],
    ]),
]

// Xcode can build both architectures for SwiftPM dependencies of an arm64
// app. LLDBPublic links the framework only in the slice that imports it.
let lldbLinkerSettings: [LinkerSetting] = [
    .unsafeFlags(
        ["-F", frameworks[0]]
            + frameworks.flatMap {
                ["-Xlinker", "-rpath", "-Xlinker", $0]
            }
    )
]

// The standalone tools ship the SwiftUI SDK without the State macro plug-in.
// Keep CLI builds and non-UI tests available when Xcode isn't selected.
let menuTargets: [Target] =
    useStandalone
    ? []
    : [
        .target(name: "InkfallMenuKit", dependencies: ["InkfallCore", "inkfall"], path: "Sources/InkfallMenu"),
        .executableTarget(
            name: "InkfallMenu",
            dependencies: ["InkfallMenuKit"],
            path: "Sources/InkfallApp"
        ),
        .testTarget(
            name: "InkfallMenuTests",
            dependencies: [
                "InkfallMenuKit", "InkfallCore", "TestSupport", "TestHelper",
            ],
            swiftSettings: testingPlugins
        ),
    ]

let package = Package(
    name: "Inkfall",
    platforms: [.macOS(.v26)],
    products: useStandalone
        ? []
        : [
            .library(name: "InkfallMenuKit", targets: ["InkfallMenuKit"])
        ],
    targets: [
        .plugin(
            name: "Format",
            capability: .command(
                intent: .custom(verb: "format", description: "Format Inkfall’s Swift sources"),
                permissions: [
                    .writeToPackageDirectory(
                        reason: "Format the manifest, plug-ins, sources, adapters and tests in place.")
                ]
            )
        ),
        .target(name: "InkfallCore"),
        .target(
            name: "VocaStream",
            path: "adapters/voca",
            exclude: [
                "README.md", "SHA256SUMS", "Voca.cpp", "Voca.h",
                "VocaSpeaker.swift", "frontend.js", "setup.sh", "test.sh",
            ],
            sources: ["VocaStream.swift"]
        ),
        .target(name: "InkfallCaptureCore"),
        .executableTarget(name: "InkfallWatchdog"),
        .target(
            name: "InkfallCaptureLLDB",
            dependencies: ["InkfallCaptureCore", "InkfallWatchdog"],
            exclude: ["LLDB.h", "module.modulemap"],
            swiftSettings: lldbSwiftSettings,
            linkerSettings: lldbLinkerSettings
        ),
        .executableTarget(
            name: "InkfallCapture",
            dependencies: ["InkfallCaptureCore", "InkfallCaptureLLDB", "InkfallWatchdog"],
            swiftSettings: lldbSwiftSettings
        ),
        .executableTarget(
            name: "SaySpeaker",
            dependencies: ["InkfallCore"],
            path: "adapters/say"
        ),
        .executableTarget(
            name: "ElevenLabsSpeaker",
            dependencies: ["InkfallCore"],
            path: "adapters/elevenlabs"
        ),
        .target(
            name: "InkfallCLI",
            dependencies: ["InkfallCore"]
        ),
        // Build capture separately in the launchers and Xcode schemes.
        // A target dependency here also links LLDB into the CLI and menu.
        .executableTarget(
            name: "inkfall",
            dependencies: ["InkfallCLI", "InkfallCore", "SaySpeaker", "ElevenLabsSpeaker"]
        ),
        // Test support and fixture executables (not distributed).
        .target(
            name: "TestSupport",
            path: "Tests/Fixtures/TestSupport"
        ),
        .executableTarget(
            name: "TestHelper",
            dependencies: ["InkfallCore"],
            path: "Tests/Fixtures/TestHelper"
        ),
        .executableTarget(
            name: "MockVoiceService",
            dependencies: ["InkfallCLI", "InkfallCore"],
            path: "Tests/Fixtures/MockVoiceService"
        ),
        .target(
            name: "DebuggerFixtureMeter",
            path: "Tests/Fixtures/DebuggerFixtureMeter"
        ),
        .executableTarget(
            name: "DebuggerFixture",
            dependencies: ["DebuggerFixtureMeter"],
            path: "Tests/Fixtures/DebuggerFixture"
        ),
        .executableTarget(
            name: "InkfallDebuggerTests",
            dependencies: [
                "InkfallCaptureCore", "InkfallCaptureLLDB", "InkfallWatchdog",
                "DebuggerFixture",
            ],
            path: "Tests/Fixtures/DebuggerRunner",
            swiftSettings: lldbSwiftSettings
        ),
        // Swift Testing suites.
        .testTarget(
            name: "InkfallCoreTests",
            dependencies: ["InkfallCore"],
            swiftSettings: testingPlugins
        ),
        .testTarget(
            name: "InkfallCaptureTests",
            dependencies: [
                "InkfallCaptureCore", "InkfallWatchdog", "InkfallCapture",
                "TestSupport", "TestHelper",
            ],
            swiftSettings: testingPlugins
        ),
        .testTarget(
            name: "InkfallSpeakerTests",
            dependencies: [
                "SaySpeaker", "ElevenLabsSpeaker", "VocaStream", "inkfall",
                "TestSupport", "TestHelper",
            ],
            swiftSettings: testingPlugins
        ),
        .testTarget(
            name: "InkfallCLITests",
            dependencies: [
                "InkfallCLI", "InkfallCore", "inkfall", "MockVoiceService",
                "TestSupport", "TestHelper",
            ],
            swiftSettings: testingPlugins
        ),
    ] + menuTargets,
    swiftLanguageModes: [.v6],
    cxxLanguageStandard: .cxx20
)
