/// How our voice is encoded: Opus bitrate and how much audio goes into one packet.
public struct VoiceQuality: Sendable, Equatable, Codable {
    /// Opus bitrate in bits per second.
    public var bitrate: Int
    /// Audio per packet in milliseconds: 10, 20, 40 or 60. Longer packets cost less overhead but
    /// add delay.
    public var packetMilliseconds: Int

    public static let bitrateRange = 8_000...128_000
    public static let packetLengths = [10, 20, 40, 60]
    /// Desktop Mumble's default.
    public static let standard = VoiceQuality(bitrate: 40_000, packetMilliseconds: 20)

    public init(bitrate: Int, packetMilliseconds: Int) {
        self.bitrate = bitrate
        self.packetMilliseconds = packetMilliseconds
    }

    /// Within the supported bitrates and packet lengths (the nearest one).
    public var valid: VoiceQuality {
        let length = Self.packetLengths.min { abs($0 - packetMilliseconds) < abs($1 - packetMilliseconds) } ?? 20
        return VoiceQuality(
            bitrate: min(max(bitrate, Self.bitrateRange.lowerBound), Self.bitrateRange.upperBound),
            packetMilliseconds: length
        )
    }

    public var packetsPerSecond: Int { 1000 / packetMilliseconds }

    /// Bits per second the packets' headers add: IP, UDP, encryption, Mumble's header and
    /// varints, about 40 bytes a packet. Servers count these towards their limit.
    public var overhead: Int { packetsPerSecond * Self.bytesOverheadPerPacket * 8 }

    /// What sending costs on the network, as servers measure it.
    public var networkBitrate: Int { bitrate + overhead }

    /// This quality, with the bitrate lowered so it fits a server's bandwidth limit (which
    /// includes the overhead). Never below the lowest supported bitrate.
    public func fitting(maxBandwidth: Int?) -> VoiceQuality {
        var fitted = valid
        if let maxBandwidth {
            fitted.bitrate = max(Self.bitrateRange.lowerBound, min(fitted.bitrate, maxBandwidth - fitted.overhead))
        }
        return fitted
    }

    static let bytesOverheadPerPacket = 40
}
