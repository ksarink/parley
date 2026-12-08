import Foundation
import Testing
@testable import MumbleCore

struct PacketDataStreamTests {
    private func encode(_ value: UInt64) -> [UInt8] {
        var out: [UInt8] = []
        PacketDataStream.appendVarint(value, to: &out)
        return out
    }

    private func decode(_ bytes: [UInt8]) -> UInt64? {
        var reader = ByteReader(bytes)
        return reader.varint()
    }

    /// Byte patterns per the encoding table in upstream `PacketDataStream.h`.
    @Test(arguments: [
        (UInt64(0), [0x00]),
        (0x7F, [0x7F]),
        (0x80, [0x80, 0x80]),
        (300, [0x81, 0x2C]),
        (0x3FFF, [0xBF, 0xFF]),
        (0x4000, [0xC0, 0x40, 0x00]),
        (0x1F_FFFF, [0xDF, 0xFF, 0xFF]),
        (0x20_0000, [0xE0, 0x20, 0x00, 0x00]),
        (0xFFF_FFFF, [0xEF, 0xFF, 0xFF, 0xFF]),
        (0x1000_0000, [0xF0, 0x10, 0x00, 0x00, 0x00]),
        (0xFFFF_FFFF, [0xF0, 0xFF, 0xFF, 0xFF, 0xFF]),
        (0x1_0000_0000, [0xF4, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00]),
        (UInt64(bitPattern: -1), [0xFC]),
        (UInt64(bitPattern: -4), [0xFF]),
        (UInt64(bitPattern: -5), [0xF8, 0x04]),
        (UInt64(bitPattern: -300), [0xF8, 0x81, 0x2B]),
    ] as [(UInt64, [UInt8])])
    func knownEncodings(value: UInt64, bytes: [UInt8]) {
        #expect(encode(value) == bytes)
        #expect(decode(bytes) == value)
    }

    @Test func roundTripsRandomValues() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<10_000 {
            // Spread over all magnitudes, including small negatives.
            let bits = UInt64.random(in: 0...64, using: &generator)
            var value = bits == 64 ? UInt64.random(in: .min ... .max) : UInt64.random(in: 0 ... (1 << bits))
            if Bool.random() { value = ~value }
            #expect(decode(encode(value)) == value)
        }
    }

    @Test func truncatedInputIsNil() {
        #expect(decode([]) == nil)
        #expect(decode([0x81]) == nil)
        #expect(decode([0xF0, 0x01, 0x02]) == nil)
        #expect(decode([0xF4, 0x00]) == nil)
        #expect(decode([0xF8]) == nil)
        #expect(decode([0xF8, 0xF8, 0x01]) == nil) // nested negation is not produced by encoders
    }
}

struct VoiceCodecTests {
    private let payload = Data([0xF8, 0xFF, 0xFE])

    @Test func negotiatesFormatByVersion() {
        #expect(VoiceProtocol(negotiated: ProtocolVersion(1, 4, 230)) == .legacy)
        #expect(VoiceProtocol(negotiated: ProtocolVersion(1, 5, 0)) == .protobuf)
        #expect(VoiceProtocol(negotiated: ProtocolVersion(1, 6, 1)) == .protobuf)
    }

    /// Server → client legacy Opus packet, laid out by hand from upstream `MumbleProtocol.cpp`:
    /// header (Opus << 5 | context), session, frame number, length | terminator bit, payload.
    @Test func legacyServerPacketLayout() throws {
        let bytes: [UInt8] = [0x81, 0x05, 0x81, 0x2C, 0xA0, 0x03, 0xF8, 0xFF, 0xFE]
        let expected = AudioPacket(
            targetOrContext: 1, senderSession: 5, frameNumber: 300, opusData: payload, isTerminator: true
        )
        #expect(VoiceCodec.decode(Data(bytes), as: .legacy, direction: .serverToClient) == .audio(expected))
        #expect(VoiceCodec.encode(.audio(expected), as: .legacy, direction: .serverToClient) == Data(bytes))
    }

    @Test func legacyClientPacketHasNoSession() throws {
        let packet = AudioPacket(frameNumber: 2, opusData: payload)
        let data = try #require(VoiceCodec.encode(.audio(packet), as: .legacy, direction: .clientToServer))
        #expect([UInt8](data) == [0x80, 0x02, 0x03, 0xF8, 0xFF, 0xFE])
        #expect(VoiceCodec.decode(data, as: .legacy, direction: .clientToServer) == .audio(packet))
    }

    @Test func legacyPositionalDataIsIgnored() {
        var bytes: [UInt8] = [0x80, 0x05, 0x00, 0x03, 0xF8, 0xFF, 0xFE]
        bytes += [UInt8](repeating: 0x42, count: 12) // three floats
        guard case .audio(let audio) = VoiceCodec.decode(Data(bytes), as: .legacy, direction: .serverToClient) else {
            Issue.record("not decoded")
            return
        }
        #expect(audio.opusData == payload)
        #expect(audio.senderSession == 5)
    }

    @Test func legacyOldCodecsAndTruncationAreRejected() {
        // CELT alpha, Speex, CELT beta
        for type: UInt8 in [0, 2, 3] {
            #expect(VoiceCodec.decode(Data([type << 5, 0x01, 0x00, 0x01, 0x00]), as: .legacy, direction: .serverToClient) == nil)
        }
        // Length says 3 bytes, only 2 present.
        #expect(VoiceCodec.decode(Data([0x80, 0x05, 0x00, 0x03, 0xF8, 0xFF]), as: .legacy, direction: .serverToClient) == nil)
        #expect(VoiceCodec.decode(Data(), as: .legacy, direction: .serverToClient) == nil)
    }

    @Test func legacyPing() throws {
        let data = try #require(VoiceCodec.encode(.ping(timestamp: 300), as: .legacy, direction: .clientToServer))
        #expect([UInt8](data) == [0x20, 0x81, 0x2C])
        #expect(VoiceCodec.decode(data, as: .legacy, direction: .serverToClient) == .ping(timestamp: 300))
    }

    @Test func legacyRejectsOversizedPayload() {
        let packet = AudioPacket(frameNumber: 0, opusData: Data(count: 0x2000))
        #expect(VoiceCodec.encode(.audio(packet), as: .legacy, direction: .clientToServer) == nil)
    }

    @Test func protobufRoundTrip() throws {
        let fromServer = AudioPacket(
            targetOrContext: 3, senderSession: 42, frameNumber: 123_456_789, opusData: payload,
            isTerminator: true, volumeAdjustment: 0.5
        )
        let data = try #require(VoiceCodec.encode(.audio(fromServer), as: .protobuf, direction: .serverToClient))
        #expect(data.first == 0)
        #expect(VoiceCodec.decode(data, as: .protobuf, direction: .serverToClient) == .audio(fromServer))

        let toServer = AudioPacket(targetOrContext: AudioPacket.serverLoopback, frameNumber: 8, opusData: payload)
        let encoded = try #require(VoiceCodec.encode(.audio(toServer), as: .protobuf, direction: .clientToServer))
        #expect(VoiceCodec.decode(encoded, as: .protobuf, direction: .clientToServer) == .audio(toServer))
    }

    @Test func protobufUnsetVolumeMeansUnity() throws {
        let packet = AudioPacket(senderSession: 1, frameNumber: 0, opusData: payload)
        let data = try #require(VoiceCodec.encode(.audio(packet), as: .protobuf, direction: .serverToClient))
        guard case .audio(let decoded) = VoiceCodec.decode(data, as: .protobuf, direction: .serverToClient) else {
            Issue.record("not decoded")
            return
        }
        #expect(decoded.volumeAdjustment == 1)
    }

    @Test func protobufPing() throws {
        let data = try #require(VoiceCodec.encode(.ping(timestamp: 99), as: .protobuf, direction: .clientToServer))
        #expect(data.first == 1)
        #expect(VoiceCodec.decode(data, as: .protobuf, direction: .serverToClient) == .ping(timestamp: 99))
        #expect(VoiceCodec.decode(Data([7, 1, 2]), as: .protobuf, direction: .serverToClient) == nil)
    }

    /// Garbage from the network must never crash the decoder.
    @Test func fuzzDecoding() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<20_000 {
            let count = Int.random(in: 0...64, using: &generator)
            var bytes = (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
            if !bytes.isEmpty, Bool.random() { bytes[0] = Bool.random() ? 0x80 : 0x00 } // hit the Opus / protobuf paths
            let data = Data(bytes)
            for format in [VoiceProtocol.legacy, .protobuf] {
                for direction in [VoiceDirection.serverToClient, .clientToServer] {
                    _ = VoiceCodec.decode(data, as: format, direction: direction)
                }
            }
        }
    }
}
