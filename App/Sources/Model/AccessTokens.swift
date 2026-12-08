import Foundation
import MumbleCore
import Observation

/// Access tokens (channel passwords) per server, like desktop Mumble keeps them. They are
/// sent when connecting and whenever they change.
///
/// Stored in the app's preferences, as desktop Mumble stores them in its database: they are
/// shared passwords for channels, not account passwords.
@MainActor @Observable
final class AccessTokenStore {
    private(set) var tokensByServer: [String: [String]]
    @ObservationIgnored private let defaults: UserDefaults
    private static let defaultsKey = "AccessTokens"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        tokensByServer = defaults.dictionary(forKey: Self.defaultsKey) as? [String: [String]] ?? [:]
    }

    func tokens(for address: ServerAddress) -> [String] {
        tokensByServer[Self.key(address)] ?? []
    }

    /// Stores the list (trimmed, empty and duplicate entries removed) and returns it.
    @discardableResult
    func setTokens(_ tokens: [String], for address: ServerAddress) -> [String] {
        var seen = Set<String>()
        let cleaned = tokens
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        tokensByServer[Self.key(address)] = cleaned.isEmpty ? nil : cleaned
        defaults.set(tokensByServer, forKey: Self.defaultsKey)
        return cleaned
    }

    private static func key(_ address: ServerAddress) -> String {
        "\(address.host.lowercased()):\(address.port)"
    }
}
