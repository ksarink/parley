import Foundation
import SwiftProtobuf

/// One control-channel message: `[UInt16 BE type][UInt32 BE length][payload]`.
///
/// The type is kept raw so that unknown (newer) message types can be skipped instead of
/// treated as errors.
public struct Frame: Sendable, Equatable {
    public var type: UInt16
    public var payload: Data

    public init(type: UInt16, payload: Data) {
        self.type = type
        self.payload = payload
    }

    public init(_ type: MessageType, _ message: some SwiftProtobuf.Message) throws {
        self.init(type: type.rawValue, payload: try message.serializedData())
    }

    public var messageType: MessageType? { MessageType(rawValue: type) }

    public static let headerSize = 6

    /// Wire encoding of this frame.
    public var encoded: Data {
        var out = Data(capacity: Self.headerSize + payload.count)
        out.append(UInt8(truncatingIfNeeded: type >> 8))
        out.append(UInt8(truncatingIfNeeded: type))
        let length = UInt32(payload.count)
        out.append(UInt8(truncatingIfNeeded: length >> 24))
        out.append(UInt8(truncatingIfNeeded: length >> 16))
        out.append(UInt8(truncatingIfNeeded: length >> 8))
        out.append(UInt8(truncatingIfNeeded: length))
        out.append(payload)
        return out
    }
}

public enum FramingError: Error, Equatable {
    /// The peer announced a frame larger than we are willing to buffer.
    case frameTooLarge(UInt32)
}

/// Incremental decoder for the control-channel byte stream.
///
/// Feed it whatever chunks the socket delivers; it returns complete frames and keeps
/// partial data for the next call. Never trusts the length field beyond `maxPayloadSize`.
public struct FrameDecoder: Sendable {
    /// Upstream servers cap messages well below this (images in text messages are the largest).
    public static let defaultMaxPayloadSize: UInt32 = 8 * 1024 * 1024

    public let maxPayloadSize: UInt32
    private var buffer = Data()

    public init(maxPayloadSize: UInt32 = FrameDecoder.defaultMaxPayloadSize) {
        self.maxPayloadSize = maxPayloadSize
    }

    /// Number of bytes buffered but not yet returned as frames.
    public var bufferedByteCount: Int { buffer.count }

    /// Appends `bytes` and returns all frames that are now complete, in order.
    public mutating func decode(_ bytes: Data) throws(FramingError) -> [Frame] {
        buffer.append(bytes)
        var frames: [Frame] = []
        var offset = buffer.startIndex

        while buffer.endIndex - offset >= Frame.headerSize {
            let type = UInt16(buffer[offset]) << 8 | UInt16(buffer[offset + 1])
            let length = UInt32(buffer[offset + 2]) << 24 | UInt32(buffer[offset + 3]) << 16
                | UInt32(buffer[offset + 4]) << 8 | UInt32(buffer[offset + 5])
            guard length <= maxPayloadSize else { throw .frameTooLarge(length) }

            let payloadStart = offset + Frame.headerSize
            let payloadEnd = payloadStart + Int(length)
            guard payloadEnd <= buffer.endIndex else { break }

            frames.append(Frame(type: type, payload: Data(buffer[payloadStart..<payloadEnd])))
            offset = payloadEnd
        }

        // Drop consumed bytes; rebase so indices start at 0 again.
        buffer = Data(buffer[offset...])
        return frames
    }
}
