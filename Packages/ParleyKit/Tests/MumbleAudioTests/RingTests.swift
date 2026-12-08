import Foundation
import Testing
@testable import MumbleAudio

struct SampleRingTests {
    @Test func dropsWhatDoesNotFit() {
        let ring = SampleRing(capacity: 4)
        let input: [Float] = [1, 2, 3, 4, 5, 6]
        #expect(ring.write(input, count: 6) == 4)
        var output = [Float](repeating: 0, count: 6)
        #expect(ring.read(into: &output, count: 6) == 4)
        #expect(output[0..<4] == [1, 2, 3, 4])
        #expect(ring.isEmpty)
    }

    @Test func picksOneChannelWithStride() {
        let ring = SampleRing(capacity: 8)
        let interleaved: [Float] = [1, -1, 2, -2, 3, -3]
        #expect(ring.write(interleaved, count: 3, stride: 2) == 3)
        var output = [Float](repeating: 0, count: 3)
        ring.read(into: &output, count: 3)
        #expect(output == [1, 2, 3])
    }

    /// One producer and one consumer thread; every sample arrives once, in order.
    @Test func concurrentProducerAndConsumer() async {
        let ring = SampleRing(capacity: 257) // odd size: exercises wrap-around at every offset
        let total = 200_000
        async let produced: Void = Task.detached {
            var next = 0
            var chunk = [Float](repeating: 0, count: 61)
            while next < total {
                let n = min(chunk.count, total - next)
                for i in 0..<n { chunk[i] = Float(next + i) }
                next += ring.write(chunk, count: n)
            }
        }.value
        let consumed: Bool = await Task.detached {
            var expected = 0
            var buffer = [Float](repeating: 0, count: 97)
            while expected < total {
                let n = ring.read(into: &buffer, count: buffer.count)
                for i in 0..<n where buffer[i] != Float(expected + i) { return false }
                expected += n
            }
            return true
        }.value
        await produced
        #expect(consumed)
        #expect(ring.isEmpty)
    }
}

struct PacketRingTests {
    @Test func rejectsOversizedPayloadAndFullRing() {
        let ring = PacketRing(capacity: 2, maxPayload: 4)
        let big = [UInt8](repeating: 0, count: 5)
        let small: [UInt8] = [1, 2]
        big.withUnsafeBytes { #expect(!ring.push(.init(), payload: $0)) }
        small.withUnsafeBytes { payload in
            #expect(ring.push(.init(frameNumber: 1), payload: payload))
            #expect(ring.push(.init(frameNumber: 2), payload: payload))
            #expect(!ring.push(.init(frameNumber: 3), payload: payload))
        }
        var frames: [UInt64] = []
        while ring.pop({ header, payload in
            frames.append(header.frameNumber)
            #expect(header.length == 2 && Array(payload) == small)
        }) {}
        #expect(frames == [1, 2])
        #expect(ring.isEmpty)
    }

    @Test func concurrentPushAndPop() async {
        let ring = PacketRing(capacity: 7, maxPayload: 16)
        let total: UInt64 = 50_000
        async let produced: Void = Task.detached {
            var frame: UInt64 = 0
            while frame < total {
                let payload = (0..<Int(frame % 16)).map { UInt8(truncatingIfNeeded: frame &+ UInt64($0)) }
                if payload.withUnsafeBytes({ ring.push(.init(frameNumber: frame), payload: $0) }) { frame += 1 }
            }
        }.value
        let consumed: Bool = await Task.detached {
            var expected: UInt64 = 0
            var ok = true
            while expected < total {
                ring.pop { header, payload in
                    let want = (0..<Int(expected % 16)).map { UInt8(truncatingIfNeeded: expected &+ UInt64($0)) }
                    if header.frameNumber != expected || Array(payload) != want { ok = false }
                    expected += 1
                }
            }
            return ok
        }.value
        await produced
        #expect(consumed)
    }
}
