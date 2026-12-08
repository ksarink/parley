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

    /// The identity's avatar decides what the server shows: ours is sent if the server has
    /// another one (or none), and removed if we removed it. An identity that never had one
    /// chosen in Parley takes over the server's (a registered user's, set in another client).
    private func syncOwnAvatar() {
        guard state == .connected, let own = ownUser, let identityID else { return }
        switch avatarStore.choice(for: identityID) {
        case .image(let stored):
            guard !sentOwnAvatar else { return }
            sentOwnAvatar = true
            guard own.avatarHash != AvatarImage.hash(stored), own.avatar != stored else { return }
            let session = session
            Task { await session.setOwnAvatar(stored) }
        case .removed:
            guard !sentOwnAvatar else { return }
            sentOwnAvatar = true
            guard own.hasAvatar else { return }
            let session = session
            Task { await session.setOwnAvatar(Data()) }
        case .unset:
            // Arrives after the fetch; until then there's only the hash.
            if let avatar = own.avatar, !avatar.isEmpty {
                try? avatarStore.setAvatar(avatar, for: identityID)
            }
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
