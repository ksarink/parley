import Foundation
import MumbleCore
import MumbleRichText
import os

let treeLog = Logger(subsystem: "Parley", category: "Tree")

/// A chat conversation: the current channel, or private messages with one user.
enum Conversation: Hashable {
    case channel
    case user(SessionID)
}

/// Messages, channels, moderation and statistics.
extension ConnectionModel {
    // MARK: Conversations

    /// The conversation a chat line belongs to.
    func conversation(of item: ChatItem) -> Conversation {
        guard case .message(let message, _) = item, message.isPrivate else { return .channel }
        let partner = message.sender == model.ownSession ? message.recipients.first : message.sender
        return partner.map(Conversation.user) ?? .channel
    }

    /// Opens (and shows) the private conversation with a user.
    func openConversation(with user: User) {
        addConversation(user.id, name: user.name)
        selectedConversation = .user(user.id)
    }

    func closeConversation(_ partner: SessionID) {
        privateConversations.removeAll { $0 == partner }
        unread[.user(partner)] = nil
        if selectedConversation == .user(partner) { selectedConversation = .channel }
    }

    /// The partner's current name, or the one they had when they left.
    func conversationName(_ partner: SessionID) -> String {
        model.users[partner]?.name ?? conversationNames[partner] ?? "Someone"
    }

    /// Counts a message from someone else as unread unless its conversation is shown.
    func receivedMessage(_ message: ChatMessage) {
        let conversation = conversation(of: .message(message))
        if case .user(let partner) = conversation {
            addConversation(partner, name: message.senderName)
        }
        if conversation != selectedConversation {
            unread[conversation, default: 0] += 1
        }
    }

    private func addConversation(_ partner: SessionID, name: String) {
        conversationNames[partner] = name
        if !privateConversations.contains(partner) { privateConversations.append(partner) }
    }

    // MARK: Sending messages

    /// Sends plain text to the shown conversation: the channel, or the private partner.
    func sendMessage(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let own = ownUser else { return }
        // Plain text: escaped so it isn't interpreted as HTML; URLs become links.
        let html = RichText.html(fromPlainText: trimmed)
        let session = session
        switch selectedConversation {
        case .channel:
            let channelID = own.channelID
            Task { await session.sendTextMessage(html, toChannel: channelID) }
            appendOwn(ChatMessage(
                date: Date(), sender: own.id, senderName: own.name, channelIDs: [channelID], isPrivate: false, html: html
            ))
        case .user(let partner):
            guard model.users[partner] != nil else { return }
            Task { await session.sendTextMessage(html, toUsers: [partner]) }
            appendOwn(ChatMessage(
                date: Date(), sender: own.id, senderName: own.name, channelIDs: [], isPrivate: true,
                recipients: [partner], html: html
            ))
        }
    }

    /// Sends plain text to a channel and all its subchannels.
    func sendTreeMessage(_ text: String, to channelID: ChannelID) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let own = ownUser else { return }
        let html = RichText.html(fromPlainText: trimmed)
        let session = session
        Task { await session.sendTextMessage(html, toTree: channelID) }
        appendOwn(ChatMessage(
            date: Date(), sender: own.id, senderName: own.name, channelIDs: [channelID], isPrivate: false,
            isTree: true, html: html
        ))
        selectedConversation = .channel
    }

    // MARK: Channels

    func can(_ permission: Permissions, in channelID: ChannelID = ServerModel.rootChannelID) -> Bool {
        model.can(permission, in: channelID)
    }

    func createChannel(named name: String, in parent: ChannelID, description: String, temporary: Bool, password: String) {
        let session = session
        let descriptionHTML = RichText.html(fromPlainText: description.trimmingCharacters(in: .whitespacesAndNewlines))
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { [weak self] in
            await session.createChannel(named: trimmedName, in: parent, description: descriptionHTML, temporary: temporary)
            guard !password.isEmpty else { return }
            // The password needs the new channel's id: wait for it to appear.
            for _ in 0..<50 {
                if let id = self?.model.channels.values.first(where: { $0.parentID == parent && $0.name == trimmedName })?.id {
                    if await !session.setChannelPassword(password, of: id) {
                        self?.notice = "The channel was created, but its password could not be set."
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
    }

    /// Saves changed fields; nil means unchanged.
    func editChannel(_ channelID: ChannelID, name: String?, description: String?, password: String?) {
        let session = session
        let descriptionHTML = description.map { RichText.html(fromPlainText: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        Task { [weak self] in
            if name != nil || descriptionHTML != nil {
                await session.editChannel(channelID, name: name, description: descriptionHTML)
            }
            if let password, await !session.setChannelPassword(password, of: channelID) {
                self?.notice = "The password could not be changed (no permission to edit this channel's access)."
            }
        }
    }

    /// The channel's current password, if we may see it.
    func channelPassword(of channelID: ChannelID) async -> String? {
        await session.channelPassword(of: channelID)
    }

    func moveChannel(_ channelID: ChannelID, to parent: ChannelID) {
        guard channelID != parent, !isDescendant(parent, of: channelID),
              model.channels[channelID]?.parentID != parent else { return }
        let session = session
        Task { await session.moveChannel(channelID, to: parent) }
    }

    /// Puts a channel just before or after another one (under that one's parent).
    func placeChannel(_ channelID: ChannelID, next target: ChannelID, after: Bool) {
        guard channelID != target, let moved = model.channels[channelID], let targetChannel = model.channels[target],
              let parent = targetChannel.parentID, parent != channelID, !isDescendant(parent, of: channelID) else { return }
        let siblings = model.subchannels(of: parent).filter { $0.id != channelID }
        guard let targetIndex = siblings.firstIndex(where: { $0.id == target }) else { return }
        let positions = ChannelOrdering.positions(placing: moved, at: targetIndex + (after ? 1 : 0), among: siblings)
        let newParent = moved.parentID == parent ? nil : parent
        guard !positions.isEmpty || newParent != nil else { return }
        // The moved channel first. (The session spaces longer renumberings out for the server's
        // flood protection.)
        var changes = positions.filter { $0.key != channelID }.sorted { $0.key < $1.key }
        changes.insert((key: channelID, value: positions[channelID] ?? moved.position), at: 0)
        treeLog.notice("Placing channel \(channelID) \(after ? "after" : "before") \(target): \(changes.count) change(s)")
        let session = session
        Task {
            for change in changes {
                await session.editChannel(
                    change.key, position: change.value, parent: change.key == channelID ? newParent : nil
                )
            }
        }
    }

    func removeChannel(_ channelID: ChannelID) {
        let session = session
        Task { await session.removeChannel(channelID) }
    }

    func isDescendant(_ channelID: ChannelID, of ancestor: ChannelID) -> Bool {
        var current = model.channels[channelID]?.parentID
        while let id = current {
            if id == ancestor { return true }
            current = model.channels[id]?.parentID
        }
        return false
    }

    // MARK: Moderation

    func kick(_ user: User, reason: String, ban: Bool) {
        let session = session
        Task { await session.kick(user.id, reason: reason, ban: ban) }
    }

    func setServerMuted(_ muted: Bool, _ user: User) {
        let session = session
        // Unmuting lifts deafen too; muting keeps it.
        Task { await session.setServerMute(user.id, mute: muted, deafen: muted && user.isDeafened) }
    }

    func setServerDeafened(_ deafened: Bool, _ user: User) {
        let session = session
        Task { await session.setServerMute(user.id, mute: deafened || user.isMuted, deafen: deafened) }
    }

    func setPrioritySpeaker(_ isPrioritySpeaker: Bool, _ user: User) {
        let session = session
        Task { await session.setPrioritySpeaker(user.id, isPrioritySpeaker) }
    }

    func resetComment(of user: User) {
        let session = session
        Task { await session.resetComment(of: user.id) }
    }

    func resetAvatar(of user: User) {
        let session = session
        Task { await session.resetAvatar(of: user.id) }
    }

    // MARK: Statistics

    func requestStatistics(of userSession: SessionID) {
        let session = session
        Task { await session.requestStatistics(of: userSession) }
    }
}
