import Foundation
import MumbleProto

public struct ServerAddress: Sendable, Hashable, Codable {
    public var host: String
    public var port: UInt16

    public static let defaultPort: UInt16 = 64738

    public init(host: String, port: UInt16 = ServerAddress.defaultPort) {
        self.host = host
        self.port = port
    }
}

public struct SessionConfiguration: Sendable {
    public var address: ServerAddress
    public var username: String
    public var password: String
    public var accessTokens: [String]
    public var identity: ClientIdentity?
    public var trust: any ServerTrustEvaluating
    /// Receives every audio packet from the server: from the session's executor (TCP) or the
    /// UDP socket's queue, possibly concurrently while the route changes. Must be thread-safe
    /// and return quickly (hand the packet to the playback side and return).
    public var voiceHandler: (@Sendable (AudioPacket) -> Void)?
    /// Send voice over UDP when it works. Off: voice always goes through the TCP tunnel.
    public var allowsUDP: Bool

    public init(
        address: ServerAddress,
        username: String,
        password: String = "",
        accessTokens: [String] = [],
        identity: ClientIdentity?,
        trust: any ServerTrustEvaluating,
        voiceHandler: (@Sendable (AudioPacket) -> Void)? = nil,
        allowsUDP: Bool = true
    ) {
        self.address = address
        self.username = username
        self.password = password
        self.accessTokens = accessTokens
        self.identity = identity
        self.trust = trust
        self.voiceHandler = voiceHandler
        self.allowsUDP = allowsUDP
    }
}

public enum SessionState: Sendable, Equatable {
    case idle
    case connecting
    /// TLS is up; waiting for the server to finish sending its state.
    case synchronizing
    case connected
    case disconnected(DisconnectReason)

    public var isActive: Bool {
        switch self {
        case .connecting, .synchronizing, .connected: true
        case .idle, .disconnected: false
        }
    }
}

public enum DisconnectReason: Sendable, Equatable, CustomStringConvertible {
    case userRequested
    case rejected(RejectReason, message: String)
    case untrustedCertificate(ServerCertificateInfo)
    case kicked(by: String?, reason: String, banned: Bool)
    case connectionFailed(String)
    case closedByServer
    case timedOut
    case protocolError(String)

    public var description: String {
        switch self {
        case .userRequested: "Disconnected."
        case .rejected(let reason, let message): message.isEmpty ? reason.description : message
        case .untrustedCertificate: "The server's certificate is not trusted."
        case .kicked(let actor, let reason, let banned):
            "\(banned ? "Banned" : "Kicked")\(actor.map { " by \($0)" } ?? "")\(reason.isEmpty ? "" : ": \(reason)")"
        case .connectionFailed(let message): message
        case .closedByServer: "The server closed the connection."
        case .timedOut: "The connection timed out."
        case .protocolError(let message): "Protocol error: \(message)"
        }
    }
}

public enum RejectReason: Sendable, Equatable, CustomStringConvertible {
    case wrongVersion, invalidUsername, wrongUserPassword, wrongServerPassword, usernameInUse
    case serverFull, noCertificate, authenticatorFail, noNewConnections, other

    init(_ type: MumbleProto_Reject.RejectType) {
        self = switch type {
        case .wrongVersion: .wrongVersion
        case .invalidUsername: .invalidUsername
        case .wrongUserPw: .wrongUserPassword
        case .wrongServerPw: .wrongServerPassword
        case .usernameInUse: .usernameInUse
        case .serverFull: .serverFull
        case .noCertificate: .noCertificate
        case .authenticatorFail: .authenticatorFail
        case .noNewConnections: .noNewConnections
        case .none: .other
        }
    }

    public var description: String {
        switch self {
        case .wrongVersion: "The server does not support this client version."
        case .invalidUsername: "The username is not valid on this server."
        case .wrongUserPassword: "Wrong password for this registered user."
        case .wrongServerPassword: "Wrong server password."
        case .usernameInUse: "This username is already in use."
        case .serverFull: "The server is full."
        case .noCertificate: "The server requires a client certificate."
        case .authenticatorFail: "Authentication failed."
        case .noNewConnections: "The server does not accept new connections."
        case .other: "The server rejected the connection."
        }
    }
}

/// Static information about the connected server.
public struct ServerInfo: Sendable, Equatable {
    public var version: ProtocolVersion?
    public var release: String = ""
    public var os: String = ""
    public var welcomeText: String = ""
    /// Bits per second each client may use for voice.
    public var maxBandwidth: UInt32?
    public var maxUsers: UInt32?
    public var allowsHTML = true
    public var messageLength: UInt32?
    /// Largest message with an image (and largest avatar) in bytes; 0 or nil: no limit known.
    public var imageMessageLength: UInt32?
    /// Negotiated TLS version and cipher suite, e.g. "TLS 1.3, TLS_AES_256_GCM_SHA384".
    public var tls: String = ""
    /// Whether the server lets everyone use Opus. False when someone connected with a client
    /// from before 2013 without Opus: other clients may then send old CELT audio, which
    /// Parley (like desktop Mumble 1.5+) can't play.
    public var usesOpus = true
    /// The server's TLS certificate.
    public var certificate: ServerCertificateDetails?

    public init() {}
}

public struct ChatMessage: Sendable, Equatable, Identifiable {
    public let id = UUID()
    public let date: Date
    /// Sender session, `nil` for server messages.
    public let sender: SessionID?
    public let senderName: String
    public let channelIDs: [ChannelID]
    public let isPrivate: Bool
    /// Sent to a channel and its subchannels.
    public let isTree: Bool
    /// For private messages we sent: who to.
    public let recipients: [SessionID]
    /// HTML as sent by the server/client. The UI must sanitise before rendering.
    public let html: String

    public init(
        date: Date, sender: SessionID?, senderName: String, channelIDs: [ChannelID], isPrivate: Bool,
        isTree: Bool = false, recipients: [SessionID] = [], html: String
    ) {
        self.date = date
        self.sender = sender
        self.senderName = senderName
        self.channelIDs = channelIDs
        self.isPrivate = isPrivate
        self.isTree = isTree
        self.recipients = recipients
        self.html = html
    }
}

/// UDP voice encryption parameters from the server's last full `CryptSetup`.
public struct CryptParameters: Sendable, Equatable {
    public var key: Data
    public var clientNonce: Data
    public var serverNonce: Data
}

public enum SessionEvent: Sendable {
    case state(SessionState)
    case model(ServerModel)
    case serverInfo(ServerInfo)
    case textMessage(ChatMessage)
    case permissionDenied(String)
    case userStatistics(UserStatistics)
    /// The server won't give this user's statistics: we may not enter their channel.
    case userStatisticsDenied(SessionID)
    /// Round-trip time of the TCP control connection.
    case latency(Duration)
    /// Voice moved between UDP and the TCP tunnel.
    case voiceRoute(VoiceRoute)
}
