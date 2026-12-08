import CoreAudio
import Foundation
import Synchronization

/// A microphone, speaker or headphones, identified by its Core Audio UID (stable across
/// reconnects and restarts, unlike the numeric device ID).
public struct AudioDevice: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
}

/// Lists audio devices and follows changes, via Core Audio.
public enum AudioDevices {
    public enum Direction: Sendable {
        case input
        case output

        var scope: AudioObjectPropertyScope {
            switch self {
            case .input: kAudioObjectPropertyScopeInput
            case .output: kAudioObjectPropertyScopeOutput
            }
        }

        var defaultDeviceSelector: AudioObjectPropertySelector {
            switch self {
            case .input: kAudioHardwarePropertyDefaultInputDevice
            case .output: kAudioHardwarePropertyDefaultOutputDevice
            }
        }
    }

    /// All devices with at least one channel in that direction, by name. Leaves out the private
    /// helper devices macOS creates while audio runs (e.g. for echo cancellation).
    public static func devices(_ direction: Direction) -> [AudioDevice] {
        allDeviceIDs()
            .filter { channelCount($0, direction) > 0 && !isPrivateAggregate($0) }
            .compactMap(device)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The device macOS currently uses by default (System Settings › Sound).
    public static func defaultDevice(_ direction: Direction) -> AudioDevice? {
        defaultDeviceID(direction).flatMap(device)
    }

    /// Whether sound from this output can reach the microphone: built-in or display speakers.
    /// Headphones (also on the built-in jack), Bluetooth and USB devices count as no echo
    /// risk; `nil` means the system default output.
    public static func outputCausesEcho(_ uid: String?) -> Bool {
        guard let id = uid.flatMap(deviceID(forUID:)) ?? defaultDeviceID(.output) else { return false }
        switch uint32(id, kAudioDevicePropertyTransportType) {
        case kAudioDeviceTransportTypeBuiltIn:
            // The built-in output switches its data source when headphones are plugged in.
            let headphones: UInt32 = 0x6864_706E // 'hdpn'
            return uint32(id, kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput) != headphones
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort, kAudioDeviceTransportTypeAirPlay:
            return true
        default:
            return false
        }
    }

    /// Calls `handler` on the main queue whenever devices come or go, a default device
    /// changes, or headphones are plugged in or out. Lives as long as the app.
    public static func observeChanges(_ handler: @escaping @Sendable () -> Void) {
        let system = AudioObjectID(kAudioObjectSystemObject)
        for selector in [
            kAudioHardwarePropertyDevices,
            kAudioHardwarePropertyDefaultInputDevice,
            kAudioHardwarePropertyDefaultOutputDevice,
        ] {
            var address = address(selector)
            AudioObjectAddPropertyListenerBlock(system, &address, .main) { _, _ in
                observeDataSources(handler)
                handler()
            }
        }
        observeDataSources(handler)
    }

    /// Numeric ID of the device with this UID, if it is connected.
    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        allDeviceIDs().first { string($0, kAudioDevicePropertyDeviceUID) == uid }
    }

    // MARK: - Core Audio helpers

    /// Devices whose data source (speakers ↔ headphones) we already watch.
    private static let observedDataSources = Mutex<Set<AudioDeviceID>>([])

    private static func observeDataSources(_ handler: @escaping @Sendable () -> Void) {
        for id in allDeviceIDs() where channelCount(id, .output) > 0 {
            var address = address(kAudioDevicePropertyDataSource, scope: kAudioObjectPropertyScopeOutput)
            guard AudioObjectHasProperty(id, &address),
                  observedDataSources.withLock({ $0.insert(id).inserted }) else { continue }
            AudioObjectAddPropertyListenerBlock(id, &address, .main) { _, _ in handler() }
        }
    }

    private static func device(_ id: AudioDeviceID) -> AudioDevice? {
        guard let uid = string(id, kAudioDevicePropertyDeviceUID),
              let name = string(id, kAudioObjectPropertyName) else { return nil }
        return AudioDevice(id: uid, name: name)
    }

    private static func defaultDeviceID(_ direction: Direction) -> AudioDeviceID? {
        guard let id = uint32(AudioObjectID(kAudioObjectSystemObject), direction.defaultDeviceSelector),
              id != kAudioObjectUnknown else { return nil }
        return id
    }

    private static func address(
        _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func allDeviceIDs() -> [AudioDeviceID] {
        var address = address(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    /// Channels in that direction, from the device's stream configuration.
    private static func channelCount(_ id: AudioDeviceID, _ direction: Direction) -> Int {
        var address = address(kAudioDevicePropertyStreamConfiguration, scope: direction.scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        let list = raw.bindMemory(to: AudioBufferList.self, capacity: 1)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, list) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(list).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    /// Aggregate devices that apps create for themselves (`CADefaultDeviceAggregate-…`,
    /// `VPAUAggregateAudioDevice-…`). They come and go with the audio engine.
    private static func isPrivateAggregate(_ id: AudioDeviceID) -> Bool {
        guard uint32(id, kAudioDevicePropertyTransportType) == kAudioDeviceTransportTypeAggregate else { return false }
        var address = address(kAudioAggregateDevicePropertyComposition)
        var composition: Unmanaged<CFDictionary>?
        var size = UInt32(MemoryLayout<Unmanaged<CFDictionary>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &composition) == noErr,
              let dictionary = composition?.takeRetainedValue() as? [String: Any] else { return false }
        return (dictionary[kAudioAggregateDeviceIsPrivateKey] as? Int ?? 0) != 0
    }

    private static func uint32(
        _ id: AudioObjectID, _ selector: AudioObjectPropertySelector, scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> UInt32? {
        var address = address(selector, scope: scope)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }
}
