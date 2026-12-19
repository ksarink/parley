import AppKit
import MumbleCore
import MumbleRichText
import SwiftUI

/// Width of the avatar column; events and continued messages line up with the text after it.
let chatGutter: CGFloat = 32
let chatGutterSpacing: CGFloat = 10

struct MessageRow: View {
    let message: ChatMessage
    let rich: RichText
    /// First of a group: avatar, name and time. The others show their time on hover, at the right.
    let showsHeader: Bool
    let connection: ConnectionModel
    @State private var isHovered = false
    /// User information, opened by clicking the avatar or name (like in the channel list).
    @State private var showsInfo = false

    private var sender: User? { message.sender.flatMap { connection.model.users[$0] } }
    private var isOwn: Bool { message.sender != nil && message.sender == connection.model.ownSession }
    private var nickname: String? { sender.flatMap(connection.localUsers.nickname(for:)) }

    var body: some View {
        HStack(alignment: .top, spacing: chatGutterSpacing) {
            // Avatar and name: about the person. The text: about this message.
            gutter.contextMenu { personMenu }
            VStack(alignment: .leading, spacing: 2) {
                if showsHeader { header.contextMenu { personMenu } }
                // Selectable, with macOS's own text menu; Quote in the message bar quotes the
                // selection.
                RichTextView(rich: rich)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .overlay(alignment: .topTrailing) {
            if !showsHeader, isHovered {
                Text(message.date, style: .time).font(.caption).foregroundStyle(.tertiary)
                    .help(message.date.formatted(date: .complete, time: .standard))
            }
        }
        .background {
            if connection.mentionsUs(message) {
                MentionHighlight()
            }
        }
        .contentShape(.rect)
        .onHover { isHovered = $0 }
    }

    /// Only the avatar, on a group's first message; always as wide, also when empty, so all
    /// text starts in one line.
    private var gutter: some View {
        ZStack(alignment: .top) {
            Color.clear.frame(width: chatGutter, height: 1)
            if showsHeader {
                avatar
            }
        }
        .popover(isPresented: $showsInfo, arrowEdge: .trailing) {
            if let sender { UserInfoView(user: sender, connection: connection) }
        }
    }

    /// Click for the user information (its avatar enlarges on click). Only while the sender is
    /// connected.
    @ViewBuilder private var avatar: some View {
        let base = ChatAvatar(image: message.sender.flatMap { connection.avatarImages[$0] }, name: message.senderName,
                              isServer: message.sender == nil)
        if let sender {
            base
                .onTapGesture { showsInfo.toggle() }
                .help("\(sender.name): click for information")
        } else {
            base
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(message.senderName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isOwn ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .onTapGesture { if sender != nil { showsInfo.toggle() } }
            if let nickname {
                NicknameText(nickname).font(.subheadline)
            }
            if message.isTree {
                Text("to this channel and its subchannels").font(.caption).foregroundStyle(.secondary)
            }
            Text(message.date, style: .time).font(.caption).foregroundStyle(.tertiary)
                .help(message.date.formatted(date: .complete, time: .standard))
        }
    }

    /// Right-click on the avatar or name.
    @ViewBuilder private var personMenu: some View {
        if let sender {
            Button("Show in Channel List", systemImage: "scope") { connection.channelList.reveal(sender.id) }
        }
        if let sender, !isOwn {
            Button("Mention \(sender.name)") {
                connection.chatState.insert("@\(sender.name) ", into: connection.selectedConversation, onNewLine: false)
            }
            if !message.isPrivate {
                Button("Message Privately") { connection.openConversation(with: sender) }
            }
        }
    }
}

/// Tint behind a message that names us.
private struct MentionHighlight: View {
    var body: some View {
        HStack(spacing: 0) {
            Rectangle().fill(.tint).frame(width: 2)
            Rectangle().fill(.tint.opacity(0.08))
        }
        .padding(.horizontal, -6)
        .padding(.vertical, -3)
    }
}

/// The sender's avatar, or their initial on a colour of its own.
struct ChatAvatar: View {
    let image: NSImage?
    let name: String
    var isServer = false
    var size: CGFloat = chatGutter

    var body: some View {
        if let image {
            AvatarView(image: image, size: size, isTalking: false)
        } else if isServer {
            Image(systemName: "server.rack")
                .font(.system(size: size * 0.45))
                .foregroundStyle(.secondary)
                .frame(width: size, height: size)
                .background(.quaternary, in: .circle)
        } else {
            Text(name.first.map { String($0).uppercased() } ?? "?")
                .font(.system(size: size * 0.45, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(color, in: .circle)
                .accessibilityHidden(true)
        }
    }

    /// The same colour for a name every time.
    private var color: Color {
        let palette: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green, .brown, .cyan, .mint]
        let sum = name.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palette[abs(sum % palette.count)]
    }
}

/// Someone connected, left, joined our channel…: small and quiet, lined up with message text.
struct EventRow: View {
    let event: ChatEvent

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(event.text)
            Text(event.date, style: .time).foregroundStyle(.tertiary)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.leading, chatGutter + chatGutterSpacing)
        .contextMenu {
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(event.text, forType: .string)
            }
        }
    }
}

/// A label between two lines across the chat.
struct ChatSeparator: View {
    let title: String
    var isNew = false

    var body: some View {
        HStack(spacing: 8) {
            line
            Text(title)
                .font(.caption.weight(isNew ? .semibold : .medium))
                .foregroundStyle(isNew ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
                .fixedSize()
            line
        }
        .accessibilityElement(children: .combine)
    }

    private var line: some View {
        Rectangle().fill(isNew ? AnyShapeStyle(Color.red.opacity(0.6)) : AnyShapeStyle(.separator)).frame(height: 1)
    }

    /// "Today", "Yesterday" or the date.
    static func day(_ date: Date) -> ChatSeparator {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return ChatSeparator(title: "Today") }
        if calendar.isDateInYesterday(date) { return ChatSeparator(title: "Yesterday") }
        return ChatSeparator(title: date.formatted(date: .complete, time: .omitted))
    }
}
