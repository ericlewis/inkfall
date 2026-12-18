import CoreAudio
import Foundation

// Exercise the production classifier with output metadata only.
private struct Hardware {
    var outputs: [UInt32]? = [10]
    var streams: [UInt32]? = [20]
    var terminals: [UInt32: UInt32] = [20: kAudioStreamTerminalTypeHeadphones]
    var transport: UInt32 = kAudioDeviceTransportTypeBuiltIn
    var pid: UInt32 = 123
    var active: UInt32 = 1
    var alive: UInt32 = 1
    var switched = false

    func decision() -> HeadphoneOutput? {
        var snapshots = 0
        return HeadphoneOutput.current(for: 123) { id, selector, scope, qualifier in
            let list = selector == kAudioDevicePropertyStreams || selector == kAudioProcessPropertyDevices
            precondition(scope == (list ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeGlobal))
            switch selector {
            case kAudioHardwarePropertyDefaultOutputDevice:
                snapshots += 1
                return [switched && snapshots > 1 ? 11 : 10]
            case kAudioDevicePropertyDeviceIsAlive: return [alive]
            case kAudioDevicePropertyTransportType: return [transport]
            case kAudioDevicePropertyStreams: return streams
            case kAudioStreamPropertyTerminalType: return terminals[id].map { [$0] }
            case kAudioHardwarePropertyTranslatePIDToProcessObject:
                precondition(qualifier == 123)
                return [30]
            case kAudioProcessPropertyPID: return [pid]
            case kAudioProcessPropertyIsRunningOutput: return [active]
            case kAudioProcessPropertyDevices: return outputs
            default: fatalError("unexpected property")
            }
        }
    }
}

@main
enum HeadphoneTests {
    static func main() {
        let expected = HeadphoneOutput(process: 30, device: 10, streams: [20])
        for transport in [kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB,
                          kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE] {
            for terminal: UInt32 in [kAudioStreamTerminalTypeHeadphones, 0x0302, 0x0402] {
                precondition(Hardware(terminals: [20: terminal], transport: transport).decision() == expected)
            }
            for terminal: UInt32 in [0, 0x0301, 0x0403, kAudioStreamTerminalTypeSpeaker,
                                     kAudioStreamTerminalTypeLine, kAudioStreamTerminalTypeHeadsetMicrophone] {
                precondition(Hardware(terminals: [20: terminal], transport: transport).decision() == nil)
            }
        }
        for transport in [kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
                          kAudioDeviceTransportTypeUnknown, kAudioDeviceTransportTypeAirPlay] {
            precondition(Hardware(transport: transport).decision() == nil)
        }
        precondition(Hardware(streams: [20, 21], terminals: [20: 0x0302, 21: 0x0301]).decision() == nil)
        precondition(Hardware(streams: [20, 21], terminals: [20: 0x0302, 21: 0x0402]).decision() != nil)
        for ids: [UInt32]? in [nil, [], [0], [11], [10, 11]] {
            precondition(Hardware(outputs: ids).decision() == nil)
            precondition(Hardware(streams: ids).decision() == nil)
        }
        precondition(Hardware(terminals: [:]).decision() == nil)
        precondition(Hardware(active: 0).decision() == nil)
        precondition(Hardware(alive: 0).decision() == nil)
        precondition(Hardware(pid: 999).decision() == nil)
        precondition(Hardware(switched: true).decision() == nil)
        print("Headphone route verification tests passed")
    }
}
