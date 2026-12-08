import Foundation
import MumbleCore
import Observation
import Synchronization

/// Per-user volume and mute that only change what you hear, like desktop Mumble's "Local Volume
/// Adjustment" and "Local Mute", and nicknames, friends and notes only you see. Nobody else is
/// told about them: they never leave this Mac.
///
/// Remembered by certificate hash, so they survive reconnects and name changes. Users without
/// a certificate (very rare) are remembered by name.
@MainActor @Observable
final class LocalUserSettings {
    struct Entry: Codable, Equatable {
        /// Gain in decibels, within `LocalUserSettings.volumeRange`.
        var volume: Double = 0
        var isMuted = false
        /// Your own name for this user, shown next to their real name.
        var nickname: String?
        var isFriend = false
        /// A note about a friend, only for you.
        var note: String?
        /// The friend's name when last seen (for a list of friends who aren't online).
        var friendName: String?
        /// When you marked them as a friend.
        var friendSince: Date?
    }

    static let volumeRange: ClosedRange<Double> = -30...30

    private(set) var entries: [String: Entry]
    @ObservationIgnored private let defaults: UserDefaults
    private static let defaultsKey = "LocalUserSettings"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        entries = defaults.data(forKey: Self.defaultsKey)
            .flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
    }

    static func key(for user: User) -> String {
        user.certificateHash.isEmpty ? "name:\(user.name)" : user.certificateHash
    }

    func entry(for user: User) -> Entry {
        var entry = entries[Self.key(for: user)] ?? Entry()
        if !Self.canBeFriend(user) {
            // Kept by name only, which anyone with that name on any server would match.
            entry.isFriend = false
            entry.note = nil
            entry.friendSince = nil
        }
        return entry
    }

    /// Only users with a certificate: that is what recognises them, on every server.
    static func canBeFriend(_ user: User) -> Bool {
        !user.certificateHash.isEmpty
    }

    func setVolume(_ volume: Double, for user: User) {
        var entry = entry(for: user)
        entry.volume = min(Self.volumeRange.upperBound, max(Self.volumeRange.lowerBound, volume))
        store(entry, for: user)
    }

    /// The nickname for a user, if one is set.
    func nickname(for user: User) -> String? {
        entries[Self.key(for: user)]?.nickname
    }

    /// Sets the nickname; empty removes it.
    func setNickname(_ nickname: String, for user: User) {
        var entry = entry(for: user)
        let trimmed = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        entry.nickname = trimmed.isEmpty ? nil : trimmed
        store(entry, for: user)
    }

    /// Marks someone as a friend (with an optional note), or no longer; that also drops the note.
    func setFriend(_ isFriend: Bool, note: String? = nil, for user: User) {
        guard Self.canBeFriend(user) else { return }
        var entry = entry(for: user)
        // Editing the note keeps the original date.
        entry.friendSince = isFriend ? entry.friendSince ?? .now : nil
        entry.isFriend = isFriend
        entry.friendName = isFriend ? user.name : nil
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        entry.note = isFriend && !trimmed.isEmpty ? trimmed : nil
        store(entry, for: user)
    }

    func setMuted(_ muted: Bool, for user: User) {
        var entry = entry(for: user)
        entry.isMuted = muted
        store(entry, for: user)
    }

    /// Linear playback gain per session; sessions that are left out play at 1, 0 means muted.
    func gains(for users: some Sequence<User>) -> [SessionID: Float] {
        var gains: [SessionID: Float] = [:]
        for user in users {
            guard let entry = entries[Self.key(for: user)] else { continue }
            gains[user.id] = entry.isMuted ? 0 : Float(pow(10, entry.volume / 20))
        }
        return gains
    }

    private func store(_ entry: Entry, for user: User) {
        entries[Self.key(for: user)] = entry == Entry() ? nil : entry
        if let data = try? JSONEncoder().encode(entries) {
            defaults.set(data, forKey: Self.defaultsKey)
        }
    }
}

/// Snapshot of `LocalUserSettings.gains` for the network threads that hand voice to the mixer.
final class LocalGains: Sendable {
    private let gains = Mutex<[SessionID: Float]>([:])

    func update(_ newGains: [SessionID: Float]) {
        gains.withLock { $0 = newGains }
    }

    /// 1 when nothing is set, 0 when muted.
    func gain(for session: SessionID) -> Float {
        gains.withLock { $0[session] ?? 1 }
    }
}
