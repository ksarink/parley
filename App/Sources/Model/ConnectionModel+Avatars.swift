import AppKit
import Foundation
import MumbleCore

/// Avatars: fetching and decoding everyone's, and sending our own.
extension ConnectionModel {
    /// Fetches avatars the server only announced, decodes changed ones, and sends our own
    /// once connected (the server forgets it for unregistered users).
    func updateAvatars() {
        var toFetch: [SessionID] = []
        for user in model.users.values {
            if user.hasUnfetchedAvatar, let hash = user.avatarHash, requestedAvatars.insert(hash).inserted {
                toFetch.append(user.id)
            }
            if user.avatar != avatarSources[user.id] {
                avatarSources[user.id] = user.avatar
                avatarImages[user.id] = user.avatar.flatMap(NSImage.init(data:))
            }
        }
        for gone in avatarSources.keys where model.users[gone] == nil {
            avatarSources[gone] = nil
            avatarImages[gone] = nil
        }
        if !toFetch.isEmpty {
            let session = session
            Task { await session.requestAvatars(of: toFetch) }
        }
        sendStoredAvatarIfNeeded()
    }

    /// Our remembered avatar for this identity, if the server doesn't have it already.
    private func sendStoredAvatarIfNeeded() {
        guard !sentOwnAvatar, state == .connected, let own = ownUser else { return }
        sentOwnAvatar = true
        guard let stored = avatarStore.avatar(for: identityID), own.avatarHash != AvatarImage.hash(stored),
              own.avatar != stored else { return }
        let session = session
        Task { await session.setOwnAvatar(stored) }
    }

    /// Sets our avatar from an image file's contents: prepared for the server, sent, and
    /// remembered for this identity.
    func setOwnAvatar(fromImage data: Data) throws {
        let limit = serverInfo.imageMessageLength.map(Int.init)
        let prepared = try AvatarImage.prepare(data, limit: limit)
        if let identityID { try avatarStore.setAvatar(prepared, for: identityID) }
        let session = session
        Task { await session.setOwnAvatar(prepared) }
    }

    func removeOwnAvatar() {
        if let identityID { try? avatarStore.setAvatar(nil, for: identityID) }
        let session = session
        Task { await session.setOwnAvatar(Data()) }
    }
}
