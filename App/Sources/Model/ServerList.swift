import Foundation
import MumbleCore
import Observation

/// A server the user connected to: address plus the name they used there. Passwords are never
/// stored.
struct SavedServer: Codable, Hashable, Identifiable {
    var host: String
    var port: UInt16
    var username: String
    /// Identity used last time; nil means the default one.
    var identityID: UUID?

    /// Same server and name, regardless of how the host was capitalised.
    var id: String { "\(username)@\(host.lowercased()):\(port)" }

    init(host: String, port: UInt16, username: String, identityID: UUID? = nil) {
        self.host = host.trimmingCharacters(in: .whitespaces)
        self.port = port
        self.username = username.trimmingCharacters(in: .whitespaces)
        self.identityID = identityID
    }

    init(_ form: ConnectForm) {
        self.init(host: form.host, port: form.port, username: form.username, identityID: form.identityID)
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
        // A favorite remembers the identity used last, too.
        if let index = favorites.firstIndex(where: { $0.id == server.id }) { favorites[index].identityID = server.identityID }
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

/// Live ping and user count for the servers on the start screen, refreshed while it is shown.
@MainActor @Observable
final class ServerStatusMonitor {
    enum Status: Equatable {
        case reachable(ServerPingResult)
        /// No answer: the server is down, or UDP is blocked on the way.
        case unreachable
    }

    /// Keyed by `key(_:)`; missing until the first ping finished.
    private(set) var statuses: [ServerAddress: Status] = [:]
    @ObservationIgnored private var misses: [ServerAddress: Int] = [:]

    static let interval: Duration = .seconds(10)

    func status(of server: SavedServer) -> Status? {
        statuses[Self.key(ServerAddress(host: server.host, port: server.port))]
    }

    /// Pings the servers now and every `interval` until the task is cancelled.
    func run(for servers: [SavedServer]) async {
        let addresses = Set(servers.map { Self.key(ServerAddress(host: $0.host, port: $0.port)) })
        while !Task.isCancelled {
            await withTaskGroup(of: (ServerAddress, ServerPingResult?).self) { group in
                for address in addresses {
                    group.addTask { (address, await ServerPing.ping(address)) }
                }
                for await (address, result) in group where !Task.isCancelled {
                    record(result, for: address)
                }
            }
            try? await Task.sleep(for: Self.interval)
        }
    }

    private func record(_ result: ServerPingResult?, for address: ServerAddress) {
        if let result {
            misses[address] = 0
            statuses[address] = .reachable(result)
            return
        }
        // One lost datagram shouldn't flip a known server to unreachable.
        let missed = (misses[address] ?? 0) + 1
        misses[address] = missed
        if missed >= 2 || statuses[address] == nil { statuses[address] = .unreachable }
    }

    private static func key(_ address: ServerAddress) -> ServerAddress {
        ServerAddress(host: address.host.lowercased(), port: address.port)
    }
}
