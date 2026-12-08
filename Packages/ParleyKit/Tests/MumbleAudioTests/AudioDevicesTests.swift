import Testing
@testable import MumbleAudio

struct AudioDevicesTests {
    /// Works on any Mac, with or without microphones.
    @Test func defaultInputIsListedAndFindable() {
        let inputs = AudioDevices.inputs()
        print("Inputs: \(inputs.map(\.name)); default: \(AudioDevices.defaultInput()?.name ?? "none")")
        #expect(Set(inputs.map(\.id)).count == inputs.count)
        if let preferred = AudioDevices.defaultInput() {
            #expect(inputs.contains(preferred))
            #expect(AudioDevices.deviceID(forUID: preferred.id) != nil)
        }
        #expect(AudioDevices.deviceID(forUID: "no-such-device") == nil)
    }
}
