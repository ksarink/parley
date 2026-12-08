import MumbleCore
import MumbleRichText
import SwiftUI

/// Welcome text plus the chat of the current session.
struct ChatView: View {
    let connection: ConnectionModel
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    /// The lines of the shown conversation.
    private var items: [ChatItem] {
        let shown = connection.selectedConversation
        return connection.chat.filter { connection.conversation(of: $0) == shown }
    }

    private var partnerIsGone: Bool {
        if case .user(let partner) = connection.selectedConversation { return connection.model.users[partner] == nil }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            if !connection.privateConversations.isEmpty {
                ConversationBar(connection: connection)
                Divider()
            }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if connection.selectedConversation == .channel, !connection.welcome.isEmpty {
                            RichTextView(rich: connection.welcome)
                                .foregroundStyle(.secondary)
                                .padding(.bottom, 6)
                        }
                        ForEach(items) { item in
                            switch item {
                            case .message(let message, let rich):
                                MessageRow(message: message, rich: rich, connection: connection).id(item.id)
                            case .event(let event): EventRow(event: event).id(item.id)
                            }
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: items.last?.id) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
                }
                .onChange(of: connection.selectedConversation) {
                    if let id = items.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                    inputFocused = true
                }
            }

            Divider()
            HStack {
                TextField(placeholder, text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...5)
                    .focused($inputFocused)
                    .onSubmit(send)
                Button("Emoji", systemImage: "face.smiling", action: showEmojiPicker)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Emoji & Symbols")
                Button("Send", systemImage: "paperplane.fill", action: send)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(10)
            .disabled(partnerIsGone)
        }
        .disabled(connection.state != .connected)
    }

    private var placeholder: String {
        if case .user(let partner) = connection.selectedConversation {
            let name = connection.conversationName(partner)
            return partnerIsGone ? "\(name) has left the server" : "Private message to \(name)"
        }
        guard let channelID = connection.ownUser?.channelID,
              let channel = connection.model.channels[channelID] else { return "Message" }
        return "Message #\(channel.name.isEmpty ? "Root" : channel.name)"
    }

    /// Opens the system emoji picker. It types into the focused field, so focus the message
    /// field first and open the picker once the focus has moved.
    private func showEmojiPicker() {
        inputFocused = true
        DispatchQueue.main.async {
            NSApp.orderFrontCharacterPalette(nil)
        }
    }

    private func send() {
        connection.sendMessage(draft)
        draft = ""
        inputFocused = true
    }
}

private struct MessageRow: View {
    let message: ChatMessage
    let rich: RichText
    let connection: ConnectionModel

    private var nickname: String? {
        message.sender.flatMap { connection.model.users[$0] }.flatMap(connection.localUsers.nickname(for:))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(message.senderName).font(.subheadline.weight(.semibold))
                if let nickname {
                    NicknameText(nickname).font(.subheadline)
                }
                if message.isTree {
                    Text("to this channel and its subchannels").font(.caption).foregroundStyle(.secondary)
                }
                Text(message.date, style: .time).font(.caption).foregroundStyle(.tertiary)
            }
            RichTextView(rich: rich)
        }
    }
}

/// Someone connected, left, joined our channel…: small and quiet.
private struct EventRow: View {
    let event: ChatEvent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(event.text)
            Text(event.date, style: .time).foregroundStyle(.tertiary)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}
