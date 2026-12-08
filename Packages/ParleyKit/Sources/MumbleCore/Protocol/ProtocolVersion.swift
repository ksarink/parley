/// A Mumble protocol version.
///
/// Mumble announces versions in two encodings (see upstream `src/Version.h`):
/// - v1 (legacy, `UInt32`): `major << 16 | minor << 8 | patch`
/// - v2 (`UInt64`):        `major << 48 | minor << 32 | patch << 16`
public struct ProtocolVersion: Sendable, Hashable, Comparable, CustomStringConvertible {
    public var major: UInt16
    public var minor: UInt16
    public var patch: UInt16

    public init(_ major: UInt16, _ minor: UInt16, _ patch: UInt16) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// Servers at or above this version use protobuf-encoded UDP voice packets (`MumbleUDP.proto`).
    public static let protobufIntroduction = ProtocolVersion(1, 5, 0)

    /// The version this client announces.
    public static let client = ProtocolVersion(1, 5, 0)

    // MARK: v2

    public init(v2 value: UInt64) {
        self.init(
            UInt16(truncatingIfNeeded: value >> 48),
            UInt16(truncatingIfNeeded: value >> 32),
            UInt16(truncatingIfNeeded: value >> 16)
        )
    }

    public var v2: UInt64 {
        UInt64(major) << 48 | UInt64(minor) << 32 | UInt64(patch) << 16
    }

    // MARK: v1 (legacy)

    public init(v1 value: UInt32) {
        self.init(
            UInt16(truncatingIfNeeded: value >> 16),
            UInt16(truncatingIfNeeded: (value >> 8) & 0xFF),
            UInt16(truncatingIfNeeded: value & 0xFF)
        )
    }

    /// Legacy encoding. Minor and patch saturate at 255, as upstream does.
    public var v1: UInt32 {
        UInt32(major) << 16 | UInt32(min(minor, 0xFF)) << 8 | UInt32(min(patch, 0xFF))
    }

    // MARK: -

    public var usesProtobufVoice: Bool { self >= .protobufIntroduction }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.v2 < rhs.v2 }

    public var description: String { "\(major).\(minor).\(patch)" }
}
