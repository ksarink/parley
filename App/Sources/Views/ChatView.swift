import MumbleCore
import SwiftUI

/// Welcome text plus the chat of the current session.
struct ChatView: View {
    let connection: ConnectionModel
    @State private var draft = ""
    @FocusState private var inputFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        let welcome = HTMLText.plainText(connection.serverInfo.welcomeText)
                        if !welcome.isEmpty {
                            Text(welcome)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .padding(.bottom, 6)
                        }
                        ForEach(connection.chat) { item in
                            switch item {
                            case .message(let message): MessageRow(message: message).id(item.id)
                            case .event(let event): EventRow(event: event).id(item.id)
                            }
                        }
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: connection.chat.last?.id) { _, id in
                    if let id { withAnimation { proxy.scrollTo(id, anchor: .bottom) } }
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
        }
        .disabled(connection.state != .connected)
    }

    private var placeholder: String {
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

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Text(message.senderName).font(.subheadline.weight(.semibold))
                if message.isPrivate {
                    Text("private").font(.caption).foregroundStyle(.secondary)
                }
                Text(message.date, style: .time).font(.caption).foregroundStyle(.tertiary)
            }
            Text(HTMLText.plainText(message.html))
                .textSelection(.enabled)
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
