import Foundation
import MumbleProto
import Testing
@testable import MumbleCore

struct ServerModelTests {
    private func channel(_ id: UInt32, parent: UInt32? = nil, name: String? = nil, position: Int32? = nil)
        -> MumbleProto_ChannelState {
        var message = MumbleProto_ChannelState()
        message.channelID = id
        if let parent { message.parent = parent }
        if let name { message.name = name }
        if let position { message.position = position }
        return message
    }

    private func user(_ session: UInt32, name: String? = nil, channel: UInt32? = nil, selfMute: Bool? = nil)
        -> MumbleProto_UserState {
        var message = MumbleProto_UserState()
        message.session = session
        if let name { message.name = name }
        if let channel { message.channelID = channel }
        if let selfMute { message.selfMute = selfMute }
        return message
    }

    /// A typical initial sync: root, nested channels, users.
    private func syncedModel() -> ServerModel {
        var model = ServerModel()
        model.apply(channel(0, name: "Root"))
        model.apply(channel(1, parent: 0, name: "Lobby", position: 0))
        model.apply(channel(2, parent: 0, name: "Gaming", position: 1))
        model.apply(channel(3, parent: 2, name: "Squad A"))
        model.apply(user(10, name: "alice", channel: 1))
        model.apply(user(11, name: "Bob", channel: 1))
        model.apply(user(12, name: "carol"))
        model.ownSession = 12
        return model
    }

    @Test func buildsTree() {
        let model = syncedModel()
        #expect(model.channels[0]?.parentID == nil)
        #expect(model.subchannels(of: 0).map(\.name) == ["Lobby", "Gaming"])
        #expect(model.subchannels(of: 2).map(\.name) == ["Squad A"])
        #expect(model.users(in: 1).map(\.name) == ["alice", "Bob"])
        #expect(model.users(in: 0).map(\.name) == ["carol"]) // no channel_id → root
        #expect(model.ownUser?.name == "carol")
    }

    /// Same order as desktop Mumble: case-insensitive by name, case decides only between
    /// names that are otherwise equal (uppercase first), never the join order.
    @Test func usersAreSortedLikeDesktopMumble() {
        var model = syncedModel()
        for (session, name) in [(20, "zed"), (21, "Anna"), (22, "anna"), (23, "Émile"), (24, "_bot"), (25, "Bob2"), (26, "bob10")] {
            model.apply(user(UInt32(session), name: name, channel: 3))
        }
        #expect(model.users(in: 3).map(\.name) == ["_bot", "Anna", "anna", "bob10", "Bob2", "zed", "Émile"])
    }

    @Test func channelsWithEqualPositionAreSortedByName() {
        var model = syncedModel()
        model.apply(channel(4, parent: 2, name: "beta"))
        model.apply(channel(5, parent: 2, name: "Alpha"))
        model.apply(channel(6, parent: 2, name: "First", position: -1))
        #expect(model.subchannels(of: 2).map(\.name) == ["First", "Alpha", "beta", "Squad A"])
    }

    @Test func partialUpdatesKeepOtherFields() {
        var model = syncedModel()
        model.apply(user(10, selfMute: true))
        #expect(model.users[10]?.name == "alice")
        #expect(model.users[10]?.channelID == 1)
        #expect(model.users[10]?.isSelfMuted == true)

        model.apply(user(10, channel: 3))
        #expect(model.users(in: 3).map(\.name) == ["alice"])
        #expect(model.users[10]?.isSelfMuted == true)
    }

    @Test func renameAndMoveChannel() {
        var model = syncedModel()
        model.apply(channel(3, parent: 1, name: "Squad B"))
        #expect(model.subchannels(of: 1).map(\.name) == ["Squad B"])
        #expect(model.subchannels(of: 2).isEmpty)
    }

    @Test func removingChannelRemovesSubtreeAndLinks() {
        var model = syncedModel()
        var link = channel(1)
        link.linksAdd = [2]
        model.apply(link)
        #expect(model.channels[1]?.links == [2])

        var remove = MumbleProto_ChannelRemove()
        remove.channelID = 2
        model.apply(remove)
        #expect(model.channels[2] == nil)
        #expect(model.channels[3] == nil) // child removed too
        #expect(model.channels[1]?.links.isEmpty == true)
    }

    @Test func rootChannelCannotBeRemovedOrReparented() {
        var model = syncedModel()
        var remove = MumbleProto_ChannelRemove()
        remove.channelID = 0
        model.apply(remove)
        model.apply(channel(0, parent: 1))
        #expect(model.channels[0] != nil)
        #expect(model.channels[0]?.parentID == nil)
    }

    /// Servers send only the deaf flag for users already deafened when we join.
    @Test func deafenedImpliesMutedAndUnmuteUndeafens() {
        var model = ServerModel()
        var deafened = MumbleProto_UserState()
        deafened.session = 5
        deafened.selfDeaf = true
        deafened.deaf = true
        model.apply(deafened)
        #expect(model.users[5]?.isSelfMuted == true)
        #expect(model.users[5]?.isMuted == true)

        var unmuted = MumbleProto_UserState()
        unmuted.session = 5
        unmuted.selfMute = false
        unmuted.mute = false
        model.apply(unmuted)
        #expect(model.users[5]?.isSelfDeafened == false)
        #expect(model.users[5]?.isDeafened == false)

        // Muting alone does not deafen.
        model.apply(user(5, selfMute: true))
        #expect(model.users[5]?.isSelfMuted == true)
        #expect(model.users[5]?.isSelfDeafened == false)
    }

    @Test func userRemove() {
        var model = syncedModel()
        var remove = MumbleProto_UserRemove()
        remove.session = 11
        model.apply(remove)
        #expect(model.users(in: 1).map(\.name) == ["alice"])
    }

    @Test func messagesWithoutIDsAreIgnored() {
        var model = syncedModel()
        let before = model
        model.apply(MumbleProto_ChannelState())
        model.apply(MumbleProto_UserState())
        #expect(model == before)
    }

    @Test func longCommentsArriveAsHashAndAreFilledInLater() {
        var model = syncedModel()
        var hashOnly = user(10)
        hashOnly.commentHash = Data([1, 2, 3])
        model.apply(hashOnly)
        #expect(model.users[10]?.hasUnfetchedComment == true)

        // Reply to RequestBlob: the text, usually without the hash.
        var text = user(10)
        text.comment = "Hello <b>there</b>"
        model.apply(text)
        #expect(model.users[10]?.comment == "Hello <b>there</b>")
        #expect(model.users[10]?.hasUnfetchedComment == false)

        // Same hash again keeps the text; a new hash drops it until fetched.
        model.apply(hashOnly)
        #expect(model.users[10]?.comment == "Hello <b>there</b>")
        var changed = user(10)
        changed.commentHash = Data([9])
        model.apply(changed)
        #expect(model.users[10]?.hasUnfetchedComment == true)

        // Comment removed.
        var cleared = user(10)
        cleared.comment = ""
        model.apply(cleared)
        #expect(model.users[10]?.commentHash == nil)
        #expect(model.users[10]?.hasUnfetchedComment == false)
    }

    @Test func longChannelDescriptionsArriveAsHashAndAreFilledInLater() {
        var model = syncedModel()
        var hashOnly = channel(1)
        hashOnly.descriptionHash = Data([1, 2])
        model.apply(hashOnly)
        #expect(model.channels[1]?.hasUnfetchedDescription == true)
        #expect(model.channels[1]?.name == "Lobby")

        var text = channel(1)
        text.description_p = "Welcome to the <i>lobby</i>"
        model.apply(text)
        #expect(model.channels[1]?.description == "Welcome to the <i>lobby</i>")
        #expect(model.channels[1]?.hasUnfetchedDescription == false)

        var changed = channel(1)
        changed.descriptionHash = Data([3])
        model.apply(changed)
        #expect(model.channels[1]?.hasUnfetchedDescription == true)

        var cleared = channel(1)
        cleared.description_p = ""
        model.apply(cleared)
        #expect(model.channels[1]?.descriptionHash == nil)
    }
}
