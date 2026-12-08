import MumbleCore
import SwiftUI

enum ChannelSheet: Identifiable {
    case create, edit, message
    var id: Self { self }
}

enum UserSheet: Identifiable {
    case nickname, friend, kick, ban
    var id: Self { self }
}

/// Right-click menu of a channel; only shows what the server lets us do.
struct ChannelMenu: View {
    let channel: Channel
    let connection: ConnectionModel
    @Binding var sheet: ChannelSheet?
    @Binding var confirmsDelete: Bool
    let showDescription: () -> Void

    var body: some View {
        Button("Join Channel") { connection.join(channel.id) }
            .disabled(connection.ownUser?.channelID == channel.id)
        Button("View Description…", action: showDescription)
            .disabled(!channel.hasDescription)
        if connection.can(.textMessage, in: channel.id) {
            Button("Message to Channel and Subchannels…") { sheet = .message }
        }
        let mayAdd = connection.can(.makeChannel, in: channel.id) || connection.can(.makeTempChannel, in: channel.id)
        let mayEdit = connection.can(.write, in: channel.id)
        if mayAdd || mayEdit {
            Divider()
        }
        if mayAdd {
            Button("Add Channel…") { sheet = .create }
        }
        if mayEdit {
            Button("Edit Channel…") { sheet = .edit }
            if channel.id != ServerModel.rootChannelID {
                Button("Delete Channel…", role: .destructive) { confirmsDelete = true }
            }
        }
    }
}

/// Right-click menu of a user; moderation only when the server allows it.
struct UserMenu: View {
    struct Actions {
        var showVolume: () -> Void
        var showComment: () -> Void
        var editComment: () -> Void
        var register: () -> Void
        var present: (UserSheet) -> Void
        var chooseAvatar: () -> Void
    }

    let user: User
    let connection: ConnectionModel
    let isSelf: Bool
    let hasComment: Bool
    let actions: Actions

    private var local: LocalUserSettings.Entry { connection.localUsers.entry(for: user) }

    var body: some View {
        if !isSelf {
            Button("Send Private Message") { connection.openConversation(with: user) }
            Divider()
            Button("Volume…", action: actions.showVolume)
            Toggle("Mute for Me", isOn: Binding {
                local.isMuted
            } set: { connection.setLocallyMuted($0, for: user) })
            Button(local.nickname == nil ? "Set Nickname…" : "Change Nickname…") { actions.present(.nickname) }
            Divider()
            if local.isFriend {
                Button(local.note == nil ? "Add Note…" : "Edit Note…") { actions.present(.friend) }
                Button("Remove Friend") { connection.localUsers.setFriend(false, for: user) }
            } else if LocalUserSettings.canBeFriend(user) {
                Button("Add Friend…") { actions.present(.friend) }
            } else {
                // Without a certificate they can't be recognised reliably.
                Button("Add Friend… (no certificate)") {}
                    .disabled(true)
            }
            Divider()
        }
        Button("View Comment…", action: actions.showComment)
            .disabled(!hasComment)
        if isSelf {
            Button(hasComment ? "Edit Comment…" : "Add Comment…", action: actions.editComment)
            Button(user.hasAvatar ? "Change Avatar…" : "Set Avatar…", action: actions.chooseAvatar)
            if user.hasAvatar {
                Button("Remove Avatar") { connection.removeOwnAvatar() }
            }
            if user.userID == nil {
                Divider()
                Button("Register…", action: actions.register)
                    .disabled(!connection.hasCertificate)
            }
        }
        moderation
    }

    @ViewBuilder private var moderation: some View {
        let mayMute = connection.can(.muteDeafen, in: user.channelID)
        let mayReset = !isSelf && connection.can(.resetUserContent)
        let mayKick = !isSelf && connection.can(.kick)
        let mayBan = !isSelf && connection.can(.ban)
        if mayMute || mayReset || mayKick || mayBan {
            Divider()
            Menu("Moderation") {
                if mayMute {
                    Toggle("Server Mute", isOn: Binding { user.isMuted } set: { connection.setServerMuted($0, user) })
                    Toggle("Server Deafen", isOn: Binding { user.isDeafened } set: { connection.setServerDeafened($0, user) })
                    Toggle("Priority Speaker", isOn: Binding {
                        user.isPrioritySpeaker
                    } set: { connection.setPrioritySpeaker($0, user) })
                }
                if mayReset {
                    Divider()
                    Button("Remove Comment") { connection.resetComment(of: user) }
                        .disabled(!hasComment)
                    Button("Remove Avatar") { connection.resetAvatar(of: user) }
                        .disabled(!user.hasAvatar)
                }
                if mayKick || mayBan {
                    Divider()
                }
                if mayKick {
                    Button("Kick…") { actions.present(.kick) }
                }
                if mayBan {
                    Button("Ban…") { actions.present(.ban) }
                }
            }
        }
    }
}

/// Makes a channel draggable (onto another channel, to move it there) when we may edit it.
struct ChannelDrag: ViewModifier {
    let channel: Channel
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.draggable(TreeDrag.payload(for: channel)) {
                Label(channel.displayName, systemImage: "number").padding(4)
            }
        } else {
            content
        }
    }
}

/// Drag payloads in the tree: plain text with a prefix, so stray text dropped onto a channel
/// is ignored.
enum TreeDrag {
    private static let userPrefix = "parley-user:"
    private static let channelPrefix = "parley-channel:"

    static func payload(for user: User) -> String { userPrefix + String(user.id) }
    static func payload(for channel: Channel) -> String { channelPrefix + String(channel.id) }

    static func user(from text: String) -> SessionID? {
        guard text.hasPrefix(userPrefix) else { return nil }
        return SessionID(text.dropFirst(userPrefix.count))
    }

    static func channel(from text: String) -> ChannelID? {
        guard text.hasPrefix(channelPrefix) else { return nil }
        return ChannelID(text.dropFirst(channelPrefix.count))
    }
}
