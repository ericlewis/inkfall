// Offline discovery and helper startup checks. No target or running Skydive required.
import Foundation
import TestSupport
import Testing

@testable import InkfallCaptureCore

private func rejects(
    _ message: String = "", sourceLocation: SourceLocation = #_sourceLocation, _ check: () throws -> Void
) {
    do {
        try check()
        Issue.record("Expected discovery rejection: \(message)", sourceLocation: sourceLocation)
    } catch let error as DiscoveryError {
        #expect(
            message.isEmpty || error.localizedDescription.contains(message),
            "Expected \(message), got \(error.localizedDescription)",
            sourceLocation: sourceLocation)
    } catch {
        Issue.record("Unexpected failure: \(error)", sourceLocation: sourceLocation)
    }
}

// Construct the actual Mach-O segment and a matching dyld_info report. Only
// metadata and instructions are synthetic. Use the same parser as real images.
private struct Fixture {
    static let uuid = "12345678-9abc-def0-1234-56789abcdef0"
    private let base: Int
    private let start: Int
    private let method: String
    private var ends: [Int: Int] = [:]
    var data = Data(count: 4096)

    init(base: Int, start: Int, method: String) {
        self.base = base
        self.start = start
        self.method = method
        put(0, [0xfeed_facf, 0x0100_000c])
        put(16, [1, 72])
        put(32, [0x19, 72, 0x4554_5f5f, 0x5458])  // LC_SEGMENT_64, __TEXT
        put(56, [UInt32(truncatingIfNeeded: base), UInt32(base >> 32)])
        put(80, [4096])
    }

    mutating func put(_ offset: Int, _ words: [UInt32]) {
        for (index, word) in words.enumerated() {
            let i = offset + index * 4
            withUnsafeBytes(of: word.littleEndian) { data.replaceSubrange(i..<i + 4, with: $0) }
        }
    }

    mutating func function(_ offset: Int, _ words: [UInt32]) {
        put(offset, words)
        ends[offset] = offset + words.count * 4
    }

    func image(uuid: String = Self.uuid) throws -> DiscoveryImage {
        func address(_ offset: Int) -> String { "0x" + String(base + offset, radix: 16) }
        var lines = ["    -uuid:", "        \(uuid)", "    -function_starts:"]
        for offset in Set(ends.keys).union(ends.values).sorted() {
            lines.append("        \(address(offset))  __TEXT,__text")
        }
        lines += ["    -objc:", "          \(address(start))  -[\(method)]"]
        let refs = ["\"data\"", "_objc_msgSend", "_OBJC_CLASS_$_NSData", "\"dataWithBytes:length:\"", "_objc_retain"]
        for (index, ref) in refs.enumerated() { lines.append("\(address((index + 1) * 8))  \(ref)") }
        return try DiscoveryImage(data: data, report: Data(lines.joined(separator: "\n").utf8))
    }

    static func app(_ offset: Int = 256) -> Self {
        var f = Fixture(
            base: 0x1_0000_0000, start: offset,
            method: "_TtC18SkydiveTransceiver15TransceiverPeer dataChannel:didReceiveMessageWithBuffer:")
        let markers = Data("\0computer.commands\0command_id\0text1\0upsert_tasks\0spoken_summary\0".utf8)
        f.data.replaceSubrange(4096 - markers.count..<4096, with: markers)
        f.function(
            offset,
            [
                0xaa03_03f3, 0xaa13_03e0, 0x9400_0016, 0xaa00_03f3,  // x3 -> x19 -> x0, BL objc_retain
                0xaa13_03e0, 0x9400_0003, 0xd65f_03c0,
            ])
        f.function(
            offset + 32,
            [
                0xaa00_03f5, 0x5400_0040, 0xd280_0000, 0xaa15_03e0,  // save, B.eq, clear and restore
                0x9400_0004, 0xd65f_03c0,
            ])
        f.function(offset + 64, [0x9000_0001, 0xf940_0421, 0x9000_0010, 0xf940_0a10, 0xd61f_0200])
        f.function(offset + 96, [0x9000_0010, 0xf940_1610, 0xd61f_0200])
        return f
    }

    static func kit(_ offset: Int = 128) -> Self {
        var f = Fixture(base: 0, start: offset, method: "LKRTCDataBuffer data")
        f.function(
            offset,
            [
                0xaa00_03e8, 0x9000_0009, 0xf940_0d20,  // save the buffer and load NSData
                0xf940_0508, 0xf940_0109, 0xb400_00a9,
                0xf940_0929, 0xf940_050a, 0x8b0a_0122,  // address + offset
                0x1400_0002, 0xd280_0002, 0xf940_0903,  // empty path and length
                0x9000_0008, 0xf940_1101, 0x1400_0002,
            ])
        f.function(offset + 64, [0x9000_0010, 0xf940_0a10, 0xd61f_0200])
        return f
    }

    static func meter(_ offset: Int = 256) -> Self {
        var f = Fixture(
            base: 0x1_0000_0000, start: offset,
            method: "_TtC7Skydive16BlossomMetalView drawInMTKView:")
        let markers = Data(
            "\0MicrophoneMeter\0SpeechEnvelope\0speechLevel\0speakingThreshold\0idleThreshold\0speaking\0".utf8)
        f.data.replaceSubrange(4096 - markers.count..<4096, with: markers)
        f.function(offset, [0x9400_0008, 0xd65f_03c0])
        f.function(
            offset + 32,
            [
                0xd63f_0320, 0x3876_6b19, 0x7100_033f, 0x5280_0108, 0x5280_0089, 0x9a88_1134,
                0x9e62_0280, 0xd2e8_0b28, 0x9e67_0101, 0x1e61_180d, 0x1e6c_21a0, 0x1a9f_87e1,
                0x3600_00e0, 0xf940_3a68, 0x3868_6b08, 0x3700_0088, 0x3940_2328, 0x7100_051f,
                0x5400_0101, 0xad45_9a70, 0xad44_9e71, 0xad00_1e86, 0xad01_4690,
                0x1e6c_21a0, 0x1a9f_87e8, 0x3836_6b08, 0x4eae_1dc0, 0x4eab_1d61, 0xad45_9a70,
                0xad44_9e71, 0xf940_4676, 0x17ff_fff8,
            ])
        return f
    }
}

@Suite("Capture Discovery and Verification")
struct DiscoveryTests {
    @Test func toolchain() throws {
        let helper = TestProducts.executable("InkfallCapture")
        _ = try discoveryOutput(["/usr/bin/xcrun", "--find", "dyld_info"], checking: "dyld_info availability")
        _ = try discoveryOutput([helper.path, "--help"], checking: "capture helper startup")
        let loadCommands = try discoveryOutput(
            ["/usr/bin/xcrun", "otool", "-l", helper.path],
            checking: "capture helper runtime paths")
        let paths = String(decoding: loadCommands, as: UTF8.self).split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("path ") }
        #expect(
            paths.contains {
                $0.contains("/Contents/SharedFrameworks (offset ")
                    || $0.contains("/Contents/Developer/../SharedFrameworks (offset ")
            },
            "missing Xcode LLDB search path")
        #expect(
            paths.contains {
                $0.hasPrefix("path /Library/Developer/CommandLineTools/Library/PrivateFrameworks (offset ")
            },
            "missing Command Line Tools LLDB search path")
    }

    @Test func meterDiscoveryAndVoiceWindow() throws {
        for offset in [256, 804] {
            let m = try Fixture.meter(offset).image().meterSites()
            #expect(m == MeterSites(update: UInt64(offset + 32 + 19 * 4), store: UInt64(offset + 32 + 25 * 4)))
        }
        for index in [0, 1, 4, 11, 12, 15, 18, 19, 23, 24, 25, 30, 31] {
            var f = Fixture.meter()
            f.put(288 + index * 4, [0xd503_201f])
            rejects { _ = try f.image().meterSites() }
        }
        var ambiguous = Fixture.meter()
        ambiguous.function(256, [0x9400_0008, 0x9400_0007])
        rejects { _ = try ambiguous.image().meterSites() }
        let plain = try Fixture.app().image()
        rejects { _ = try plain.meterSites() }
        _ = try plain.receiveReturn()

        var w = VoiceWindow()
        func feed(_ high: Bool, _ ms: Int) -> UInt64? { w.sample(high, at: UInt64(ms) * 1_000_000) }
        #expect(!w.active && feed(true, 0) == nil)
        w.select(1)
        #expect(feed(true, 1) == nil && !w.active)  // already high
        // Real false trigger on the second ElevenLabs line. It rose 68 ms
        // after a low reading and was still high 198 ms later.
        w.select(2)
        #expect(feed(false, 124) == nil && feed(true, 192) == nil)
        #expect(feed(true, 390) == nil && !w.active && w.observation == nil)
        #expect(feed(false, 490) == nil && feed(false, 950) == nil && feed(true, 1100) == nil)
        w.select(3)
        #expect(feed(false, 1200) == nil && feed(false, 1649) == nil)
        #expect(feed(true, 1650) == nil && w.observation == .ambiguous)
        w.select(4)
        #expect(feed(false, 1700) == nil && feed(false, 2150) == nil && w.observation == .baseline)
        #expect(feed(true, 2300) == nil && feed(true, 2389) == nil)
        #expect(feed(false, 2390) == nil && feed(false, 2840) == nil)
        #expect(feed(true, 2900) == nil && feed(true, 3700) == nil && !w.active)  // stale
        w.select(5)
        #expect(feed(false, 3800) == nil && feed(false, 4350) == nil && feed(true, 4400) == nil)
        w.select(6)
        #expect(feed(true, 4510) == nil && !w.active)  // old onset cannot carry over
        w.select(7)
        #expect(feed(false, 4550) == nil && feed(false, 5000) == nil)
        #expect(feed(true, 5020) == nil && feed(true, 5110) == 7 && !w.active)
        #expect(feed(true, 5200) == nil)
        w.select(8)
        #expect(feed(false, 5210) == nil && feed(false, 5660) == nil && feed(true, 5700) == nil)
        w.select(0)
        #expect(feed(true, 5800) == nil)
    }

    @Test func images() throws {
        for (appOffset, kitOffset) in [(256, 512), (712, 128)] {
            let app = try Fixture.app(appOffset).image()
            let kit = try Fixture.kit(kitOffset).image()
            try app.requireProtocolMarkers()
            let caller = try app.receiveReturn()
            let getter = try kit.getterDispatch()
            #expect(caller - app.base == appOffset + 52 && getter - kit.base == kitOffset + 56)
            #expect(app.uuid == "123456789ABCDEF0123456789ABCDEF0")
        }
        var direct = Fixture.app()
        direct.function(256, [0xaa03_03e0, 0x9400_000f, 0xd65f_03c0])
        let caller = try direct.image().receiveReturn()
        #expect(caller == 0x1_0000_0000 + 264)
        var moved = Fixture.kit()
        moved.put(128 + 28, [0xf940_050b, 0x8b0b_0122])
        moved.put(128 + 44, [0xf940_1503])
        let getter = try moved.image().getterDispatch()
        #expect(getter == 128 + 56)

        for id in [
            "", String(repeating: "-", count: 36), "00000000-0000-0000-0000-000000000000",
            Fixture.uuid + "\n" + Fixture.uuid,
        ] {
            rejects("image UUID") { _ = try Fixture.app().image(uuid: id) }
        }
        var drift = Fixture.app()
        let marker = try #require(drift.data.range(of: Data("text1".utf8)))
        drift.data[marker.lowerBound] = 0
        rejects("missing Skydive event marker: text1") { try drift.image().requireProtocolMarkers() }
        for offset in [0, 4, 32, 36, 40, 80] {
            var app = Fixture.app()
            app.put(offset, [0xffff_ffff])
            rejects { _ = try app.image() }
        }
        rejects { _ = try DiscoveryImage(data: Data(count: 8), report: Data()) }
        for code: [UInt32] in [[0xd65f_03c0], [0x9400_0008, 0x9400_0007]] {
            var app = Fixture.app()
            app.function(288, code)
            let count = code.count == 1 ? 0 : 2
            rejects("receive-path call to data, found \(count)") { _ = try app.image().receiveReturn() }
        }

        let badReceive: [(Int, [UInt32])] = [
            (0, [0xaa02_03f3]), (8, [0x9400_0017]), (20, [0x9400_0003, 0x9400_0002]),
            (32, [0xaa01_03f5]), (36, [0x54ff_ffe0]), (40, [0xd280_0015]), (40, [0xd61f_0200]),
            (44, [0xaa1f_03e0]), (52, [0x17ff_ffff]), (64, [0x9000_001e, 0xf940_07c1]),
            (72, [0x9000_0000, 0xf940_0810]),
        ]
        for (offset, words) in badReceive {
            var app = Fixture.app()
            app.put(256 + offset, words)
            rejects { _ = try app.image().receiveReturn() }
        }
        let badGetter: [(Int, [UInt32])] = [
            (0, [0xaa00_03fe]), (4, [0x9000_0008, 0xf940_0d00]), (12, [0xd63f_0200]),
            (20, [0xb400_00c9]), (20, [0xb400_00bf]), (28, [0xf940_052a]),
            (32, [0x8b0a_0121]), (32, [0x8b1f_03e2]), (36, [0x1400_0001]), (40, [0xd280_0022]),
            (44, [0xf940_0904]), (44, [0xf940_0be3]), (44, [0xf940_0503]),
            (48, [0x9000_0002, 0xf940_1041]), (48, [0x9000_001e, 0xf940_13c1]),
            (52, [0xf940_0501]), (56, [0x9400_0002]), (64, [0x9000_001e, 0xf940_0bd0]),
        ]
        for (offset, words) in badGetter {
            var kit = Fixture.kit()
            kit.put(128 + offset, words)
            rejects { _ = try kit.image().getterDispatch() }
        }
    }

    @Test func verification() throws {
        let files = FileManager.default
        let temp = files.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? files.removeItem(at: temp) }
        let bundle = temp.appendingPathComponent("Test App/Skydive.app")
        let app = bundle.appendingPathComponent("Contents/MacOS/Skydive")
        let kit = bundle.appendingPathComponent("Contents/Frameworks/LiveKitWebRTC.framework")
        let binary = kit.appendingPathComponent("Versions/A/LiveKitWebRTC")
        let link = kit.appendingPathComponent("LiveKitWebRTC")
        for file in [app, binary] {
            try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("fixture".utf8).write(to: file)
        }
        try files.createSymbolicLink(
            atPath: kit.appendingPathComponent("Versions/Current").path, withDestinationPath: "A")
        try files.createSymbolicLink(atPath: link.path, withDestinationPath: "Versions/Current/LiveKitWebRTC")
        let pair = try SkydiveImages(executable: app)
        #expect(pair.framework.path == binary.path)
        let plist = bundle.appendingPathComponent("Contents/Info.plist")
        try Data("invalid!".utf8).write(to: plist)
        rejects("Info.plist") { _ = try pair.bundleInfo() }
        func writeInfo(_ id: String) throws {
            try PropertyListSerialization.data(
                fromPropertyList: ["CFBundleIdentifier": id, "CFBundleVersion": "new"],
                format: .binary, options: 0
            ).write(to: plist)
        }
        try writeInfo("other")
        rejects("unexpected Skydive bundle identity") { _ = try pair.bundleInfo() }
        try writeInfo("com.openai.sky.dive")
        let info = try pair.bundleInfo()
        #expect(info["CFBundleVersion"] as? String == "new")
        rejects("signature") { _ = try CapturePlan.discover(executable: app) }
        rejects("positive") { try pair.verifyRunning(pid: 0) }
        rejects("signature") { try pair.verifyRunning(pid: getpid()) }
        rejects("locate") { _ = try executablePath(pid: -1) }
        let own = try executablePath(pid: getpid())
        #expect(own.path == Bundle.main.executableURL!.resolvingSymlinksInPath().path)
        for (target, id, running) in [
            (bundle.path, "com.openai.sky.dive", false),
            (binary.path, "io.livekit.LiveKitWebRTC", false),
            ("42", "com.openai.sky.dive", true),
        ] {
            let args = SkydiveImages.signatureCommand(target, identifier: id, running: running)
            let requirement =
                "-R=identifier \"\(id)\" and anchor apple generic "
                + "and certificate 1[field.1.2.840.113635.100.6.2.6] exists "
                + "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists "
                + "and certificate leaf[subject.OU] = \"2DC432GLL2\""
            #expect(
                args == [
                    "/usr/bin/codesign", "--verify", "--strict", running ? "--verbose" : "--deep",
                    requirement, target,
                ])
        }

        func mapping(_ file: URL) -> String {
            var info = stat()
            #expect(stat(file.path, &info) == 0)
            return "ftxt\0D0x\(String(info.st_dev, radix: 16))\0i\(info.st_ino)\0n\(file.path)\0\n"
        }
        let pid = "p42\0\n"
        let a = mapping(app)
        let b = mapping(binary)
        let valid = Data((pid + a + b).utf8)
        try pair.checkMappings(valid, pid: 42)
        try pair.checkMappings(Data((pid + b + a).utf8), pid: 42)
        let badEvidence = [
            "", pid + a, pid + a + a, pid + a + b + b, "p24\0\n" + a + b,
            pid + a + b.dropLast(), pid + a + b.replacingOccurrences(of: "ftxt", with: "f1"),
            pid + a + b.replacingOccurrences(of: "D0x", with: "D0x9"),
            pid + a + b.replacingOccurrences(of: binary.path, with: "/different"),
        ]
        for evidence in badEvidence {
            rejects("process mappings") { try pair.checkMappings(Data(evidence.utf8), pid: 42) }
        }
        try pair.checkUnchanged("before attachment")
        try files.moveItem(at: binary, to: binary.appendingPathExtension("old"))
        try Data("fixture".utf8).write(to: binary)
        rejects("changed before attachment") { try pair.checkUnchanged("before attachment") }
        let replaced = try SkydiveImages(executable: app)
        rejects("process mappings") { try replaced.checkMappings(valid, pid: 42) }
        try Data("changed after discovery".utf8).write(to: app)
        rejects("changed during discovery") { try replaced.checkUnchanged("during discovery") }

        let other = temp.appendingPathComponent("LiveKitWebRTC")
        try Data("other".utf8).write(to: other)
        try files.removeItem(at: link)
        try files.createSymbolicLink(at: link, withDestinationURL: other)
        rejects("framework") { _ = try SkydiveImages(executable: app) }
        try files.removeItem(at: app)
        try files.createSymbolicLink(at: app, withDestinationURL: other)
        rejects("canonical") { _ = try SkydiveImages(executable: app) }
        rejects("missing tool") {
            _ = try discoveryOutput([temp.appendingPathComponent("absent").path], checking: "missing tool")
        }
        rejects("timeout") { _ = try discoveryOutput(["/bin/sleep", "8"], checking: "timeout", timeout: 1) }
    }
}
