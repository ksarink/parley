import Foundation
import MumbleProto

/// What the server knows about a user's connection (`UserStats`). Some fields (address,
/// certificate details) are only sent to admins or about yourself.
public struct UserStatistics: Sendable, Equatable {
    public struct Packets: Sendable, Equatable {
        public var good: UInt32 = 0
        public var late: UInt32 = 0
        public var lost: UInt32 = 0
        public var resync: UInt32 = 0

        /// Lost and late as a share of all packets, 0…1; nil without packets.
        public var lossRate: Double? {
            let total = Double(good) + Double(late) + Double(lost)
            return total > 0 ? (Double(lost) + Double(late)) / total : nil
        }
    }

    public let session: SessionID
    public var version: ProtocolVersion?
    public var release = ""
    public var os = ""
    public var osVersion = ""
    public var onlineSeconds: UInt32?
    public var idleSeconds: UInt32?
    /// Milliseconds.
    public var tcpPing: Float?
    public var udpPing: Float?
    public var tcpPackets: UInt32 = 0
    public var udpPackets: UInt32 = 0
    /// Bits per second the client uses for voice.
    public var bandwidth: UInt32?
    public var address: String?
    public var strongCertificate: Bool?
    public var usesOpus: Bool?
    public var fromClient: Packets?
    public var fromServer: Packets?

    init(_ message: MumbleProto_UserStats) {
        session = message.session
        if message.hasVersion {
            let version = message.version
            if version.hasVersionV2 {
                self.version = ProtocolVersion(v2: version.versionV2)
            } else if version.hasVersionV1 {
                self.version = ProtocolVersion(v1: version.versionV1)
            }
            release = version.release
            os = version.os
            osVersion = version.osVersion
        }
        if message.hasOnlinesecs { onlineSeconds = message.onlinesecs }
        if message.hasIdlesecs { idleSeconds = message.idlesecs }
        if message.hasTcpPingAvg, message.tcpPackets > 0 { tcpPing = message.tcpPingAvg }
        if message.hasUdpPingAvg, message.udpPackets > 0 { udpPing = message.udpPingAvg }
        tcpPackets = message.tcpPackets
        udpPackets = message.udpPackets
        // The server sends bytes per second (upstream Mumble shows it as bandwidth / 125 kbit/s).
        if message.hasBandwidth { bandwidth = UInt32(clamping: UInt64(message.bandwidth) * 8) }
        if message.hasAddress { address = Self.describeAddress(message.address) }
        if message.hasStrongCertificate { strongCertificate = message.strongCertificate }
        if message.hasOpus { usesOpus = message.opus }
        if message.hasFromClient { fromClient = Packets(message.fromClient) }
        if message.hasFromServer { fromServer = Packets(message.fromServer) }
    }

    /// 16 bytes, IPv4 mapped into IPv6 (`::ffff:a.b.c.d`) as the server sends it.
    static func describeAddress(_ data: Data) -> String? {
        let bytes = [UInt8](data)
        guard bytes.count == 16 else { return nil }
        if bytes[0..<10].allSatisfy({ $0 == 0 }), bytes[10] == 0xFF, bytes[11] == 0xFF {
            return bytes[12...].map(String.init).joined(separator: ".")
        }
        return stride(from: 0, to: 16, by: 2)
            .map { String(UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]), radix: 16) }
            .joined(separator: ":")
    }
}

extension UserStatistics.Packets {
    init(_ stats: MumbleProto_UserStats.Stats) {
        good = stats.good
        late = stats.late
        lost = stats.lost
        resync = stats.resync
    }
}
