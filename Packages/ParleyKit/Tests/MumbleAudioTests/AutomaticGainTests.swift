import Foundation
import Testing
@testable import MumbleAudio

struct AutomaticGainTests {
    private static let frame = 960
    private static let seconds = Float(frame) / 48_000

    /// A 20 ms frame of a 300 Hz sine with the given RMS level in dBFS.
    private func sine(level: Float, frame index: Int) -> [Float] {
        let amplitude = pow(10, level / 20) * sqrt(2)
        return (0..<Self.frame).map { amplitude * sin(2 * .pi * 300 * Float(index * Self.frame + $0) / 48_000) }
    }

    private func rms(_ samples: [Float]) -> Float {
        10 * log10(samples.map { $0 * $0 }.reduce(0, +) / Float(samples.count))
    }

    private func noise(level: Float) -> [Float] {
        let amplitude = pow(10, level / 20) * sqrt(3)
        return (0..<Self.frame).map { _ in Float.random(in: -amplitude...amplitude) }
    }

    @Test func quietSpeechIsBoostedTowardsTarget() {
        var agc = AutomaticGain()
        for _ in 0..<50 { // 1 s of room noise first
            var frame = noise(level: -70)
            agc.process(&frame, seconds: Self.seconds)
        }
        var output: [Float] = []
        for index in 0..<250 { // 5 s of quiet speech at -40 dBFS
            output = sine(level: -40, frame: index)
            agc.process(&output, seconds: Self.seconds)
        }
        #expect(agc.gain > 22 && agc.gain <= AutomaticGain.maxGain, "\(agc.gain)")
        #expect(rms(output) > -19, "\(rms(output))")
    }

    @Test func loudSpeechIsNeverClipped() {
        var agc = AutomaticGain()
        for index in 0..<250 {
            var frame = sine(level: -30, frame: index)
            agc.process(&frame, seconds: Self.seconds)
        }
        // Sudden shout: must stay below full scale.
        var loud = sine(level: -4, frame: 0)
        agc.process(&loud, seconds: Self.seconds)
        #expect(loud.allSatisfy { abs($0) <= 0.9 + 1e-4 })
    }

    @Test func backgroundNoiseIsNotBoosted() {
        var agc = AutomaticGain()
        for _ in 0..<500 { // 10 s of steady noise only
            var frame = noise(level: -55)
            agc.process(&frame, seconds: Self.seconds)
        }
        #expect(agc.gain < 3, "\(agc.gain)")
    }

    @Test func normalSpeechIsLeftAlone() {
        var agc = AutomaticGain()
        for index in 0..<250 {
            var frame = sine(level: -14, frame: index)
            agc.process(&frame, seconds: Self.seconds)
        }
        #expect(agc.gain == 0)
    }
}

struct MicrophoneVolumeTests {
    @Test func boostsQuietSamples() {
        var samples: [Float] = [0.1, -0.1, 0]
        CapturePipeline.applyVolume(6, to: &samples)
        #expect(abs(samples[0] - 0.1995) < 0.001 && abs(samples[1] + 0.1995) < 0.001 && samples[2] == 0)
    }

    @Test func loudPeaksBendInsteadOfClipping() {
        var samples: [Float] = [0.9, -0.9, 0.5]
        CapturePipeline.applyVolume(6, to: &samples)
        #expect(samples[0] > 0.8 && samples[0] <= 1)
        #expect(samples[1] == -samples[0])
        // Still increasing: a louder input never comes out quieter.
        #expect(samples[2] < samples[0])
    }

    @Test func zeroLeavesSamplesAlone() {
        var samples: [Float] = [0.95, -0.3]
        CapturePipeline.applyVolume(0, to: &samples)
        #expect(samples == [0.95, -0.3])
    }
}
