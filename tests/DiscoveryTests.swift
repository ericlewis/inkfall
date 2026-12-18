// Offline discovery and helper startup checks. No target or running Skydive required.
import Foundation

private func checkToolchain() throws {
    let helper = Bundle.main.executableURL!.deletingLastPathComponent().appendingPathComponent("InkfallCapture")
    _ = try discoveryOutput(["/usr/bin/xcrun", "--find", "dyld_info"], checking: "dyld_info availability")
    _ = try discoveryOutput([helper.path, "--help"], checking: "capture helper startup")
    let loadCommands = try discoveryOutput(["/usr/bin/xcrun", "otool", "-l", helper.path],
                                           checking: "capture helper runtime paths")
    let paths = String(decoding: loadCommands, as: UTF8.self).split(separator: "\n")
        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.hasPrefix("path ") }
    precondition(paths.contains { $0.contains("/Contents/SharedFrameworks (offset ") ||
                                  $0.contains("/Contents/Developer/../SharedFrameworks (offset ") },
                 "missing Xcode LLDB search path")
    precondition(paths.contains { $0.hasPrefix("path /Library/Developer/CommandLineTools/Library/PrivateFrameworks (offset ") },
                 "missing Command Line Tools LLDB search path")
}

private func rejects(_ message: String = "", _ check: () throws -> Void) {
    do {
        try check()
        preconditionFailure("Expected discovery rejection: \(message)")
    } catch let error as DiscoveryError {
        precondition(message.isEmpty || error.localizedDescription.contains(message),
                     "Expected \(message), got \(error.localizedDescription)")
    } catch {
        preconditionFailure("Unexpected failure: \(error)")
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
        put(0, [0xfeedfacf, 0x0100000c])
        put(16, [1, 72])
        put(32, [0x19, 72, 0x45545f5f, 0x5458]) // LC_SEGMENT_64, __TEXT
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
        var f = Fixture(base: 0x100000000, start: offset,
                        method: "_TtC18SkydiveTransceiver15TransceiverPeer dataChannel:didReceiveMessageWithBuffer:")
        let markers = Data("\0computer.commands\0command_id\0text1\0upsert_tasks\0spoken_summary\0".utf8)
        f.data.replaceSubrange(4096 - markers.count ..< 4096, with: markers)
        f.function(offset, [
            0xaa0303f3, 0xaa1303e0, 0x94000016, 0xaa0003f3, // x3 -> x19 -> x0, BL objc_retain
            0xaa1303e0, 0x94000003, 0xd65f03c0,
        ])
        f.function(offset + 32, [
            0xaa0003f5, 0x54000040, 0xd2800000, 0xaa1503e0, // save, B.eq, clear and restore
            0x94000004, 0xd65f03c0,
        ])
        f.function(offset + 64, [0x90000001, 0xf9400421, 0x90000010, 0xf9400a10, 0xd61f0200])
        f.function(offset + 96, [0x90000010, 0xf9401610, 0xd61f0200])
        return f
    }

    static func kit(_ offset: Int = 128) -> Self {
        var f = Fixture(base: 0, start: offset, method: "LKRTCDataBuffer data")
        f.function(offset, [
            0xaa0003e8, 0x90000009, 0xf9400d20, // save the buffer and load NSData
            0xf9400508, 0xf9400109, 0xb40000a9,
            0xf9400929, 0xf940050a, 0x8b0a0122, // address + offset
            0x14000002, 0xd2800002, 0xf9400903, // empty path and length
            0x90000008, 0xf9401101, 0x14000002,
        ])
        f.function(offset + 64, [0x90000010, 0xf9400a10, 0xd61f0200])
        return f
    }

    static func meter(_ offset: Int = 256) -> Self {
        var f = Fixture(base: 0x100000000, start: offset,
                        method: "_TtC7Skydive16BlossomMetalView drawInMTKView:")
        let markers = Data("\0MicrophoneMeter\0SpeechEnvelope\0speechLevel\0speakingThreshold\0idleThreshold\0speaking\0".utf8)
        f.data.replaceSubrange(4096 - markers.count ..< 4096, with: markers)
        f.function(offset, [0x94000008, 0xd65f03c0])
        f.function(offset + 32, [
            0xd63f0320, 0x38766b19, 0x7100033f, 0x52800108, 0x52800089, 0x9a881134,
            0x9e620280, 0xd2e80b28, 0x9e670101, 0x1e61180d, 0x1e6c21a0, 0x1a9f87e1,
            0x360000e0, 0xf9403a68, 0x38686b08, 0x37000088, 0x39402328, 0x7100051f,
            0x54000101, 0xad459a70, 0xad449e71, 0xad001e86, 0xad014690,
            0x1e6c21a0, 0x1a9f87e8, 0x38366b08, 0x4eae1dc0, 0x4eab1d61, 0xad459a70,
            0xad449e71, 0xf9404676, 0x17fffff8,
        ])
        return f
    }
}

private func checkMeter() throws {
    for offset in [256, 804] {
        let m = try Fixture.meter(offset).image().meterSites()
        precondition(m == MeterSites(update: UInt64(offset + 32 + 19 * 4), store: UInt64(offset + 32 + 25 * 4)))
    }
    for index in [0, 1, 4, 11, 12, 15, 18, 19, 23, 24, 25, 30, 31] {
        var f = Fixture.meter()
        f.put(288 + index * 4, [0xd503201f])
        rejects { _ = try f.image().meterSites() }
    }
    var ambiguous = Fixture.meter()
    ambiguous.function(256, [0x94000008, 0x94000007])
    rejects { _ = try ambiguous.image().meterSites() }
    let plain = try Fixture.app().image()
    rejects { _ = try plain.meterSites() }
    _ = try plain.receiveReturn()

    var w = VoiceWindow()
    func feed(_ high: Bool, _ ms: Int) -> UInt64? { w.sample(high, at: UInt64(ms) * 1_000_000) }
    precondition(!w.active && feed(true, 0) == nil)
    w.select(1)
    precondition(feed(true, 1) == nil && !w.active) // already high
    // Real false trigger on the second ElevenLabs line. It rose 68 ms
    // after a low reading and was still high 198 ms later.
    w.select(2)
    precondition(feed(false, 124) == nil && feed(true, 192) == nil)
    precondition(feed(true, 390) == nil && !w.active && w.observation == nil)
    precondition(feed(false, 490) == nil && feed(false, 950) == nil && feed(true, 1100) == nil)
    w.select(3)
    precondition(feed(false, 1200) == nil && feed(false, 1649) == nil)
    precondition(feed(true, 1650) == nil && w.observation == .ambiguous)
    w.select(4)
    precondition(feed(false, 1700) == nil && feed(false, 2150) == nil && w.observation == .baseline)
    precondition(feed(true, 2300) == nil && feed(true, 2389) == nil)
    precondition(feed(false, 2390) == nil && feed(false, 2840) == nil)
    precondition(feed(true, 2900) == nil && feed(true, 3700) == nil && !w.active) // stale
    w.select(5)
    precondition(feed(false, 3800) == nil && feed(false, 4350) == nil && feed(true, 4400) == nil)
    w.select(6)
    precondition(feed(true, 4510) == nil && !w.active) // old onset cannot carry over
    w.select(7)
    precondition(feed(false, 4550) == nil && feed(false, 5000) == nil)
    precondition(feed(true, 5020) == nil && feed(true, 5110) == 7 && !w.active)
    precondition(feed(true, 5200) == nil)
    w.select(8)
    precondition(feed(false, 5210) == nil && feed(false, 5660) == nil && feed(true, 5700) == nil)
    w.select(0)
    precondition(feed(true, 5800) == nil)
}

private func checkImages() throws {
    for (appOffset, kitOffset) in [(256, 512), (712, 128)] {
        let app = try Fixture.app(appOffset).image(), kit = try Fixture.kit(kitOffset).image()
        try app.requireProtocolMarkers()
        let caller = try app.receiveReturn(), getter = try kit.getterDispatch()
        precondition(caller - app.base == appOffset + 52 && getter - kit.base == kitOffset + 56)
        precondition(app.uuid == "123456789ABCDEF0123456789ABCDEF0")
    }
    var direct = Fixture.app()
    direct.function(256, [0xaa0303e0, 0x9400000f, 0xd65f03c0])
    let caller = try direct.image().receiveReturn()
    precondition(caller == 0x100000000 + 264)
    var moved = Fixture.kit()
    moved.put(128 + 28, [0xf940050b, 0x8b0b0122])
    moved.put(128 + 44, [0xf9401503])
    let getter = try moved.image().getterDispatch()
    precondition(getter == 128 + 56)

    for id in ["", String(repeating: "-", count: 36), "00000000-0000-0000-0000-000000000000",
               Fixture.uuid + "\n" + Fixture.uuid] {
        rejects("image UUID") { _ = try Fixture.app().image(uuid: id) }
    }
    var drift = Fixture.app()
    let marker = drift.data.range(of: Data("text1".utf8))!
    drift.data[marker.lowerBound] = 0
    rejects("missing Skydive event marker: text1") { try drift.image().requireProtocolMarkers() }
    for offset in [0, 4, 32, 36, 40, 80] {
        var app = Fixture.app()
        app.put(offset, [0xffffffff])
        rejects { _ = try app.image() }
    }
    rejects { _ = try DiscoveryImage(data: Data(count: 8), report: Data()) }
    for code: [UInt32] in [[0xd65f03c0], [0x94000008, 0x94000007]] {
        var app = Fixture.app()
        app.function(288, code)
        let count = code.count == 1 ? 0 : 2
        rejects("receive-path call to data, found \(count)") { _ = try app.image().receiveReturn() }
    }

    let badReceive: [(Int, [UInt32])] = [
        (0, [0xaa0203f3]), (8, [0x94000017]), (20, [0x94000003, 0x94000002]),
        (32, [0xaa0103f5]), (36, [0x54ffffe0]), (40, [0xd2800015]), (40, [0xd61f0200]),
        (44, [0xaa1f03e0]), (52, [0x17ffffff]), (64, [0x9000001e, 0xf94007c1]),
        (72, [0x90000000, 0xf9400810]),
    ]
    for (offset, words) in badReceive {
        var app = Fixture.app()
        app.put(256 + offset, words)
        rejects { _ = try app.image().receiveReturn() }
    }
    let badGetter: [(Int, [UInt32])] = [
        (0, [0xaa0003fe]), (4, [0x90000008, 0xf9400d00]), (12, [0xd63f0200]),
        (20, [0xb40000c9]), (20, [0xb40000bf]), (28, [0xf940052a]),
        (32, [0x8b0a0121]), (32, [0x8b1f03e2]), (36, [0x14000001]), (40, [0xd2800022]),
        (44, [0xf9400904]), (44, [0xf9400be3]), (44, [0xf9400503]),
        (48, [0x90000002, 0xf9401041]), (48, [0x9000001e, 0xf94013c1]),
        (52, [0xf9400501]), (56, [0x94000002]), (64, [0x9000001e, 0xf9400bd0]),
    ]
    for (offset, words) in badGetter {
        var kit = Fixture.kit()
        kit.put(128 + offset, words)
        rejects { _ = try kit.image().getterDispatch() }
    }
}

private func checkVerification() throws {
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
    try files.createSymbolicLink(atPath: kit.appendingPathComponent("Versions/Current").path, withDestinationPath: "A")
    try files.createSymbolicLink(atPath: link.path, withDestinationPath: "Versions/Current/LiveKitWebRTC")
    let pair = try SkydiveImages(executable: app)
    precondition(pair.framework.path == binary.path)
    let plist = bundle.appendingPathComponent("Contents/Info.plist")
    try Data("invalid!".utf8).write(to: plist)
    rejects("Info.plist") { _ = try pair.bundleInfo() }
    func writeInfo(_ id: String) throws {
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleVersion": "new"],
                                           format: .binary, options: 0).write(to: plist)
    }
    try writeInfo("other")
    rejects("unexpected Skydive bundle identity") { _ = try pair.bundleInfo() }
    try writeInfo("com.openai.sky.dive")
    let info = try pair.bundleInfo()
    precondition(info["CFBundleVersion"] as? String == "new")
    rejects("signature") { _ = try CapturePlan.discover(executable: app) }
    rejects("positive") { try pair.verifyRunning(pid: 0) }
    rejects("signature") { try pair.verifyRunning(pid: getpid()) }
    rejects("locate") { _ = try executablePath(pid: -1) }
    let own = try executablePath(pid: getpid())
    precondition(own.path == Bundle.main.executableURL!.resolvingSymlinksInPath().path)
    for (target, id, running) in [(bundle.path, "com.openai.sky.dive", false),
                                  (binary.path, "io.livekit.LiveKitWebRTC", false),
                                  ("42", "com.openai.sky.dive", true)] {
        let args = SkydiveImages.signatureCommand(target, identifier: id, running: running)
        let requirement = "-R=identifier \"\(id)\" and anchor apple generic " +
            "and certificate 1[field.1.2.840.113635.100.6.2.6] exists " +
            "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists " +
            "and certificate leaf[subject.OU] = \"2DC432GLL2\""
        precondition(args == ["/usr/bin/codesign", "--verify", "--strict", running ? "--verbose" : "--deep",
                              requirement, target])
    }

    func mapping(_ file: URL) -> String {
        var info = stat()
        precondition(stat(file.path, &info) == 0)
        return "ftxt\0D0x\(String(info.st_dev, radix: 16))\0i\(info.st_ino)\0n\(file.path)\0\n"
    }
    let pid = "p42\0\n", a = mapping(app), b = mapping(binary)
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
    rejects("missing tool") { _ = try discoveryOutput([temp.appendingPathComponent("absent").path], checking: "missing tool") }
    rejects("timeout") { _ = try discoveryOutput(["/bin/sleep", "8"], checking: "timeout", timeout: 1) }
}

@main
struct DiscoveryTests {
    static func main() throws {
        try checkToolchain()
        try checkImages()
        try checkMeter()
        try checkVerification()
        // Optional parity check on an installed bundle, still entirely offline.
        if CommandLine.arguments.count == 2 {
            let bundle = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
            let plan = try CapturePlan.discover(executable: bundle.appendingPathComponent("Contents/MacOS/Skydive"))
            let report = try plan.report()
            let result = try JSONSerialization.jsonObject(with: report) as! [String: Any]
            precondition(result["signatures_verified"] as? Bool == true && result["hooks_verified"] as? Bool == true)
            precondition(result["runtime_events"] as? String == "unchecked")
            FileHandle.standardOutput.write(report + Data([10]))
        } else {
            print("Discovery and verification tests passed")
        }
    }
}
