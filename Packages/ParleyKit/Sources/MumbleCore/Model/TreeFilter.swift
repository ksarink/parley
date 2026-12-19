import Foundation

/// What the channel tree shows when filtered.
public struct TreeFilter: Sendable, Equatable {
    /// Only this channel (and the channels leading to it), with its users.
    public var onlyChannel: ChannelID?
    /// Hide channels with no (shown) users in them or below them.
    public var hidesEmptyChannels = false
    /// Only these users (e.g. friends); `nil` for everyone.
    public var onlyUsers: Set<SessionID>?
    /// Users or channels whose name contains this; a matching channel shows its users.
    public var search = ""

    public init(onlyChannel: ChannelID? = nil, hidesEmptyChannels: Bool = false, onlyUsers: Set<SessionID>? = nil, search: String = "") {
        self.onlyChannel = onlyChannel
        self.hidesEmptyChannels = hidesEmptyChannels
        self.onlyUsers = onlyUsers
        self.search = search
    }

    var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var isActive: Bool { onlyChannel != nil || hidesEmptyChannels || onlyUsers != nil || !query.isEmpty }
}

/// The channels and users a filtered tree shows. The root channel is always in it.
public struct VisibleTree: Sendable, Equatable {
    public var channels: Set<ChannelID>
    public var users: Set<SessionID>
}

extension ServerModel {
    /// What `filter` leaves of the tree: the users it keeps, and the channels leading to them
    /// (plus, with a search, the channels whose name matches).
    public func visibleTree(_ filter: TreeFilter) -> VisibleTree {
        guard filter.isActive else { return VisibleTree(channels: Set(channels.keys), users: Set(users.keys)) }
        let query = filter.query
        func matches(_ name: String) -> Bool { !query.isEmpty && name.localizedCaseInsensitiveContains(query) }

        let shownUsers = users.values.filter { user in
            if let only = filter.onlyChannel, user.channelID != only { return false }
            if let only = filter.onlyUsers, !only.contains(user.id) { return false }
            return query.isEmpty || matches(user.name) || channels[user.channelID].map { matches($0.name) } == true
        }

        var shownChannels: Set<ChannelID> = [ServerModel.rootChannelID]
        // A channel in the set always has its parents in it too, so stop at the first one there.
        func addPath(to id: ChannelID) {
            var next: ChannelID? = id
            while let current = next, shownChannels.insert(current).inserted {
                next = channels[current]?.parentID
            }
        }
        shownUsers.forEach { addPath(to: $0.channelID) }
        if let only = filter.onlyChannel {
            addPath(to: only) // also when empty: it's where we are
        } else if !query.isEmpty {
            channels.values.filter { matches($0.name) }.forEach { addPath(to: $0.id) }
        }
        return VisibleTree(channels: shownChannels, users: Set(shownUsers.map(\.id)))
    }
}
