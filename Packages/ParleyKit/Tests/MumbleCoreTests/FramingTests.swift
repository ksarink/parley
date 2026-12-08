import Foundation
import MumbleProto
import Testing
@testable import MumbleCore

struct FramingTests {
    @Test func headerLayout() {
        let frame = Frame(type: 0x0102, payload: Data([0xAA, 0xBB, 0xCC]))
        #expect([UInt8](frame.encoded) == [0x01, 0x02, 0x00, 0x00, 0x00, 0x03, 0xAA, 0xBB, 0xCC])
    }

    @Test func emptyPayload() throws {
        var decoder = FrameDecoder()
        let frames = try decoder.decode(Frame(type: 3, payload: Data()).encoded)
        #expect(frames == [Frame(type: 3, payload: Data())])
    }

    @Test func multipleFramesInOneChunk() throws {
        let input = (0..<5).map { Frame(type: UInt16($0), payload: Data(repeating: UInt8($0), count: $0 * 10)) }
        var decoder = FrameDecoder()
        let output = try decoder.decode(input.reduce(into: Data()) { $0.append($1.encoded) })
        #expect(output == input)
        #expect(decoder.bufferedByteCount == 0)
    }

    @Test func byteByByte() throws {
        let input = [Frame(type: 7, payload: Data("hello".utf8)), Frame(type: 9, payload: Data("world!".utf8))]
        var decoder = FrameDecoder()
        var output: [Frame] = []
        for byte in input.reduce(into: Data(), { $0.append($1.encoded) }) {
            output += try decoder.decode(Data([byte]))
        }
        #expect(output == input)
    }

    @Test func randomChunkingPreservesFrames() throws {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let input = (0..<Int.random(in: 1...8, using: &rng)).map { _ in
                Frame(
                    type: UInt16.random(in: 0...30, using: &rng),
                    payload: Data((0..<Int.random(in: 0...300, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
                )
            }
            let stream = input.reduce(into: Data()) { $0.append($1.encoded) }
            var decoder = FrameDecoder()
            var output: [Frame] = []
            var offset = 0
            while offset < stream.count {
                let end = min(stream.count, offset + Int.random(in: 1...64, using: &rng))
                output += try decoder.decode(stream[offset..<end])
                offset = end
            }
            #expect(output == input)
        }
    }

    @Test func rejectsOversizedFrame() {
        var decoder = FrameDecoder(maxPayloadSize: 100)
        #expect(throws: FramingError.frameTooLarge(101)) {
            try decoder.decode(Data([0, 1, 0, 0, 0, 101]))
        }
    }

    /// Garbage must never crash the decoder or make it buffer unbounded data.
    @Test func garbageInputNeverCrashes() {
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<1_000 {
            var decoder = FrameDecoder(maxPayloadSize: 4096)
            let garbage = Data((0..<Int.random(in: 0...512, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) })
            _ = try? decoder.decode(garbage)
            #expect(decoder.bufferedByteCount <= 4096 + Frame.headerSize)
        }
    }

    @Test func protobufMessageFrame() throws {
        var ping = MumbleProto_Ping()
        ping.timestamp = 123_456
        let frame = try Frame(.ping, ping)
        var decoder = FrameDecoder()
        let decoded = try #require(try decoder.decode(frame.encoded).first)
        #expect(decoded.messageType == .ping)
        #expect(try MumbleProto_Ping(serializedBytes: decoded.payload).timestamp == 123_456)
    }
}
