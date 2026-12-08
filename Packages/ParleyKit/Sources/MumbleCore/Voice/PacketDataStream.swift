// Ported from Mumble's PacketDataStream.h.
// Copyright The Mumble Developers. BSD 3-Clause License; see Protos/LICENSE.

/// Mumble's own variable-length integer encoding, used by the legacy (< 1.5) voice packet
/// format. This is **not** the protobuf varint: the length is given by the prefix bits of the
/// first byte, big-endian payload. Ported from `PacketDataStream.h` in upstream Mumble.
///
/// | Prefix      | Payload                    |
/// |-------------|----------------------------|
/// | `0xxxxxxx`  | 7-bit value                |
/// | `10xxxxxx`  | 14-bit value (+1 byte)     |
/// | `110xxxxx`  | 21-bit value (+2 bytes)    |
/// | `1110xxxx`  | 28-bit value (+3 bytes)    |
/// | `111100__`  | 32-bit value (+4 bytes)    |
/// | `111101__`  | 64-bit value (+8 bytes)    |
/// | `111110__`  | negative recursive varint  |
/// | `111111xx`  | negative 2-bit value (-1…-4) |
enum PacketDataStream {
    static func appendVarint(_ value: UInt64, to out: inout [UInt8]) {
        var value = value
        // Small negative numbers (as two's complement) get a compact encoding.
        if value & 0x8000_0000_0000_0000 != 0, ~value < 0x1_0000_0000 {
            value = ~value
            if value <= 0x3 {
                out.append(0xFC | UInt8(value))
                return
            }
            out.append(0xF8)
        }
        switch value {
        case ..<0x80:
            out.append(UInt8(value))
        case ..<0x4000:
            out.append(UInt8(value >> 8) | 0x80)
            out.append(UInt8(truncatingIfNeeded: value))
        case ..<0x20_0000:
            out.append(UInt8(value >> 16) | 0xC0)
            out.append(UInt8(truncatingIfNeeded: value >> 8))
            out.append(UInt8(truncatingIfNeeded: value))
        case ..<0x1000_0000:
            out.append(UInt8(value >> 24) | 0xE0)
            out.append(UInt8(truncatingIfNeeded: value >> 16))
            out.append(UInt8(truncatingIfNeeded: value >> 8))
            out.append(UInt8(truncatingIfNeeded: value))
        case ..<0x1_0000_0000:
            out.append(0xF0)
            appendBigEndian(value, byteCount: 4, to: &out)
        default:
            out.append(0xF4)
            appendBigEndian(value, byteCount: 8, to: &out)
        }
    }

    private static func appendBigEndian(_ value: UInt64, byteCount: Int, to out: inout [UInt8]) {
        for shift in stride(from: (byteCount - 1) * 8, through: 0, by: -8) {
            out.append(UInt8(truncatingIfNeeded: value >> UInt64(shift)))
        }
    }
}

/// Bounds-checked reader over a byte buffer. Every read returns `nil` instead of trapping
/// when the input is truncated or malformed — packets come from the network.
struct ByteReader {
    private let bytes: [UInt8]
    private(set) var position = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    var remaining: Int { bytes.count - position }
    var isAtEnd: Bool { position >= bytes.count }

    mutating func byte() -> UInt8? {
        guard position < bytes.count else { return nil }
        defer { position += 1 }
        return bytes[position]
    }

    mutating func bytes(_ count: Int) -> ArraySlice<UInt8>? {
        guard count >= 0, count <= remaining else { return nil }
        defer { position += count }
        return bytes[position..<position + count]
    }

    mutating func rest() -> ArraySlice<UInt8> {
        defer { position = bytes.count }
        return bytes[position...]
    }

    /// Reads a `PacketDataStream` varint.
    mutating func varint() -> UInt64? {
        varint(depth: 0)
    }

    private mutating func varint(depth: Int) -> UInt64? {
        guard let first = byte() else { return nil }
        let lead = UInt64(first)
        if first & 0x80 == 0x00 { return lead & 0x7F }
        if first & 0xC0 == 0x80 { return bigEndian(prefix: lead & 0x3F, extraBytes: 1) }
        if first & 0xF0 == 0xF0 {
            switch first & 0xFC {
            case 0xF0: return bigEndian(prefix: 0, extraBytes: 4)
            case 0xF4: return bigEndian(prefix: 0, extraBytes: 8)
            case 0xF8:
                // Upstream allows arbitrary nesting; one level is all a valid encoder produces.
                guard depth == 0, let inner = varint(depth: depth + 1) else { return nil }
                return ~inner
            default: return ~(lead & 0x03) // 0xFC
            }
        }
        if first & 0xF0 == 0xE0 { return bigEndian(prefix: lead & 0x0F, extraBytes: 3) }
        if first & 0xE0 == 0xC0 { return bigEndian(prefix: lead & 0x1F, extraBytes: 2) }
        return nil // unreachable: all prefixes are covered above
    }

    private mutating func bigEndian(prefix: UInt64, extraBytes: Int) -> UInt64? {
        guard let tail = bytes(extraBytes) else { return nil }
        return tail.reduce(prefix) { $0 << 8 | UInt64($1) }
    }
}
