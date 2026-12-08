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
    /// The description, if the server sent it. Long ones arrive only as `descriptionHash`;
    /// fetch them with `Session.requestChannelDescriptions`.
    public var description: String = ""
    /// Hash of the description, set when the server didn't send the text itself.
    public var descriptionHash: Data?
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

    /// The server has a description we haven't fetched yet.
    public var hasUnfetchedDescription: Bool { description.isEmpty && descriptionHash != nil }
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
    /// The comment, if the server sent it. Long comments arrive only as `commentHash`;
    /// fetch them with `Session.requestComments`.
    public var comment: String = ""
    /// Hash of the comment, set when the server didn't send the text itself.
    public var commentHash: Data?
    public var certificateHash: String = ""
    /// The avatar image (Mumble's "texture": PNG or JPEG), if the server sent it. Usually it
    /// arrives only as `avatarHash`; fetch it with `Session.requestAvatars`.
    public var avatar: Data?
    /// SHA-1 of the avatar, set when the server didn't send the image itself.
    public var avatarHash: Data?

    public init(id: SessionID, name: String) {
        self.id = id
        self.name = name
    }

    /// The server has a comment we haven't fetched yet.
    public var hasUnfetchedComment: Bool { comment.isEmpty && commentHash != nil }

    public var hasAvatar: Bool { avatar != nil || avatarHash != nil }

    /// The server has an avatar we haven't fetched yet.
    public var hasUnfetchedAvatar: Bool { avatar == nil && avatarHash != nil }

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
    /// What we may do per channel, as far as the server told us (it is asked per channel).
    public var permissions: [ChannelID: Permissions] = [:]

    public init() {}

    public static let rootChannelID: ChannelID = 0

    public var ownUser: User? { ownSession.flatMap { users[$0] } }

    /// Whether we may do this in the channel. Server-wide permissions (kick, ban, …) are
    /// those of the root channel.
    ///
    /// The server doesn't always answer for a new channel (it skips the answer when it thinks
    /// we already know), so an unknown channel takes its nearest known parent's permissions:
    /// ACLs normally inherit. Nothing known at all counts as no.
    public func can(_ permission: Permissions, in channelID: ChannelID = rootChannelID) -> Bool {
        var current: ChannelID? = channelID
        var visited: Set<ChannelID> = []
        while let id = current, visited.insert(id).inserted {
            if let known = permissions[id] { return known.contains(permission) }
            current = channels[id]?.parentID
        }
        return false
    }

    // MARK: Applying messages

    public mutating func apply(_ message: MumbleProto_ChannelState) {
        guard message.hasChannelID else { return }
        let id = message.channelID
        var channel = channels[id]
            ?? Channel(id: id, parentID: id == Self.rootChannelID ? nil : Self.rootChannelID, name: "")

        if message.hasParent, id != Self.rootChannelID, message.parent != id { channel.parentID = message.parent }
        if message.hasName { channel.name = message.name }
        if message.hasDescriptionHash {
            let hash = message.descriptionHash.isEmpty ? nil : message.descriptionHash
            // A different hash means a different description: drop the stale text.
            if hash != channel.descriptionHash, !message.hasDescription_p { channel.description = "" }
            channel.descriptionHash = hash
        }
        if message.hasDescription_p {
            channel.description = message.description_p
            if message.description_p.isEmpty { channel.descriptionHash = nil }
        }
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

    public mutating func apply(_ message: MumbleProto_PermissionQuery) {
        // A flush means the ACLs changed: everything we knew is stale.
        if message.flush { permissions = [:] }
        if message.hasChannelID, message.hasPermissions {
            permissions[message.channelID] = Permissions(rawValue: message.permissions)
        }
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
        if message.hasCommentHash {
            let hash = message.commentHash.isEmpty ? nil : message.commentHash
            // A different hash means a different comment: drop the stale text.
            if hash != user.commentHash, !message.hasComment { user.comment = "" }
            user.commentHash = hash
        }
        if message.hasComment {
            user.comment = message.comment
            if message.comment.isEmpty { user.commentHash = nil }
        }
        if message.hasHash { user.certificateHash = message.hash }
        if message.hasTextureHash {
            let hash = message.textureHash.isEmpty ? nil : message.textureHash
            // A different hash means a different picture: drop the stale one.
            if hash != user.avatarHash, !message.hasTexture { user.avatar = nil }
            user.avatarHash = hash
        }
        if message.hasTexture {
            user.avatar = message.texture.isEmpty ? nil : message.texture
            if message.texture.isEmpty { user.avatarHash = nil }
        }

        users[id] = user
    }

    public mutating func apply(_ message: MumbleProto_UserRemove) {
        users[message.session] = nil
    }

    // MARK: Queries

    /// Direct sub-channels, in display order: by position, then by name in the user's locale
    /// (like desktop Mumble's `Channel::lessThan`).
    public func subchannels(of id: ChannelID) -> [Channel] {
        channels.values
            .filter { $0.parentID == id && $0.id != id }
            .sorted(by: Self.displayOrder)
    }

    /// Whether `first` is shown before `second` among siblings.
    public static func displayOrder(_ first: Channel, _ second: Channel) -> Bool {
        if first.position != second.position { return first.position < second.position }
        let order = first.name.localizedCompare(second.name)
        return order == .orderedSame ? first.id < second.id : order == .orderedAscending
    }

    /// Users in a channel, ordered like desktop Mumble's `User::lessThan`: by name, case
    /// insensitive and deliberately not locale-aware (everyone sees the same order); names
    /// that differ only in case are ordered case-sensitively.
    public func users(in id: ChannelID) -> [User] {
        users.values
            .filter { $0.channelID == id }
            .sorted { first, second in
                let firstFolded = Array(first.name.lowercased().utf16)
                let secondFolded = Array(second.name.lowercased().utf16)
                if firstFolded != secondFolded { return firstFolded.lexicographicallyPrecedes(secondFolded) }
                if first.name != second.name { return first.name.utf16.lexicographicallyPrecedes(second.name.utf16) }
                return first.id < second.id
            }
    }

    // MARK: Private

    private mutating func removeChannel(_ id: ChannelID) {
        guard id != Self.rootChannelID, channels[id] != nil else { return }
        // Servers remove children first, but don't rely on it: never leave orphans behind.
        for child in channels.values where child.parentID == id {
            removeChannel(child.id)
        }
        channels[id] = nil
        permissions[id] = nil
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
