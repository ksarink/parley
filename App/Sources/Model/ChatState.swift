import Foundation
import MumbleCore
import MumbleRichText
import Observation

/// What the chat keeps per conversation besides its messages: unsent drafts, the last message
/// sent (↑ brings it back), where unread messages start, and the search.
@MainActor @Observable
final class ChatState {
    /// Unsent text per conversation, kept while switching between them.
    var drafts: [Conversation: String] = [:]
    /// The last text sent per conversation.
    var lastSent: [Conversation: String] = [:]
    /// The first message that arrived while its conversation wasn't being read.
    var firstUnread: [Conversation: UUID] = [:]
    /// Bumped to put the cursor in the message field (after Quote or Mention).
    var focusRequest = 0
    /// Search in the shown conversation; `nil` while closed.
    var search: String?

    /// Adds text to the draft on a line of its own (Quote) or inline (Mention), then focuses
    /// the field.
    func insert(_ text: String, into conversation: Conversation, onNewLine: Bool) {
        var draft = drafts[conversation] ?? ""
        if onNewLine {
            if !draft.isEmpty, !draft.hasSuffix("\n") { draft += "\n" }
        } else if !draft.isEmpty, !draft.hasSuffix(" "), !draft.hasSuffix("\n") {
            draft += " "
        }
        drafts[conversation] = draft + text
        focusRequest += 1
    }

    /// Markdown quote of a message's text.
    static func quote(_ plainText: String) -> String {
        plainText.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n") + "\n\n"
    }
}

extension ConnectionModel {
    /// Whether a message from someone else names us.
    func mentionsUs(_ message: ChatMessage) -> Bool {
        guard message.sender != model.ownSession, let own = ownUser else { return false }
        return Mentions.mention(of: own.name, in: HTMLText.plainText(message.html))
    }

    /// Others in our channel, for completing "@name".
    var mentionableUsers: [User] {
        guard let own = ownUser else { return [] }
        return model.users.values.filter { $0.channelID == own.channelID && $0.id != own.id }
    }
}
