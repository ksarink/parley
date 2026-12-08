import Foundation
import MumbleProto
import SwiftProtobuf

/// The two wire formats of voice packets (inside UDP datagrams and `UDPTunnel` messages).
public enum VoiceProtocol: Sendable, Equatable {
    /// Before 1.5.0: one header byte, `PacketDataStream` varints.
    case legacy
    /// 1.5.0 and later: one type byte followed by a `MumbleUDP` protobuf message.
    case protobuf

    /// The format to use with a peer, given the lower of both protocol versions.
    public init(negotiated version: ProtocolVersion) {
        self = version >= ProtocolVersion.protobufIntroduction ? .protobuf : .legacy
    }
}

/// Which way a packet travels. The legacy format only carries the sender's session from
/// server to client; in protobuf the header field means "target" one way and "context" the other.
public enum VoiceDirection: Sendable {
    case clientToServer
    case serverToClient
}

/// One Opus audio packet.
public struct AudioPacket: Sendable, Equatable {
    /// Client → server: voice target (0 = normal talking, 31 = server loopback).
    /// Server → client: context (0 = normal, 1 = shout, 2 = whisper, 3 = channel listener).
    public var targetOrContext: UInt32
    /// The session that spoke. Set by the server on packets it relays; `nil` on our own packets.
    public var senderSession: SessionID?
    /// Number of the first 10 ms frame in this packet, counted from the start of the sender's stream.
    public var frameNumber: UInt64
    public var opusData: Data
    /// Last packet of a transmission.
    public var isTerminator: Bool
    /// Linear gain the server wants applied (channel listener volume). 1 when unset.
    public var volumeAdjustment: Float

    public init(
        targetOrContext: UInt32 = 0,
        senderSession: SessionID? = nil,
        frameNumber: UInt64,
        opusData: Data,
        isTerminator: Bool = false,
        volumeAdjustment: Float = 1
    ) {
        self.targetOrContext = targetOrContext
        self.senderSession = senderSession
        self.frameNumber = frameNumber
        self.opusData = opusData
        self.isTerminator = isTerminator
        self.volumeAdjustment = volumeAdjustment
    }

    /// Voice target for normal talking.
    public static let normalTalking: UInt32 = 0
    /// Voice target that makes the server echo the audio back to us.
    public static let serverLoopback: UInt32 = 31
}

public enum VoicePacket: Sendable, Equatable {
    case audio(AudioPacket)
    /// UDP connectivity ping; the timestamp is opaque to the server.
    case ping(timestamp: UInt64)
}

/// Encodes and decodes voice packets. Pure functions; decoding never traps on bad input.
public enum VoiceCodec {
    // Legacy header types (upper 3 bits of the first byte).
    private static let legacyPing: UInt8 = 1
    private static let legacyOpus: UInt8 = 4
    /// Bit in the legacy Opus length varint marking the last packet of a transmission.
    private static let legacyTerminatorBit: UInt64 = 0x2000
    private static let legacyMaxOpusLength = 0x1FFF

    // Protobuf type bytes.
    private static let protobufAudio: UInt8 = 0
    private static let protobufPing: UInt8 = 1

    // MARK: - Encoding

    /// Encodes a packet. Opus payloads larger than the format allows are rejected (`nil`).
    public static func encode(_ packet: VoicePacket, as format: VoiceProtocol, direction: VoiceDirection) -> Data? {
        switch (packet, format) {
        case (.audio(let audio), .legacy): encodeLegacy(audio, direction: direction)
        case (.audio(let audio), .protobuf): encodeProtobuf(audio, direction: direction)
        case (.ping(let timestamp), .legacy): encodeLegacyPing(timestamp)
        case (.ping(let timestamp), .protobuf): encodeProtobufPing(timestamp)
        }
    }

    private static func encodeLegacy(_ audio: AudioPacket, direction: VoiceDirection) -> Data? {
        guard audio.opusData.count <= legacyMaxOpusLength else { return nil }
        var out: [UInt8] = []
        out.reserveCapacity(audio.opusData.count + 16)
        out.append(legacyOpus << 5 | UInt8(truncatingIfNeeded: audio.targetOrContext) & 0x1F)
        if direction == .serverToClient {
            PacketDataStream.appendVarint(UInt64(audio.senderSession ?? 0), to: &out)
        }
        PacketDataStream.appendVarint(audio.frameNumber, to: &out)
        var length = UInt64(audio.opusData.count)
        if audio.isTerminator { length |= legacyTerminatorBit }
        PacketDataStream.appendVarint(length, to: &out)
        out.append(contentsOf: audio.opusData)
        return Data(out)
    }

    private static func encodeLegacyPing(_ timestamp: UInt64) -> Data {
        var out: [UInt8] = [legacyPing << 5]
        PacketDataStream.appendVarint(timestamp, to: &out)
        return Data(out)
    }

    private static func encodeProtobuf(_ audio: AudioPacket, direction: VoiceDirection) -> Data? {
        var message = MumbleUDP_Audio()
        switch direction {
        case .clientToServer: message.target = audio.targetOrContext
        case .serverToClient: message.context = audio.targetOrContext
        }
        if let sender = audio.senderSession { message.senderSession = sender }
        message.frameNumber = audio.frameNumber
        message.opusData = audio.opusData
        message.isTerminator = audio.isTerminator
        if audio.volumeAdjustment != 1 { message.volumeAdjustment = audio.volumeAdjustment }
        return prefixed(protobufAudio, message)
    }

    private static func encodeProtobufPing(_ timestamp: UInt64) -> Data? {
        var message = MumbleUDP_Ping()
        message.timestamp = timestamp
        return prefixed(protobufPing, message)
    }

    private static func prefixed(_ type: UInt8, _ message: some SwiftProtobuf.Message) -> Data? {
        guard let body: Data = try? message.serializedBytes() else { return nil }
        var out = Data([type])
        out.append(body)
        return out
    }

    // MARK: - Decoding

    /// Decodes a packet, or returns `nil` if it is malformed or uses an unsupported codec
    /// (CELT / Speex from pre-1.2 clients).
    public static func decode(_ data: Data, as format: VoiceProtocol, direction: VoiceDirection) -> VoicePacket? {
        switch format {
        case .legacy: decodeLegacy([UInt8](data), direction: direction)
        case .protobuf: decodeProtobuf(data, direction: direction)
        }
    }

    private static func decodeLegacy(_ bytes: [UInt8], direction: VoiceDirection) -> VoicePacket? {
        var reader = ByteReader(bytes)
        guard let header = reader.byte() else { return nil }
        switch header >> 5 {
        case legacyPing:
            return reader.varint().map { .ping(timestamp: $0) }

        case legacyOpus:
            var sender: SessionID?
            if direction == .serverToClient {
                guard let session = reader.varint(), let value = SessionID(exactly: session) else { return nil }
                sender = value
            }
            guard let frameNumber = reader.varint(), let length = reader.varint() else { return nil }
            let opusLength = Int(length & UInt64(legacyMaxOpusLength))
            guard let opus = reader.bytes(opusLength) else { return nil }
            // Anything after the payload is positional audio data, which we don't use.
            return .audio(AudioPacket(
                targetOrContext: UInt32(header & 0x1F),
                senderSession: sender,
                frameNumber: frameNumber,
                opusData: Data(opus),
                isTerminator: length & legacyTerminatorBit != 0
            ))

        default:
            return nil // CELT alpha/beta, Speex
        }
    }

    private static func decodeProtobuf(_ data: Data, direction: VoiceDirection) -> VoicePacket? {
        guard let type = data.first else { return nil }
        let body = data.dropFirst()
        switch type {
        case protobufAudio:
            guard let message = try? MumbleUDP_Audio(serializedBytes: body) else { return nil }
            let header: UInt32 = switch message.header {
            case .target(let target): target
            case .context(let context): context
            case nil: 0
            }
            return .audio(AudioPacket(
                targetOrContext: header,
                senderSession: direction == .serverToClient ? message.senderSession : nil,
                frameNumber: message.frameNumber,
                opusData: message.opusData,
                isTerminator: message.isTerminator,
                volumeAdjustment: message.volumeAdjustment == 0 ? 1 : message.volumeAdjustment
            ))

        case protobufPing:
            guard let message = try? MumbleUDP_Ping(serializedBytes: body) else { return nil }
            return .ping(timestamp: message.timestamp)

        default:
            return nil
        }
    }
}
