import Foundation
import InkfallCore
import Testing

struct AdapterTests {
    @Test func availabilityUsesTheDiscoveredCatalog() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let directory = root.appendingPathComponent("local", isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }

        let manifest = directory.appendingPathComponent("adapter.json")
        let json = #"{"version":1,"id":"local","name":"Example"}"#
        try Data(json.utf8).write(to: manifest)
        let helper = directory.appendingPathComponent("speak")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: helper)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

        let bin = root.appendingPathComponent("unrelated-helpers")
        let original = try #require(AdapterCatalog.discover(in: root).first)
        #expect(original.available(in: bin))

        // Whitespace changes the revision even though the parsed manifest is identical.
        try Data((json + "\n").utf8).write(to: manifest)
        #expect(!original.available(in: bin))
        let updated = try #require(AdapterCatalog.discover(in: root).first)
        #expect(updated.available(in: bin))
        try files.removeItem(at: helper)
        #expect(!updated.available(in: bin))
    }

    @Test func validateManifestAndDetectReplacement() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = root.appendingPathComponent("sample")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let manifest = dir.appendingPathComponent("adapter.json")
        let binary = dir.appendingPathComponent("speak")
        let minimal = #"{"version":1,"id":"sample","name":"Example"}"#
        func detected(_ text: String) throws -> [SpeechEngine] {
            try Data(text.utf8).write(to: manifest)
            return AdapterCatalog.discover(in: root)
        }

        let missing = try detected(minimal)
        #expect(missing.isEmpty)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: binary)
        #expect(AdapterCatalog.discover(in: root).isEmpty)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let engine = try #require(AdapterCatalog.discover(in: root).first)
        #expect(engine.id == "sample" && engine.select()?.arguments == [])
        #expect(engine.select(voice: nil)?.arguments == [])
        #expect(engine.select(voice: "")?.arguments == [])
        #expect(engine.select(dryRun: true) == nil && engine.select(voice: "x") == nil)
        #expect(engine.select(settings: ["unknown": "yes"]) == nil)
        #expect(SpeechEngine.builtIns.allSatisfy { $0.revision == nil })
        #expect(engine.revision?.count == 64 && AdapterCatalog.installed("sample", in: root) == engine)

        // The exact manifest bytes count even when both parse identically.
        let reformatted = try #require(try detected(minimal + "\n").first)
        #expect(reformatted.manifest == engine.manifest && reformatted.revision != engine.revision)
        let restored = try detected(minimal)
        #expect(restored == [engine])

        // Move the whole directory to keep the helper's inode and timestamps intact.
        let alternate = root.appendingPathComponent(".alternate")
        let moved = alternate.appendingPathComponent("sample")
        try fm.createDirectory(at: alternate, withIntermediateDirectories: false)
        try fm.moveItem(at: dir, to: moved)
        let elsewhere = try #require(AdapterCatalog.installed("sample", in: alternate))
        #expect(elsewhere.revision != engine.revision)
        try fm.moveItem(at: moved, to: dir)
        #expect(AdapterCatalog.installed("sample", in: root) == engine)

        // The entry point can change without any change to its name or manifest.
        let replacement = Data("#!/bin/sh\nexit 1\n".utf8)
        try replacement.write(to: binary, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let replaced = try #require(AdapterCatalog.installed("sample", in: root))
        #expect(replaced != engine && replaced.manifest == engine.manifest)
        let file = try FileHandle(forWritingTo: binary)
        try file.write(contentsOf: Data("#!/bin/sh\nexit 2\n".utf8))
        try file.close()
        let edited = try #require(AdapterCatalog.installed("sample", in: root))
        #expect(edited.revision != replaced.revision)

        let broken = [
            #"{"version":1,"id":"sample","name":"X","command":"other"}"#,
            #"{"version":1,"id":"sample","name":"X","revision":"forged"}"#,
            "invalid", String(repeating: " ", count: 140_000) + minimal,
            minimal.replacingOccurrences(of: ":1", with: ":2"),
            minimal.replacingOccurrences(of: "sample", with: "another"),
            minimal.replacingOccurrences(of: "Example", with: "bad\\nline"),
            #"{"version":1,"id":"sample","name":"X","features":["invalid"]}"#,
            #"{"version":1,"id":"sample","name":"X","speed":{"min":2,"max":1}}"#,
            #"{"version":1,"id":"sample","name":"X","options":[{"id":"x","name":"X","choices":[]}]}"#,
            #"{"version":1,"id":"sample","name":"X","voices":[{"id":"--flag","name":"X"}]}"#,
            #"{"version":1,"id":"sample","name":"X","models":[{"id":"a","name":"X"},{"id":"a","name":"Y"}]}"#,
        ]
        for input in broken {
            let result = try detected(input)
            #expect(result.isEmpty)
        }
        for id in ["none", "elevenlabs", "say", "voca"] {
            let reserved = root.appendingPathComponent(id)
            try fm.createDirectory(at: reserved, withIntermediateDirectories: false)
            try fm.copyItem(at: binary, to: reserved.appendingPathComponent("speak"))
            let json = minimal.replacingOccurrences(of: "sample", with: id)
            try Data(json.utf8).write(to: reserved.appendingPathComponent("adapter.json"))
            #expect(AdapterCatalog.installed(id, in: root) == nil)
        }
        #expect(AdapterCatalog.installed("../sample", in: root) == nil)
        let other = root.appendingPathComponent(".hidden")
        try fm.moveItem(at: binary, to: other)
        try fm.createSymbolicLink(at: binary, withDestinationURL: other)
        let link = try detected(minimal)
        #expect(link.isEmpty)
        try fm.removeItem(at: binary)
        try fm.moveItem(at: other, to: binary)
        try fm.moveItem(at: manifest, to: other)
        try fm.createSymbolicLink(at: manifest, withDestinationURL: other)
        #expect(AdapterCatalog.discover(in: root).isEmpty)
    }
}
