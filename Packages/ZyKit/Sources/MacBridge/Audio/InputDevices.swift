import CoreAudio
import Foundation

/// A microphone the system offers.
public struct InputDevice: Hashable, Sendable, Identifiable {
    /// Core Audio's persistent device UID: what Settings stores.
    public let uid: String
    public let name: String
    /// Core Audio's device id for this run of the system.
    public let deviceID: UInt32

    public var id: String { uid }

    public init(uid: String, name: String, deviceID: UInt32) {
        self.uid = uid
        self.name = name
        self.deviceID = deviceID
    }
}

/// The microphones of this Mac, read from Core Audio. Reading the list
/// opens no device and records nothing.
public enum InputDevices {
    /// Every device with at least one input channel, by name.
    public static func list() -> [InputDevice] {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
            size > 0
        else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids.compactMap(device).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The device of `uid` among `devices`; nil (the system default) when
    /// none is chosen or the chosen one is gone.
    public static func deviceID(for uid: String?, in devices: [InputDevice]) -> UInt32? {
        guard let uid, !uid.isEmpty else { return nil }
        return devices.first { $0.uid == uid }?.deviceID
    }

    private static func device(_ id: AudioDeviceID) -> InputDevice? {
        guard inputChannels(id) > 0, let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else {
            return nil
        }
        let name = string(id, kAudioObjectPropertyName) ?? uid
        return InputDevice(uid: uid, name: name, deviceID: id)
    }

    private static func string(_ id: AudioDeviceID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(
            mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func inputChannels(_ id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration, mScope: kAudioDevicePropertyScopeInput,
            mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
