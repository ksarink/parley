import Foundation
import MumbleProto

/// Channels, moderation, permissions, private messages and statistics.
extension Session {
    // MARK: Receiving

    /// Handles PermissionQuery, ACL and UserStats. Returns whether the model changed.
    func handleAdministration(_ type: MessageType, _ payload: Data) throws -> Bool {
        switch type {
        case .permissionQuery:
            let message = try MumbleProto_PermissionQuery(serializedBytes: payload)
            model.apply(message)
            // After a flush the server sends only the channel we are in: ask for the others again.
            if message.flush { queryPermissions(of: model.channels.keys.filter { $0 != message.channelID }) }
            return true
        case .acl:
            let message = try MumbleProto_ACL(serializedBytes: payload)
            for waiter in (aclRequests.removeValue(forKey: message.channelID) ?? [:]).values {
                waiter.resume(returning: message)
            }
        case .userStats:
            let message = try MumbleProto_UserStats(serializedBytes: payload)
            if message.hasSession { emitUserStatistics(UserStatistics(message)) }
        default:
            break
        }
        return false
    }

    func queryPermissions(of channels: [ChannelID]) {
        for channelID in channels {
            var message = MumbleProto_PermissionQuery()
            message.channelID = channelID
            send(.permissionQuery, message)
        }
    }

    // MARK: Messages

    /// A private message to one or more users.
    public func sendTextMessage(_ html: String, toUsers sessions: [SessionID]) {
        var message = MumbleProto_TextMessage()
        message.session = sessions
        message.message = html
        send(.textMessage, message)
    }

    /// A message to a channel and all its subchannels.
    public func sendTextMessage(_ html: String, toTree channelID: ChannelID) {
        var message = MumbleProto_TextMessage()
        message.treeID = [channelID]
        message.message = html
        send(.textMessage, message)
    }

    // MARK: Channels

    /// Creates a channel. A temporary one disappears when the last user leaves; the server
    /// moves its creator into it.
    public func createChannel(named name: String, in parent: ChannelID, description: String = "", temporary: Bool = false) {
        var message = MumbleProto_ChannelState()
        message.parent = parent
        message.name = name
        if !description.isEmpty { message.description_p = description }
        if temporary { message.temporary = true }
        send(.channelState, message)
    }

    /// Changes a channel's name, description or position; nil leaves it as it is.
    public func editChannel(_ channelID: ChannelID, name: String? = nil, description: String? = nil, position: Int32? = nil) {
        var message = MumbleProto_ChannelState()
        message.channelID = channelID
        if let name { message.name = name }
        if let description { message.description_p = description }
        if let position { message.position = position }
        send(.channelState, message)
    }

    public func moveChannel(_ channelID: ChannelID, to parent: ChannelID) {
        var message = MumbleProto_ChannelState()
        message.channelID = channelID
        message.parent = parent
        send(.channelState, message)
    }

    /// Deletes a channel with its subchannels; users in it move to the parent.
    public func removeChannel(_ channelID: ChannelID) {
        var message = MumbleProto_ChannelRemove()
        message.channelID = channelID
        send(.channelRemove, message)
    }

    /// The channel's ACL, or nil if the server doesn't answer (no Write permission: it sends
    /// PermissionDenied instead). Asks up to three times: the server's flood protection (by
    /// default a burst of 5 messages, then 1 per second) silently drops requests.
    public func fetchACL(of channelID: ChannelID) async -> MumbleProto_ACL? {
        for _ in 0..<3 {
            if let acl = await requestACL(of: channelID) { return acl }
            guard state.isActive else { return nil }
        }
        return nil
    }

    private func requestACL(of channelID: ChannelID) async -> MumbleProto_ACL? {
        var query = MumbleProto_ACL()
        query.channelID = channelID
        query.query = true
        send(.acl, query)
        let request = UUID()
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            await self?.expireACLRequest(request, for: channelID)
        }
        return await withCheckedContinuation { continuation in
            aclRequests[channelID, default: [:]][request] = continuation
        }
    }

    /// Gives up on one request (only that one: newer ones for the channel keep waiting).
    private func expireACLRequest(_ request: UUID, for channelID: ChannelID) {
        aclRequests[channelID]?.removeValue(forKey: request)?.resume(returning: nil)
        if aclRequests[channelID]?.isEmpty == true { aclRequests[channelID] = nil }
    }

    /// The channel's password, if it has one we can see (needs Write on the channel).
    public func channelPassword(of channelID: ChannelID) async -> String? {
        await fetchACL(of: channelID).flatMap(ChannelPassword.current)
    }

    /// Sets or (with nil or "") removes the channel's password, keeping its other ACL entries.
    /// Returns false when the channel's ACL could not be read.
    @discardableResult
    public func setChannelPassword(_ password: String?, of channelID: ChannelID) async -> Bool {
        guard let acl = await fetchACL(of: channelID) else { return false }
        send(.acl, ChannelPassword.apply(password, to: acl))
        return true
    }

    // MARK: Moderation

    /// Kicks (or bans, which also kicks) a user. Needs Kick or Ban on the root channel.
    public func kick(_ userSession: SessionID, reason: String, ban: Bool = false) {
        var message = MumbleProto_UserRemove()
        message.session = userSession
        message.reason = reason
        if ban { message.ban = true }
        send(.userRemove, message)
    }

    /// Server mute and deafen (deafen implies mute; unmute lifts deafen). Needs MuteDeafen.
    public func setServerMute(_ userSession: SessionID, mute: Bool, deafen: Bool) {
        var message = MumbleProto_UserState()
        message.session = userSession
        message.mute = mute || deafen
        message.deaf = deafen
        send(.userState, message)
    }

    public func setPrioritySpeaker(_ userSession: SessionID, _ isPrioritySpeaker: Bool) {
        var message = MumbleProto_UserState()
        message.session = userSession
        message.prioritySpeaker = isPrioritySpeaker
        send(.userState, message)
    }

    /// Removes someone's comment. Needs ResetUserContent (or it's our own).
    public func resetComment(of userSession: SessionID) {
        var message = MumbleProto_UserState()
        message.session = userSession
        message.comment = ""
        send(.userState, message)
    }

    /// Removes someone's avatar. Needs ResetUserContent (or it's our own).
    public func resetAvatar(of userSession: SessionID) {
        var message = MumbleProto_UserState()
        message.session = userSession
        message.texture = Data()
        send(.userState, message)
    }

    // MARK: Statistics

    /// Asks for a user's connection statistics; they arrive as a `.userStatistics` event.
    public func requestStatistics(of userSession: SessionID) {
        var message = MumbleProto_UserStats()
        message.session = userSession
        statisticsRequests[userSession] = .now
        send(.userStats, message)
    }

    /// The user whose statistics this refusal is about, if it is one. Servers answer a
    /// statistics request with "no Enter permission" in the user's channel when we may not
    /// enter it (desktop Mumble just shows nothing then).
    func refusedStatistics(_ denial: MumbleProto_PermissionDenied) -> SessionID? {
        guard denial.type == .permission, denial.permission == Permissions.enter.rawValue else { return nil }
        let recent = ContinuousClock.now - .seconds(10)
        statisticsRequests = statisticsRequests.filter { $0.value > recent }
        let refused = statisticsRequests.keys.first { model.users[$0]?.channelID == denial.channelID }
        if let refused { statisticsRequests[refused] = nil }
        return refused
    }
}
