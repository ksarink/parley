import Foundation
import Synchronization
import Testing
@testable import MumbleAudio

struct VoiceQualityTests {
    @Test func networkBitrateAddsPacketOverhead() {
        // 50 packets/s × 40 bytes × 8 = 16 kbit/s on top of the bitrate.
        #expect(VoiceQuality.standard.networkBitrate == 56_000)
        #expect(VoiceQuality(bitrate: 128_000, packetMilliseconds: 10).networkBitrate == 160_000)
        #expect(VoiceQuality(bitrate: 8_000, packetMilliseconds: 60).overhead == 16 * 40 * 8)
    }

    @Test func fitsTheServerLimit() {
        let high = VoiceQuality(bitrate: 96_000, packetMilliseconds: 10)
        #expect(high.fitting(maxBandwidth: nil) == high)
        #expect(high.fitting(maxBandwidth: 558_000) == high)
        // 72 kbit/s minus 32 kbit/s overhead for 100 packets/s.
        #expect(high.fitting(maxBandwidth: 72_000).bitrate == 40_000)
        #expect(high.fitting(maxBandwidth: 72_000).packetMilliseconds == 10)
        // Never below the lowest bitrate, even if the limit is lower than the overhead.
        #expect(high.fitting(maxBandwidth: 10_000).bitrate == 8_000)
    }

    @Test func clampsToSupportedValues() {
        #expect(VoiceQuality(bitrate: 500_000, packetMilliseconds: 30).valid == VoiceQuality(bitrate: 128_000, packetMilliseconds: 20))
        #expect(VoiceQuality(bitrate: 1_000, packetMilliseconds: 100).valid == VoiceQuality(bitrate: 8_000, packetMilliseconds: 60))
    }

    @Test func captureSendsPacketsOfTheChosenLength() async throws {
        let pipeline = try CapturePipeline()
        let packets = Mutex<[EncodedVoice]>([])
        pipeline.setQuality(VoiceQuality(bitrate: 64_000, packetMilliseconds: 60))
        pipeline.setPacketHandler { packet in packets.withLock { $0.append(packet) } }
        pipeline.usesAutomaticGain = false
        pipeline.isTransmitting = true
        pipeline.start(inputSampleRate: 48_000)
        defer { pipeline.stop() }

        // 300 ms of a sine: five 60 ms packets.
        let sine = (0..<14_400).map { 0.3 * sin(2 * .pi * 440 * Float($0) / 48_000) }
        _ = sine.withUnsafeBufferPointer { buffer in
            buffer.baseAddress.map { pipeline.ring.write($0, count: buffer.count) }
        }
        for _ in 0..<200 where packets.withLock({ $0.count }) < 5 {
            try await Task.sleep(for: .milliseconds(10))
        }

        let sent = packets.withLock { $0 }
        try #require(sent.count == 5)
        // Frame numbers count 10 ms frames: 6 per packet.
        #expect(zip(sent, sent.dropFirst()).allSatisfy { $1.frameNumber - $0.frameNumber == 6 })
        let decoder = try OpusDecoder()
        var output = [Float](repeating: 0, count: 5_760)
        let samples = try output.withUnsafeMutableBufferPointer { try decoder.decode(Array(sent[0].opus), into: $0) }
        #expect(samples == 2_880)
    }
}
