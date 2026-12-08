import Foundation
import MumbleProto

public typealias ChannelID = UInt32
public typealias SessionID = UInt32

public struct Channel: Identifiable, Sendable, Equatable {
    public let id: ChannelID
    /// `nil` only for the root channel (id 0).
    public var parentID: ChannelID?
    public var name: String
    public var position: Int32 = 0
    public var description: String = ""
    public var isTemporary = false
    public var links: Set<ChannelID> = []
    public var maxUsers: UInt32 = 0
    public var isEnterRestricted = false
    public var canEnter = true

    public init(id: ChannelID, parentID: ChannelID?, name: String) {
        self.id = id
        self.parentID = parentID
        self.name = name
    }
}

public struct User: Identifiable, Sendable, Equatable {
    /// Session id: unique per connection, reused after disconnect.
    public let id: SessionID
    /// Registered user id, `nil` for unregistered users.
    public var userID: UInt32?
    public var name: String
    public var channelID: ChannelID = 0
    public var isMuted = false
    public var isDeafened = false
    public var isSuppressed = false
    public var isSelfMuted = false
    public var isSelfDeafened = false
    public var isPrioritySpeaker = false
    public var isRecording = false
    public var comment: String = ""
    public var certificateHash: String = ""

    public init(id: SessionID, name: String) {
        self.id = id
        self.name = name
    }

    /// Effectively cannot be heard by others.
    public var isSilenced: Bool { isMuted || isSuppressed || isSelfMuted }
}

/// The server's channel/user state as seen by this client.
///
/// A pure value type: the session feeds it protocol messages; the UI reads snapshots.
/// Updates are partial: a message only carries the fields that changed.
public struct ServerModel: Sendable, Equatable {
    public private(set) var channels: [ChannelID: Channel] = [:]
    public private(set) var users: [SessionID: User] = [:]
    /// Our own session id, known after `ServerSync`.
    public var ownSession: SessionID?

    public init() {}

    public static let rootChannelID: ChannelID = 0

    public var ownUser: User? { ownSession.flatMap { users[$0] } }

    // MARK: Applying messages

    public mutating func apply(_ message: MumbleProto_ChannelState) {
        guard message.hasChannelID else { return }
        let id = message.channelID
        var channel = channels[id]
            ?? Channel(id: id, parentID: id == Self.rootChannelID ? nil : Self.rootChannelID, name: "")

        if message.hasParent, id != Self.rootChannelID, message.parent != id { channel.parentID = message.parent }
        if message.hasName { channel.name = message.name }
        if message.hasDescription_p { channel.description = message.description_p }
        if message.hasTemporary { channel.isTemporary = message.temporary }
        if message.hasPosition { channel.position = message.position }
        if message.hasMaxUsers { channel.maxUsers = message.maxUsers }
        if message.hasIsEnterRestricted { channel.isEnterRestricted = message.isEnterRestricted }
        if message.hasCanEnter { channel.canEnter = message.canEnter }
        // `links` replaces the full set; `linksAdd` / `linksRemove` are deltas.
        if !message.links.isEmpty { channel.links = Set(message.links) }
        channel.links.formUnion(message.linksAdd)
        channel.links.subtract(message.linksRemove)

        channels[id] = channel
    }

    public mutating func apply(_ message: MumbleProto_ChannelRemove) {
        removeChannel(message.channelID)
    }

    public mutating func apply(_ message: MumbleProto_UserState) {
        guard message.hasSession else { return }
        let id = message.session
        var user = users[id] ?? User(id: id, name: "")

        if message.hasName { user.name = message.name }
        if message.hasUserID { user.userID = message.userID }
        if message.hasChannelID { user.channelID = message.channelID }
        user.applyMuteState(message)
        if message.hasPrioritySpeaker { user.isPrioritySpeaker = message.prioritySpeaker }
        if message.hasRecording { user.isRecording = message.recording }
        if message.hasComment { user.comment = message.comment }
        if message.hasHash { user.certificateHash = message.hash }

        users[id] = user
    }

    public mutating func apply(_ message: MumbleProto_UserRemove) {
        users[message.session] = nil
    }

    // MARK: Queries

    /// Direct sub-channels, in display order (position, then name).
    public func subchannels(of id: ChannelID) -> [Channel] {
        channels.values
            .filter { $0.parentID == id && $0.id != id }
            .sorted { ($0.position, $0.name.lowercased(), $0.id) < ($1.position, $1.name.lowercased(), $1.id) }
    }

    /// Users in a channel, sorted by name.
    public func users(in id: ChannelID) -> [User] {
        users.values
            .filter { $0.channelID == id }
            .sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
    }

    // MARK: Private

    private mutating func removeChannel(_ id: ChannelID) {
        guard id != Self.rootChannelID, channels[id] != nil else { return }
        // Servers remove children first, but don't rely on it: never leave orphans behind.
        for child in channels.values where child.parentID == id {
            removeChannel(child.id)
        }
        channels[id] = nil
        for other in channels.keys {
            channels[other]?.links.remove(id)
        }
    }
}

private extension User {
    /// Deafened implies muted, and unmuting undeafens, as in desktop Mumble's `ClientUser`.
    /// Servers rely on this: users already deafened when we join arrive with only the deaf flag.
    mutating func applyMuteState(_ message: MumbleProto_UserState) {
        if message.hasMute {
            isMuted = message.mute
            if !message.mute { isDeafened = false }
        }
        if message.hasDeaf {
            isDeafened = message.deaf
            if message.deaf { isMuted = true }
        }
        if message.hasSuppress { isSuppressed = message.suppress }
        if message.hasSelfMute {
            isSelfMuted = message.selfMute
            if !message.selfMute { isSelfDeafened = false }
        }
        if message.hasSelfDeaf {
            isSelfDeafened = message.selfDeaf
            if message.selfDeaf { isSelfMuted = true }
        }
    }
}
