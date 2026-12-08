import MumbleCore
import SwiftUI

/// Tabs above the chat: the channel, and each private conversation with its unread count.
struct ConversationBar: View {
    let connection: ConnectionModel

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                tab(.channel, title: "Channel", systemImage: "number")
                ForEach(connection.privateConversations, id: \.self) { partner in
                    tab(.user(partner), title: title(for: partner), systemImage: "person.fill", closes: partner)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .scrollIndicators(.never)
    }

    private func title(for partner: SessionID) -> String {
        let name = connection.conversationName(partner)
        guard let user = connection.model.users[partner], let nickname = connection.localUsers.nickname(for: user) else {
            return name
        }
        return "\(name) (\(nickname))"
    }

    private func tab(_ conversation: Conversation, title: String, systemImage: String, closes partner: SessionID? = nil) -> some View {
        let isSelected = connection.selectedConversation == conversation
        let unread = connection.unread[conversation] ?? 0
        let isGone = partner.map { connection.model.users[$0] == nil } ?? false
        return HStack(spacing: 4) {
            Button {
                connection.selectedConversation = conversation
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: systemImage).font(.caption)
                    Text(title).strikethrough(isGone)
                    if unread > 0 {
                        Text("\(unread)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .background(.red, in: .capsule)
                    }
                }
            }
            .buttonStyle(.plain)
            if let partner {
                Button("Close", systemImage: "xmark") { connection.closeConversation(partner) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .help("Close conversation")
            }
        }
        .font(.callout)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(isSelected ? AnyShapeStyle(.tint.opacity(0.2)) : AnyShapeStyle(.quaternary.opacity(0.5)), in: .capsule)
        .help(isGone ? "Left the server" : "")
    }
}

/// A local nickname, shown next to someone's real name: italic and tinted, so it's clearly
/// your own label and not what the server calls them.
struct NicknameText: View {
    let nickname: String

    init(_ nickname: String) {
        self.nickname = nickname
    }

    var body: some View {
        Text(nickname)
            .italic()
            .foregroundStyle(.tint)
            .help("Your nickname for this user (only you see it)")
    }
}
