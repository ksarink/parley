import Foundation
import MumbleCore
import MumbleRichText

/// One line in the chat: a message, or something that happened (like desktop Mumble's log).
enum ChatItem: Identifiable {
    /// With its HTML already parsed, so it isn't parsed again on every redraw.
    case message(ChatMessage, RichText)
    case event(ChatEvent)

    static func message(_ message: ChatMessage) -> ChatItem {
        .message(message, RichText(html: message.html))
    }

    var id: UUID {
        switch self {
        case .message(let message, _): message.id
        case .event(let event): event.id
        }
    }
}

struct ChatEvent: Identifiable {
    let id = UUID()
    let date: Date
    let text: String
}

enum ChatEvents {
    /// What changed between two snapshots, as seen from our own channel: users connecting and
    /// disconnecting, joining or leaving our channel, and where we moved.
    static func describe(from old: ServerModel, to new: ServerModel) -> [String] {
        guard let own = new.ownSession, old.ownSession == own else { return [] }
        let ownBefore = old.users[own]?.channelID
        let ownNow = new.users[own]?.channelID
        var lines: [String] = []

        if let ownBefore, let ownNow, ownBefore != ownNow {
            lines.append("You moved to \(channelName(ownNow, in: new)).")
        }
        for user in new.users.values.sorted(by: { $0.id < $1.id }) where user.id != own {
            guard let before = old.users[user.id] else {
                lines.append(user.channelID == ownNow
                    ? "\(user.name) connected and is in your channel."
                    : "\(user.name) connected.")
                continue
            }
            guard before.channelID != user.channelID, ownBefore == ownNow else { continue }
            if user.channelID == ownNow {
                lines.append("\(user.name) joined your channel.")
            } else if before.channelID == ownNow {
                lines.append("\(user.name) left your channel for \(channelName(user.channelID, in: new)).")
            }
        }
        for user in old.users.values.sorted(by: { $0.id < $1.id }) where new.users[user.id] == nil && user.id != own {
            lines.append("\(user.name) disconnected.")
        }
        return lines
    }

    private static func channelName(_ id: ChannelID, in model: ServerModel) -> String {
        guard let channel = model.channels[id] else { return "another channel" }
        return channel.name.isEmpty || id == ServerModel.rootChannelID ? "Root" : channel.name
    }
}
