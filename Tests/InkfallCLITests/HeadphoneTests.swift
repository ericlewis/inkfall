import CoreAudio
import Foundation
import Testing

@testable import InkfallCLI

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
            #expect(scope == (list ? kAudioObjectPropertyScopeOutput : kAudioObjectPropertyScopeGlobal))
            switch selector {
            case kAudioHardwarePropertyDefaultOutputDevice:
                snapshots += 1
                return [switched && snapshots > 1 ? 11 : 10]
            case kAudioDevicePropertyDeviceIsAlive: return [alive]
            case kAudioDevicePropertyTransportType: return [transport]
            case kAudioDevicePropertyStreams: return streams
            case kAudioStreamPropertyTerminalType: return terminals[id].map { [$0] }
            case kAudioHardwarePropertyTranslatePIDToProcessObject:
                #expect(qualifier == 123)
                return [30]
            case kAudioProcessPropertyPID: return [pid]
            case kAudioProcessPropertyIsRunningOutput: return [active]
            case kAudioProcessPropertyDevices: return outputs
            default:
                Issue.record("unexpected property \(selector)")
                return nil
            }
        }
    }
}

@Suite("Headphone Output Verification")
struct HeadphoneTests {
    @Test func classifier() {
        let expected = HeadphoneOutput(process: 30, device: 10, streams: [20])
        for transport in [
            kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB,
            kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
        ] {
            for terminal: UInt32 in [kAudioStreamTerminalTypeHeadphones, 0x0302, 0x0402] {
                #expect(Hardware(terminals: [20: terminal], transport: transport).decision() == expected)
            }
            for terminal: UInt32 in [
                0, 0x0301, 0x0403, kAudioStreamTerminalTypeSpeaker,
                kAudioStreamTerminalTypeLine, kAudioStreamTerminalTypeHeadsetMicrophone,
            ] {
                #expect(Hardware(terminals: [20: terminal], transport: transport).decision() == nil)
            }
        }
        for transport in [
            kAudioDeviceTransportTypeVirtual, kAudioDeviceTransportTypeAggregate,
            kAudioDeviceTransportTypeUnknown, kAudioDeviceTransportTypeAirPlay,
        ] {
            #expect(Hardware(transport: transport).decision() == nil)
        }
        #expect(Hardware(streams: [20, 21], terminals: [20: 0x0302, 21: 0x0301]).decision() == nil)
        #expect(Hardware(streams: [20, 21], terminals: [20: 0x0302, 21: 0x0402]).decision() != nil)
        for ids: [UInt32]? in [nil, [], [0], [11], [10, 11]] {
            #expect(Hardware(outputs: ids).decision() == nil)
            #expect(Hardware(streams: ids).decision() == nil)
        }
        #expect(Hardware(terminals: [:]).decision() == nil)
        #expect(Hardware(active: 0).decision() == nil)
        #expect(Hardware(alive: 0).decision() == nil)
        #expect(Hardware(pid: 999).decision() == nil)
        #expect(Hardware(switched: true).decision() == nil)
    }
}
