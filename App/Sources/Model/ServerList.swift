import Foundation
import MumbleCore
import Observation

/// A server the user connected to: address plus the name they used there. Passwords are never
/// stored.
struct SavedServer: Codable, Hashable, Identifiable {
    var host: String
    var port: UInt16
    var username: String

    /// Same server and name, regardless of how the host was capitalised.
    var id: String { "\(username)@\(host.lowercased()):\(port)" }

    init(host: String, port: UInt16, username: String) {
        self.host = host.trimmingCharacters(in: .whitespaces)
        self.port = port
        self.username = username.trimmingCharacters(in: .whitespaces)
    }

    init(_ form: ConnectForm) {
        self.init(host: form.host, port: form.port, username: form.username)
    }
}

/// Favorite servers (in the user's order) and recently used ones (newest first).
@MainActor @Observable
final class ServerList {
    private(set) var favorites: [SavedServer] = []
    /// Recent servers that aren't favorites.
    var recents: [SavedServer] { history.filter { !isFavorite($0) } }

    /// Every successful connection, newest first, including favorites.
    private var history: [SavedServer] = []
    private let defaults: UserDefaults

    static let maxRecents = 10
    private static let favoritesKey = "FavoriteServers"
    private static let historyKey = "RecentServers"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        favorites = Self.load(Self.favoritesKey, from: defaults)
        history = Self.load(Self.historyKey, from: defaults)
    }

    func isFavorite(_ server: SavedServer) -> Bool {
        favorites.contains { $0.id == server.id }
    }

    func toggleFavorite(_ server: SavedServer) {
        if isFavorite(server) {
            favorites.removeAll { $0.id == server.id }
        } else {
            favorites.append(server)
        }
        save()
    }

    func moveFavorites(from source: IndexSet, to destination: Int) {
        favorites.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// Removes it from favorites if it is one, otherwise from the recent list.
    func remove(_ server: SavedServer) {
        if isFavorite(server) {
            favorites.removeAll { $0.id == server.id }
        } else {
            history.removeAll { $0.id == server.id }
        }
        save()
    }

    /// Called once a connection succeeded.
    func recordConnection(to server: SavedServer) {
        history.removeAll { $0.id == server.id }
        history.insert(server, at: 0)
        // Keep enough that favorites don't push real recents out.
        history = Array(history.prefix(Self.maxRecents + favorites.count))
        save()
    }

    private func save() {
        let encoder = JSONEncoder()
        defaults.set(try? encoder.encode(favorites), forKey: Self.favoritesKey)
        defaults.set(try? encoder.encode(history), forKey: Self.historyKey)
    }

    private static func load(_ key: String, from defaults: UserDefaults) -> [SavedServer] {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([SavedServer].self, from: $0) } ?? []
    }
}
