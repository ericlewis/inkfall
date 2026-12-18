import CoreAudio
import Foundation

package struct HeadphoneRoute: Equatable, @unchecked Sendable {
    private let token: AnyHashable
    private let observer: @Sendable (DispatchQueue, @escaping @Sendable () -> Void) -> (@Sendable () -> Void)?

    package init<Token: Hashable & Sendable>(
        token: Token,
        observe: @escaping @Sendable (DispatchQueue, @escaping @Sendable () -> Void) -> (@Sendable () -> Void)?
    ) {
        self.token = AnyHashable(token)
        self.observer = observe
    }

    package static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.token == rhs.token
    }

    func observe(on queue: DispatchQueue, changed: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        observer(queue, changed)
    }
}

package struct HeadphoneRouteProvider: Sendable {
    private let lookup: @Sendable (pid_t) -> HeadphoneRoute?

    package init(_ lookup: @escaping @Sendable (pid_t) -> HeadphoneRoute?) {
        self.lookup = lookup
    }

    func current(for pid: pid_t) -> HeadphoneRoute? {
        lookup(pid)
    }

    package static let system = HeadphoneRouteProvider { pid in
        guard let output = HeadphoneOutput.current(for: pid) else { return nil }
        return HeadphoneRoute(token: output) { queue, changed in
            output.observe(on: queue, changed: changed)
        }
    }
}

// Match the actual player's output with the current default. A device name,
// a Bluetooth connection and the presence of a headset mic prove nothing
// about where the reply is playing. Query only output-side metadata.
struct HeadphoneOutput: Equatable, Hashable, Sendable {
    let process: AudioObjectID
    let device: AudioObjectID
    let streams: [AudioObjectID]

    typealias Read = (AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope, pid_t?) -> [UInt32]?
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private static let global = kAudioObjectPropertyScopeGlobal
    private static let output = kAudioObjectPropertyScopeOutput
    // IOKit's IOAudioTypes.h also defines numeric USB terminal types.
    // Some built-in drivers report those instead of Core Audio fourCCs.
    private static let headphones: Set<UInt32> = [
        kAudioStreamTerminalTypeHeadphones, 0x0302, 0x0402,  // OUTPUT_HEADPHONES, BIDIRECTIONAL_HEADSET
    ]

    static func current(for pid: pid_t) -> Self? {
        current(for: pid, read: property)
    }

    static func current(for pid: pid_t, read: Read) -> Self? {
        func scalar(
            _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
            pid: pid_t? = nil
        ) -> UInt32? {
            guard let values = read(object, selector, global, pid), values.count == 1 else { return nil }
            return values[0]
        }

        guard pid > 0,
            let device = scalar(system, kAudioHardwarePropertyDefaultOutputDevice), device != kAudioObjectUnknown,
            scalar(device, kAudioDevicePropertyDeviceIsAlive) == 1,
            let transport = scalar(device, kAudioDevicePropertyTransportType),
            [
                kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeBluetooth,
                kAudioDeviceTransportTypeBluetoothLE, kAudioDeviceTransportTypeThunderbolt,
                kAudioDeviceTransportTypePCI,
            ].contains(transport),
            let streams = read(device, kAudioDevicePropertyStreams, output, nil), !streams.isEmpty,
            streams.allSatisfy({ id in
                guard id != kAudioObjectUnknown, let terminal = scalar(id, kAudioStreamPropertyTerminalType)
                else { return false }
                return headphones.contains(terminal)
            }),
            let process = scalar(system, kAudioHardwarePropertyTranslatePIDToProcessObject, pid: pid),
            process != kAudioObjectUnknown,
            scalar(process, kAudioProcessPropertyPID) == UInt32(pid),
            scalar(process, kAudioProcessPropertyIsRunningOutput) == 1,
            read(process, kAudioProcessPropertyDevices, output, nil) == [device],
            scalar(system, kAudioHardwarePropertyDefaultOutputDevice) == device
        else { return nil }
        return Self(process: process, device: device, streams: streams)
    }

    private static func property(
        _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
        _ scope: AudioObjectPropertyScope, _ pid: pid_t?
    ) -> [UInt32]? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: scope,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        var qualifier = pid ?? 0
        return withUnsafePointer(to: &qualifier) { pointer in
            let bytes: UInt32 = pid == nil ? 0 : UInt32(MemoryLayout<pid_t>.size)
            let argument = pid == nil ? nil : UnsafeRawPointer(pointer)
            guard AudioObjectGetPropertyDataSize(object, &address, bytes, argument, &size) == noErr,
                size > 0, size <= 256, size.isMultiple(of: 4)
            else { return nil }
            var values = [UInt32](repeating: 0, count: Int(size) / 4)
            let status = values.withUnsafeMutableBytes {
                AudioObjectGetPropertyData(object, &address, bytes, argument, &size, $0.baseAddress!)
            }
            guard status == noErr, size == values.count * 4 else { return nil }
            return values
        }
    }

    // Stop monitoring this utterance on any route change, including an
    // unplug followed by a quick reconnect to the original output.
    func observe(on queue: DispatchQueue, changed: @escaping @Sendable () -> Void) -> (@Sendable () -> Void)? {
        struct ListenerBox: @unchecked Sendable { let block: AudioObjectPropertyListenerBlock }
        let listener = ListenerBox { _, _ in changed() }
        typealias Registration = (AudioObjectID, AudioObjectPropertyAddress)
        @Sendable func unregister(_ entries: [Registration]) {
            for (object, original) in entries {
                var address = original
                AudioObjectRemovePropertyListenerBlock(object, &address, queue, listener.block)
            }
        }
        var registered: [Registration] = []
        let properties: [(AudioObjectID, AudioObjectPropertySelector, AudioObjectPropertyScope)] =
            [
                (Self.system, kAudioHardwarePropertyDefaultOutputDevice, Self.global),
                (process, kAudioProcessPropertyDevices, Self.output),
                (device, kAudioDevicePropertyStreams, Self.output),
                (device, kAudioDevicePropertyDeviceIsAlive, Self.global),
            ] + streams.map { ($0, kAudioStreamPropertyTerminalType, Self.global) }
        for (object, selector, scope) in properties {
            var address = AudioObjectPropertyAddress(
                mSelector: selector, mScope: scope,
                mElement: kAudioObjectPropertyElementMain)
            guard AudioObjectAddPropertyListenerBlock(object, &address, queue, listener.block) == noErr else {
                unregister(registered)
                return nil
            }
            registered.append((object, address))
        }
        return { [registered] in unregister(registered) }
    }
}
