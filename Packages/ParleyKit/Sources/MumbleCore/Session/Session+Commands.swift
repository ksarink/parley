import Foundation
import MumbleProto

/// Messages we send to the server.
extension Session {
    public func joinChannel(_ channelID: ChannelID) {
        guard let own = model.ownSession else { return }
        var message = MumbleProto_UserState()
        message.session = own
        message.channelID = channelID
        send(.userState, message)
    }

    /// Moves another user to a channel. Needs the Move permission; otherwise the server
    /// answers with PermissionDenied.
    public func moveUser(_ userSession: SessionID, to channelID: ChannelID) {
        var message = MumbleProto_UserState()
        message.session = userSession
        message.channelID = channelID
        send(.userState, message)
    }

    public func setSelfMute(_ mute: Bool, deafen: Bool) {
        guard let own = model.ownSession else { return }
        var message = MumbleProto_UserState()
        message.session = own
        message.selfMute = mute || deafen // deafened implies muted
        message.selfDeaf = deafen
        send(.userState, message)
    }

    /// Sets our own comment (HTML; empty removes it). The server may refuse one that is too long.
    public func setOwnComment(_ html: String) {
        guard let own = model.ownSession else { return }
        var message = MumbleProto_UserState()
        message.session = own
        message.comment = html
        send(.userState, message)
    }

    /// Registers our own user on the server under the current name, so the server recognises
    /// us by our certificate from now on. Needs a client certificate and the SelfRegister
    /// permission; the server answers with a `UserState` carrying our new user id, or with
    /// PermissionDenied.
    public func registerSelf() {
        guard let own = model.ownSession else { return }
        var message = MumbleProto_UserState()
        message.session = own
        message.userID = 0 // "register me"; the server assigns the real id
        send(.userState, message)
    }

    /// Replaces the access tokens (channel passwords) for this connection. Mumble sends them
    /// in an `Authenticate` message that carries only tokens; the server re-evaluates which
    /// channels we may enter.
    public func setAccessTokens(_ tokens: [String]) {
        var message = MumbleProto_Authenticate()
        message.tokens = tokens
        send(.authenticate, message)
    }

    /// Asks the server for the full comments of these users; they arrive as `UserState` updates.
    public func requestComments(of sessions: [SessionID]) {
        guard !sessions.isEmpty else { return }
        var message = MumbleProto_RequestBlob()
        message.sessionComment = sessions
        send(.requestBlob, message)
    }

    /// Asks the server for these users' avatars; they arrive as `UserState` updates.
    public func requestAvatars(of sessions: [SessionID]) {
        guard !sessions.isEmpty else { return }
        var message = MumbleProto_RequestBlob()
        message.sessionTexture = sessions
        send(.requestBlob, message)
    }

    /// Sets our own avatar (PNG or JPEG; empty removes it). The server refuses images larger
    /// than its image message limit (`ServerInfo.imageMessageLength`).
    public func setOwnAvatar(_ image: Data) {
        guard let own = model.ownSession else { return }
        var message = MumbleProto_UserState()
        message.session = own
        message.texture = image
        send(.userState, message)
    }

    /// Asks the server for the full descriptions of these channels; they arrive as
    /// `ChannelState` updates.
    public func requestChannelDescriptions(of channels: [ChannelID]) {
        guard !channels.isEmpty else { return }
        var message = MumbleProto_RequestBlob()
        message.channelDescription = channels
        send(.requestBlob, message)
    }

    public func sendTextMessage(_ text: String, toChannel channelID: ChannelID) {
        var message = MumbleProto_TextMessage()
        message.channelID = [channelID]
        message.message = text
        send(.textMessage, message)
    }

    // MARK: - Handshake

    func sendVersion() {
        var message = MumbleProto_Version()
        message.versionV1 = ProtocolVersion.client.v1
        message.versionV2 = ProtocolVersion.client.v2
        message.release = "Parley"
        message.os = "macOS"
        message.osVersion = ProcessInfo.processInfo.operatingSystemVersionString
        send(.version, message)
    }

    func sendAuthenticate() {
        var message = MumbleProto_Authenticate()
        message.username = configuration.username
        if !configuration.password.isEmpty { message.password = configuration.password }
        message.tokens = configuration.accessTokens
        message.opus = true
        send(.authenticate, message)
    }
}
