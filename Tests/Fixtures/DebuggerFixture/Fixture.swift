import Foundation

@_silgen_name("fixtureMaterialUpdate") private func updateMeter()
@_silgen_name("fixtureDisplay") private func drawMeter(_ flag: UInt32)

// The arguments at the first instruction match the four machine words
// LiveKit passes to its final NSData call on arm64.
@inline(never)
func mockReceive(_ first: UInt, _ second: UInt, _ bytes: UnsafeRawPointer?, _ length: Int) -> Int {
    length
}

@inline(never)
func expectedCaller(_ bytes: UnsafeRawPointer?, _ length: Int) -> Int {
    mockReceive(0, 0, bytes, length)
}

@objc protocol FixtureBuffer {
    @objc(initWithData:isBinary:) init(data: NSData, isBinary: Bool)
    func data() -> NSData
}

@inline(never)
func liveKitCaller(_ buffer: FixtureBuffer) -> Int { buffer.data().length }

@main
enum Fixture {
    static func main() throws {
        let args = CommandLine.arguments
        let liveKit = args[1] != "mock"
        var bufferType: FixtureBuffer.Type?
        if liveKit {
            guard dlopen(args[1], RTLD_NOW | RTLD_LOCAL) != nil,
                let type = NSClassFromString("LKRTCDataBuffer"),
                class_getInstanceMethod(type, #selector(FixtureBuffer.data)) != nil
            else { exit(2) }
            bufferType = unsafeBitCast(type, to: FixtureBuffer.Type.self)
        }
        let packets = try args.dropFirst(2).map { try Data(contentsOf: URL(fileURLWithPath: $0)) }
        print("READY")
        fflush(stdout)
        while let action = readLine() {
            if action == "exit" { return }
            for (index, packet) in packets.enumerated() {
                let length: Int
                if let bufferType {
                    let buffer = bufferType.init(data: packet as NSData, isBinary: true)
                    length = index == 1 ? buffer.data().length : liveKitCaller(buffer)
                } else {
                    length = packet.withUnsafeBytes { bytes in
                        index == 1
                            ? mockReceive(0, 0, bytes.baseAddress, bytes.count)
                            : expectedCaller(bytes.baseAddress, bytes.count)
                    }
                }
                guard length == packet.count else { exit(3) }
                if action.hasPrefix("voice") {
                    if index == 0 {
                        // An invalid bit would disable the meter if read after revocation.
                        drawMeter(action == "voice-revoked" ? 2 : 0)
                        if action == "voice-flood" {
                            for _ in 0..<40 {
                                updateMeter()
                                drawMeter(0)
                            }
                        }
                        if action == "voice" {
                            usleep(470_000)
                            updateMeter()
                            drawMeter(0)
                        } else if action == "voice-echo" {
                            usleep(68_000)
                        }
                        updateMeter()
                        drawMeter(action == "voice-invalid" ? 2 : 1)
                        for _ in 0..<120 { drawMeter(1) }
                        usleep(120_000)
                    } else if index == 1 {
                        drawMeter(1)
                    }
                }
            }
            print("DONE")
            fflush(stdout)
        }
    }
}
