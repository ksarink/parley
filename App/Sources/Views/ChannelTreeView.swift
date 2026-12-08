import MumbleCore
import SwiftUI

/// The channel tree with users, like desktop Mumble: everything expanded by default,
/// double-click (or context menu) to join a channel.
struct ChannelTreeView: View {
    let connection: ConnectionModel
    @State private var collapsed: Set<ChannelID> = []

    var body: some View {
        List {
            if connection.model.channels[ServerModel.rootChannelID] != nil {
                ChannelNode(id: ServerModel.rootChannelID, connection: connection, collapsed: $collapsed)
            }
        }
        .listStyle(.sidebar)
    }
}

private struct ChannelNode: View {
    let id: ChannelID
    let connection: ConnectionModel
    @Binding var collapsed: Set<ChannelID>

    var body: some View {
        let model = connection.model
        if let channel = model.channels[id] {
            DisclosureGroup(isExpanded: expanded) {
                ForEach(model.users(in: id)) { user in
                    UserRow(user: user, isSelf: user.id == model.ownSession, isTalking: connection.talking.contains(user.id))
                }
                ForEach(model.subchannels(of: id)) { child in
                    ChannelNode(id: child.id, connection: connection, collapsed: $collapsed)
                }
            } label: {
                ChannelRow(channel: channel, isCurrent: model.ownUser?.channelID == id)
                    .contentShape(.rect)
                    .onTapGesture(count: 2) { connection.join(id) }
                    .contextMenu {
                        Button("Join Channel") { connection.join(id) }
                            .disabled(model.ownUser?.channelID == id)
                    }
            }
        }
    }

    private var expanded: Binding<Bool> {
        Binding {
            !collapsed.contains(id)
        } set: { isExpanded in
            if isExpanded { collapsed.remove(id) } else { collapsed.insert(id) }
        }
    }
}

private struct ChannelRow: View {
    let channel: Channel
    let isCurrent: Bool

    var body: some View {
        Label {
            Text(channel.name.isEmpty ? "Root" : channel.name)
                .fontWeight(isCurrent ? .semibold : .regular)
        } icon: {
            Image(systemName: channel.links.isEmpty ? "number" : "link")
                .foregroundStyle(.secondary)
        }
        .help(HTMLText.plainText(channel.description))
    }
}

private struct UserRow: View {
    let user: User
    let isSelf: Bool
    let isTalking: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: isTalking ? "person.wave.2.fill" : "person.fill")
                .foregroundStyle(isTalking ? .green : isSelf ? Color.accentColor : .secondary)
                .frame(width: 18)
                .accessibilityLabel(isTalking ? "Talking" : "")
            Text(user.name)
                .fontWeight(isSelf ? .semibold : .regular)
            Spacer(minLength: 4)
            statusIcons
        }
        .help(HTMLText.plainText(user.comment))
    }

    @ViewBuilder private var statusIcons: some View {
        HStack(spacing: 3) {
            if user.isRecording { icon("record.circle", .red, "Recording") }
            if user.isPrioritySpeaker { icon("star.fill", .yellow, "Priority speaker") }
            // Each state on its own, like desktop Mumble: an admin's mute/deafen and the user's
            // own can be set at the same time and are lifted separately.
            if user.isMuted { icon("mic.slash.fill", .red, "Muted by server") }
            if user.isSuppressed { icon("mic.slash.fill", .orange, "Suppressed (not allowed to speak here)") }
            if user.isSelfMuted { icon("mic.slash.fill", .secondary, "Muted") }
            if user.isDeafened { icon("speaker.slash.fill", .red, "Deafened by server") }
            if user.isSelfDeafened { icon("speaker.slash.fill", .secondary, "Deafened") }
            if user.userID != nil { icon("checkmark.seal.fill", .green, "Registered") }
        }
        .font(.caption)
    }

    private func icon(_ name: String, _ color: Color, _ help: String) -> some View {
        Image(systemName: name).foregroundStyle(color).help(help)
    }
}
