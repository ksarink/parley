import MumbleProto
import Testing
@testable import MumbleCore

struct TreeFilterTests {
    /// Root ─ Games ─ Chess (Anna)
    ///      │       └ Go
    ///      └ Music (Bob, Carl)
    ///      └ Lobby (me)
    private var model: ServerModel {
        var model = ServerModel()
        for (id, parent, name) in [(0, nil, ""), (1, 0, "Games"), (2, 1, "Chess"), (3, 1, "Go"), (4, 0, "Music"), (5, 0, "Lobby")]
            as [(UInt32, UInt32?, String)] {
            var message = MumbleProto_ChannelState()
            message.channelID = id
            if let parent { message.parent = parent }
            message.name = name
            model.apply(message)
        }
        for (session, name, channel) in [(10, "Anna", 2), (11, "Bob", 4), (12, "Carl", 4), (13, "Me", 5)] as [(UInt32, String, UInt32)] {
            var message = MumbleProto_UserState()
            message.session = session
            message.name = name
            message.channelID = channel
            model.apply(message)
        }
        return model
    }

    @Test func showsEverythingWithoutAFilter() {
        let tree = model.visibleTree(TreeFilter())
        #expect(tree.channels == [0, 1, 2, 3, 4, 5])
        #expect(tree.users == [10, 11, 12, 13])
    }

    @Test func hidesEmptyChannels() {
        let tree = model.visibleTree(TreeFilter(hidesEmptyChannels: true))
        #expect(tree.channels == [0, 1, 2, 4, 5]) // Go is empty; Games leads to Anna
        #expect(tree.users == [10, 11, 12, 13])
    }

    @Test func showsOnlyOurChannel() {
        let tree = model.visibleTree(TreeFilter(onlyChannel: 4))
        #expect(tree.channels == [0, 4])
        #expect(tree.users == [11, 12])
        // Shown also when empty.
        #expect(model.visibleTree(TreeFilter(onlyChannel: 3)).channels == [0, 1, 3])
    }

    @Test func showsOnlyFriendsAndTheWayToThem() {
        let tree = model.visibleTree(TreeFilter(onlyUsers: [10]))
        #expect(tree.channels == [0, 1, 2])
        #expect(tree.users == [10])
    }

    @Test func searchFindsUsersAndChannels() {
        let byUser = model.visibleTree(TreeFilter(search: "ann"))
        #expect(byUser.users == [10])
        #expect(byUser.channels == [0, 1, 2])
        // A matching channel shows with its users, and an empty one shows too.
        let byChannel = model.visibleTree(TreeFilter(search: "mus"))
        #expect(byChannel.users == [11, 12])
        #expect(byChannel.channels == [0, 4])
        #expect(model.visibleTree(TreeFilter(search: " go ")).channels == [0, 1, 3])
    }

    @Test func combinesFilters() {
        // Friends and search: only friends that match.
        let tree = model.visibleTree(TreeFilter(onlyUsers: [11], search: "music"))
        #expect(tree.users == [11])
        #expect(!TreeFilter(search: "  ").isActive)
    }
}
