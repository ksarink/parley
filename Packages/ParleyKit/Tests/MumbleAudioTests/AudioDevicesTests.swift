import Testing
@testable import MumbleAudio

struct AudioDevicesTests {
    /// Works on any Mac, with or without microphones or speakers.
    @Test(arguments: [AudioDevices.Direction.input, .output])
    func defaultDeviceIsListedAndFindable(direction: AudioDevices.Direction) {
        let devices = AudioDevices.devices(direction)
        let preferred = AudioDevices.defaultDevice(direction)
        print("\(direction): \(devices.map(\.name)); default: \(preferred?.name ?? "none")")
        #expect(Set(devices.map(\.id)).count == devices.count)
        if let preferred {
            #expect(devices.contains(preferred))
            #expect(AudioDevices.deviceID(forUID: preferred.id) != nil)
        }
        #expect(AudioDevices.deviceID(forUID: "no-such-device") == nil)
    }

    @Test func echoRiskOfTheDefaultOutput() {
        // No assertion on the value (depends on this Mac); it must not crash and must accept
        // unknown devices.
        print("Default output causes echo: \(AudioDevices.outputCausesEcho(nil))")
        #expect(AudioDevices.outputCausesEcho("no-such-device") == AudioDevices.outputCausesEcho(nil))
    }
}
