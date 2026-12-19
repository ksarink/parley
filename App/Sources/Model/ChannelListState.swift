import Foundation
import MumbleCore
import Observation

/// The channel list's filter, and requests to show someone in it (the crosshair button, or
/// "Show in Channel List" in the chat).
@MainActor @Observable
final class ChannelListState {
    var onlyMyChannel = false
    var hidesEmptyChannels = false
    var onlyFriends = false
    /// User or channel names containing this.
    var search = ""
    /// Someone to scroll to and highlight, until the list has done so.
    var pendingReveal: Reveal?

    struct Reveal: Equatable {
        let user: SessionID
        /// New for every request, so asking twice for the same user works.
        let request = UUID()
    }

    func reveal(_ user: SessionID) {
        pendingReveal = Reveal(user: user)
    }

    func clearFilters() {
        onlyMyChannel = false
        hidesEmptyChannels = false
        onlyFriends = false
        search = ""
    }
}

extension ConnectionModel {
    /// The channel list's filter for the current server state.
    var treeFilter: TreeFilter {
        let list = channelList
        return TreeFilter(
            onlyChannel: list.onlyMyChannel ? ownUser?.channelID : nil,
            hidesEmptyChannels: list.hidesEmptyChannels,
            onlyUsers: list.onlyFriends ? Set(model.users.values.filter { localUsers.entry(for: $0).isFriend }.map(\.id)) : nil,
            search: list.search
        )
    }
}
