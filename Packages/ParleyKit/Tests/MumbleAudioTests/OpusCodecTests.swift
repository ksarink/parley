import CSpeexJitter
import Foundation
import Testing
@testable import MumbleAudio

struct OpusCodecTests {
    /// 20 ms of a 440 Hz sine at 48 kHz.
    private func sine(samples: Int = 960) -> [Float] {
        (0..<samples).map { 0.5 * sin(2 * .pi * 440 * Float($0) / 48_000) }
    }

    @Test func encodeDecodeRoundTrip() throws {
        let encoder = try OpusEncoder(bitrate: 40_000)
        let decoder = try OpusDecoder()
        var output = [Float](repeating: 0, count: 960)

        // Let the codec settle for a few packets, then check the decoded signal has energy.
        var decodedSamples = 0
        for _ in 0..<5 {
            let packet = try encoder.encode(sine())
            #expect(!packet.isEmpty && packet.count < 400)
            #expect(OpusDecoder.sampleCount(of: packet) == 960)
            decodedSamples = try output.withUnsafeMutableBufferPointer { try decoder.decode(packet, into: $0) }
        }
        #expect(decodedSamples == 960)
        let rms = sqrt(output.map { $0 * $0 }.reduce(0, +) / Float(output.count))
        #expect(rms > 0.2) // input sine RMS ≈ 0.354
    }

    @Test func packetLossConcealment() throws {
        let decoder = try OpusDecoder()
        var output = [Float](repeating: 0, count: 960)
        let n = try output.withUnsafeMutableBufferPointer { try decoder.decode(nil, into: $0) }
        #expect(n > 0)
    }

    @Test func invalidFrameSizeThrows() throws {
        let encoder = try OpusEncoder()
        #expect(throws: OpusError.self) { try encoder.encode([Float](repeating: 0, count: 123)) }
    }

    @Test func speexJitterBufferIsLinked() {
        let jitter = jitter_buffer_init(Int32(OpusFormat.samplesPerFrame))
        #expect(jitter != nil)
        jitter_buffer_destroy(jitter)
    }
}
