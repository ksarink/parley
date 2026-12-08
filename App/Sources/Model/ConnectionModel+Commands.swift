import Foundation
import MumbleCore
import MumbleRichText

/// Commands about ourselves and other users: mute/deafen, registration, access tokens,
/// local volume, comments and descriptions.
extension ConnectionModel {
    // MARK: Access tokens and registration

    var accessTokens: [String] { accessTokenStore.tokens(for: address) }

    /// Stores the tokens for this server and sends them; the server re-evaluates the channels.
    func setAccessTokens(_ tokens: [String]) {
        let cleaned = accessTokenStore.setTokens(tokens, for: address)
        let session = session
        Task { await session.setAccessTokens(cleaned) }
    }

    /// Registers us on the server under the current name.
    func registerSelf() {
        let session = session
        Task { await session.registerSelf() }
    }

    func toggleSelfMute() {
        guard let own = ownUser else { return }
        let mute = !own.isSelfMuted
        // Unmuting also undeafens, as in desktop Mumble.
        let deafen = mute ? own.isSelfDeafened : false
        let session = session
        Task { await session.setSelfMute(mute, deafen: deafen) }
    }

    func toggleSelfDeafen() {
        guard let own = ownUser else { return }
        let deafen = !own.isSelfDeafened
        let session = session
        Task { await session.setSelfMute(deafen || own.isSelfMuted, deafen: deafen) }
    }

    // MARK: Other users

    /// Moves a user (or ourselves) to a channel, e.g. after dragging them there.
    func move(_ userID: SessionID, to channelID: ChannelID) {
        guard let user = model.users[userID], user.channelID != channelID,
              model.channels[channelID] != nil else { return }
        if userID == model.ownSession {
            join(channelID)
            return
        }
        let session = session
        Task { await session.moveUser(userID, to: channelID) }
    }

    func setLocalVolume(_ volume: Double, for user: User) {
        localUsers.setVolume(volume, for: user)
        updateLocalGains()
    }

    func setLocallyMuted(_ muted: Bool, for user: User) {
        localUsers.setMuted(muted, for: user)
        updateLocalGains()
    }

    /// Sets our comment from plain text (line breaks kept); empty removes it.
    func setOwnComment(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let html = RichText.html(fromPlainText: trimmed)
        let session = session
        Task { await session.setOwnComment(html) }
    }

    /// Fetches the channel's description if the server only sent its hash.
    func fetchDescription(of channel: Channel) {
        guard channel.hasUnfetchedDescription else { return }
        let session = session
        Task { await session.requestChannelDescriptions(of: [channel.id]) }
    }

    /// Fetches the user's comment if the server only sent its hash.
    func fetchComment(of user: User) {
        guard user.hasUnfetchedComment else { return }
        let session = session
        Task { await session.requestComments(of: [user.id]) }
    }

    func updateLocalGains() {
        localGains.update(localUsers.gains(for: model.users.values))
    }
}
