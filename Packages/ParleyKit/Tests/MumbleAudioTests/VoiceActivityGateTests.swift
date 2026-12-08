import Testing
@testable import MumbleAudio

struct VoiceActivityGateTests {
    private let frame: Float = 0.02

    @Test func opensImmediatelyAboveThreshold() {
        var open = false
        var gate = VoiceActivityGate(threshold: -35)
        open = gate.process(level: -60, seconds: frame)
        #expect(!open)
        open = gate.process(level: -36, seconds: frame)
        #expect(!open)
        open = gate.process(level: -30, seconds: frame)
        #expect(open)
    }

    @Test func staysOpenThroughShortPausesAndClosesAfterHold() {
        var open = false
        var gate = VoiceActivityGate(threshold: -35, hysteresis: 6, hold: 0.3)
        open = gate.process(level: -20, seconds: frame)
        #expect(open)
        // 280 ms of silence: still open.
        for _ in 0..<14 {
            open = gate.process(level: -70, seconds: frame)
            #expect(open)
        }
        // Speech again resets the hold.
        open = gate.process(level: -25, seconds: frame)
        #expect(open)
        for _ in 0..<14 {
            open = gate.process(level: -70, seconds: frame)
            #expect(open)
        }
        // 300 ms reached: closed.
        open = gate.process(level: -70, seconds: frame)
        #expect(!open)
    }

    @Test func levelsBetweenTheThresholdsKeepItOpen() {
        var open = false
        var gate = VoiceActivityGate(threshold: -35, hysteresis: 6, hold: 0.1)
        open = gate.process(level: -20, seconds: frame)
        #expect(open)
        // -38 is below the threshold but within the hysteresis: a quiet word ending.
        for _ in 0..<50 {
            open = gate.process(level: -38, seconds: frame)
            #expect(open)
        }
        for _ in 0..<4 {
            open = gate.process(level: -50, seconds: frame)
            #expect(open)
        }
        open = gate.process(level: -50, seconds: frame)
        #expect(!open)
        // And it doesn't reopen in between.
        open = gate.process(level: -38, seconds: frame)
        #expect(!open)
    }
}
