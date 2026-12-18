import CryptoKit
import Foundation

package struct DiscoveryError: LocalizedError {
    package let errorDescription: String?
    package init(_ message: String) { errorDescription = message }
}

// Drain stdout while the tool is running. dyld_info produces several MiB.
package func discoveryOutput(_ command: [String], checking description: String, timeout: Int = 10) throws -> Data {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: command[0])
    process.arguments = Array(command.dropFirst())
    process.environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("ELEVENLABS_") }
    let pipe = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    let exited = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in exited.signal() }
    do {
        try process.run()
        let deadline = DispatchTime.now() + .seconds(timeout)
        let stop = DispatchWorkItem {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global().asyncAfter(deadline: deadline, execute: stop)
        defer { stop.cancel() }
        let output = try pipe.fileHandleForReading.readToEnd() ?? Data()
        guard exited.wait(timeout: deadline + .seconds(1)) == .success,
              process.terminationReason == .exit, process.terminationStatus == 0 else {
            throw DiscoveryError("failed to run \(command[0])")
        }
        return output
    } catch {
        if process.isRunning { process.terminate() }
        throw DiscoveryError("cannot verify \(description)")
    }
}

package func skydivePID() throws -> Int32 {
    let error = "expected one running Skydive process; use --pid to select one"
    guard let raw = try? discoveryOutput(["/usr/bin/pgrep", "-x", "Skydive"], checking: "Skydive PID"),
          let pid = Int32(String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .newlines)),
          pid > 0 else { throw DiscoveryError(error) }
    return pid
}

package func executablePath(pid: Int32) throws -> URL {
    var path = [CChar](repeating: 0, count: 4096)
    guard pid > 0 else { throw DiscoveryError("cannot locate process executable") }
    let length = Int(proc_pidpath(pid, &path, UInt32(path.count)))
    guard length > 0, length <= path.count,
          let value = String(validating: path.prefix(length).map(UInt8.init(bitPattern:)), as: UTF8.self) else {
        throw DiscoveryError("cannot locate process executable")
    }
    return URL(fileURLWithPath: value).resolvingSymlinksInPath()
}

private struct FileIdentity: Equatable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let modifiedSeconds: Int
    let modifiedNanoseconds: Int
    let changedSeconds: Int
    let changedNanoseconds: Int

    init(_ file: URL) throws {
        var info = stat()
        guard stat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            throw DiscoveryError("cannot verify image file \(file.path)")
        }
        device = info.st_dev
        inode = info.st_ino
        size = info.st_size
        modifiedSeconds = info.st_mtimespec.tv_sec
        modifiedNanoseconds = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanoseconds = info.st_ctimespec.tv_nsec
    }

    // lsof -F0 emits NUL-terminated fields and a newline after each record.
    func mapping(_ file: URL) -> Data {
        let hex = String(UInt32(bitPattern: device), radix: 16)
        return Data("ftxt\0D0x\(hex)\0i\(inode)\0n\(file.path)\0\n".utf8)
    }
}

package struct SkydiveImages: Equatable {
    package static let appID = "com.openai.sky.dive"
    package static let frameworkID = "io.livekit.LiveKitWebRTC"
    package let executable: URL
    package let framework: URL
    private let appIdentity: FileIdentity
    private let frameworkIdentity: FileIdentity
    private var contents: URL { executable.deletingLastPathComponent().deletingLastPathComponent() }

    package init(executable: URL) throws {
        guard executable.isFileURL,
              executable.pathComponents.suffix(4) == ["Skydive.app", "Contents", "MacOS", "Skydive"],
              executable.resolvingSymlinksInPath().path == executable.path else {
            throw DiscoveryError("expected the canonical Skydive.app executable")
        }
        let root = executable.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Frameworks/LiveKitWebRTC.framework")
        let framework = root.appendingPathComponent("LiveKitWebRTC").resolvingSymlinksInPath()
        guard framework.path.hasPrefix(root.path + "/"), framework.lastPathComponent == "LiveKitWebRTC" else {
            throw DiscoveryError("expected LiveKitWebRTC inside the signed Skydive framework")
        }
        self.executable = executable
        self.framework = framework
        appIdentity = try FileIdentity(executable)
        frameworkIdentity = try FileIdentity(framework)
    }

    // A decimal PID requests dynamic validation. Verbose adds a static check.
    package static func signatureCommand(_ target: String, identifier: String, running: Bool = false) -> [String] {
        let requirement = "-R=identifier \"\(identifier)\" and anchor apple generic " +
            "and certificate 1[field.1.2.840.113635.100.6.2.6] exists " +
            "and certificate leaf[field.1.2.840.113635.100.6.1.13] exists " +
            "and certificate leaf[subject.OU] = \"2DC432GLL2\""
        return ["/usr/bin/codesign", "--verify", "--strict", running ? "--verbose" : "--deep",
                requirement, target]
    }

    package func verifySignatures() throws {
        let app = contents.deletingLastPathComponent().path
        _ = try discoveryOutput(Self.signatureCommand(app, identifier: Self.appID),
                                checking: "\(Self.appID) signature for \(app)")
        _ = try discoveryOutput(Self.signatureCommand(framework.path, identifier: Self.frameworkID),
                                checking: "\(Self.frameworkID) signature for \(framework.path)")
    }

    package func bundleInfo() throws -> [String: Any] {
        let data = try Data(contentsOf: contents.appendingPathComponent("Info.plist"))
        guard let plist = try? PropertyListSerialization.propertyList(from: data, options: .init(), format: nil) else {
            throw DiscoveryError("invalid Skydive Info.plist")
        }
        guard let info = plist as? [String: Any], info["CFBundleIdentifier"] as? String == Self.appID else {
            throw DiscoveryError("unexpected Skydive bundle identity")
        }
        return info
    }

    package func checkUnchanged(_ stage: String) throws {
        guard try SkydiveImages(executable: executable) == self else {
            throw DiscoveryError("Skydive or its loaded files changed \(stage)")
        }
    }

    package func checkMappings(_ output: Data, pid: Int32) throws {
        let prefix = Data("p\(pid)\0\n".utf8)
        let app = appIdentity.mapping(executable)
        let kit = frameworkIdentity.mapping(framework)
        guard output == prefix + app + kit || output == prefix + kit + app else {
            throw DiscoveryError("Skydive process mappings differ from the verified images")
        }
    }

    package func verifyRunning(pid: Int32) throws {
        guard pid > 0 else { throw DiscoveryError("expected a positive Skydive PID") }
        _ = try discoveryOutput(Self.signatureCommand(String(pid), identifier: Self.appID, running: true),
                                checking: "\(Self.appID) signature for \(pid)")
        let output = try discoveryOutput(["/usr/sbin/lsof", "-a", "-nP", "-p", String(pid), "-d",
                                          "txt", "-F0fDin", executable.path, framework.path],
                                         checking: "Skydive process mappings")
        try checkMappings(output, pid: pid)
        guard try executablePath(pid: pid).path == executable.path else {
            throw DiscoveryError("Skydive executable changed before attachment")
        }
        try checkUnchanged("before attachment")
    }
}

package struct CapturePlan {
    private let images: SkydiveImages
    private let info: [String: Any]
    package var executable: URL { images.executable }
    package var framework: URL { images.framework }
    package let appUUID: String
    package let frameworkUUID: String
    package let getterOffset: UInt64
    package let callerOffset: UInt64
    package let meter: MeterSites?

    package static func discover(executable: URL) throws -> CapturePlan {
        let images = try SkydiveImages(executable: executable)
        try images.verifySignatures()
        let info = try images.bundleInfo()
        let app = try DiscoveryImage(executable)
        try app.requireProtocolMarkers()
        let kit = try DiscoveryImage(images.framework)
        let getter = try kit.getterDispatch()
        let caller = try app.receiveReturn()
        let meter = try? app.meterSites()
        try images.checkUnchanged("during discovery")
        return CapturePlan(images: images, info: info, appUUID: app.uuid, frameworkUUID: kit.uuid,
                           getterOffset: UInt64(getter - kit.base), callerOffset: UInt64(caller - app.base),
                           meter: meter)
    }

    package func verifyRunning(pid: Int32) throws {
        try images.verifyRunning(pid: pid)
    }

    package func report() throws -> Data {
        func digest(_ file: URL) throws -> String {
            try SHA256.hash(data: Data(contentsOf: file)).map { String(format: "%02x", $0) }.joined()
        }
        let result: [String: Any] = [
            "version": info["CFBundleShortVersionString"] ?? NSNull(),
            "build": info["CFBundleVersion"] ?? NSNull(),
            "commit": info["SkydiveCommitSHA"] ?? NSNull(),
            "app_sha256": try digest(executable), "framework_sha256": try digest(framework),
            "app_uuid": appUUID, "framework_uuid": frameworkUUID,
            "getter_offset": "0x" + String(getterOffset, radix: 16),
            "caller_offset": "0x" + String(callerOffset, radix: 16),
            "voice_meter_verified": meter != nil,
            "signatures_verified": true, "hooks_verified": true, "runtime_events": "unchecked",
        ]
        try images.checkUnchanged("during hashing")
        return try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
    }
}
