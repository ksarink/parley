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
            // Per user and picture: the same picture can come back (set again after removing it).
            if user.hasUnfetchedAvatar, let hash = user.avatarHash {
                if requestedAvatars[user.id] != hash {
                    requestedAvatars[user.id] = hash
                    toFetch.append(user.id)
                }
            } else {
                requestedAvatars[user.id] = nil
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
        for gone in requestedAvatars.keys where model.users[gone] == nil {
            requestedAvatars[gone] = nil
        }
        if !toFetch.isEmpty {
            let session = session
            Task { await session.requestAvatars(of: toFetch) }
        }
        syncOwnAvatar()
    }

    /// Only the avatar set in Settings for this identity is ever used: a server's avatar for us
    /// is never taken over. On connect the server gets ours, or, if we have none, its own
    /// avatar for us is removed.
    private func syncOwnAvatar() {
        guard state == .connected, let own = ownUser, !sentOwnAvatar else { return }
        sentOwnAvatar = true
        let session = session
        if let stored = avatarStore.avatar(for: identityID) {
            guard own.avatarHash != AvatarImage.hash(stored), own.avatar != stored else { return }
            Task { await session.setOwnAvatar(stored) }
        } else if own.hasAvatar {
            Task { await session.setOwnAvatar(Data()) }
        }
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
