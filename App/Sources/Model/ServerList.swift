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
    /// Name from the public server list, for servers found there.
    var name: String?

    /// Same server and name, regardless of how the host was capitalised.
    var id: String { "\(username)@\(host.lowercased()):\(port)" }

    init(host: String, port: UInt16, username: String, identityID: UUID? = nil, name: String? = nil) {
        self.host = host.trimmingCharacters(in: .whitespaces)
        self.port = port
        self.username = username.trimmingCharacters(in: .whitespaces)
        self.identityID = identityID
        self.name = name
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
    /// Finds a server's name in the public server list.
    @ObservationIgnored var publicName: (ServerAddress) -> String? = { _ in nil }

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
            favorites.append(named(server))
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
        let server = named(server)
        history.removeAll { $0.id == server.id }
        history.insert(server, at: 0)
        // A favorite remembers the identity used last, too.
        if let index = favorites.firstIndex(where: { $0.id == server.id }) { favorites[index].identityID = server.identityID }
        // Keep enough that favorites don't push real recents out.
        history = Array(history.prefix(Self.maxRecents + favorites.count))
        save()
    }

    /// The server with the name it was saved under before, or its public one.
    private func named(_ server: SavedServer) -> SavedServer {
        var server = server
        server.name = server.name
            ?? (favorites + history).first { $0.id == server.id }?.name
            ?? publicName(ServerAddress(host: server.host, port: server.port))
        return server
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
    /// Each server's certificate, keyed by `key(_:)`; missing until checked.
    private(set) var certificates: [ServerAddress: ServerCertificateDetails] = [:]
    @ObservationIgnored private var certificateChecked: [ServerAddress: ContinuousClock.Instant] = [:]

    /// How often a server's certificate is checked again. Each check is a TCP connection,
    /// which servers count towards their automatic ban, so not often.
    static let certificateInterval: Duration = .seconds(30 * 60)
    @ObservationIgnored private var misses: [ServerAddress: Int] = [:]

    static let interval: Duration = .seconds(10)

    func status(of server: SavedServer) -> Status? {
        statuses[Self.key(ServerAddress(host: server.host, port: server.port))]
    }

    func certificate(of server: SavedServer) -> ServerCertificateDetails? {
        certificates[Self.key(ServerAddress(host: server.host, port: server.port))]
    }

    /// Pings the servers now and every `interval`, and checks their certificates now and
    /// every `certificateInterval`, until the task is cancelled.
    func run(for servers: [SavedServer]) async {
        let addresses = Set(servers.map { Self.key(ServerAddress(host: $0.host, port: $0.port)) })
        async let certificateChecks: Void = checkCertificates(of: addresses)
        await ping(addresses)
        await certificateChecks
    }

    private func checkCertificates(of addresses: Set<ServerAddress>) async {
        while !Task.isCancelled {
            for address in addresses where !Task.isCancelled {
                if let last = certificateChecked[address], ContinuousClock.now - last < Self.certificateInterval { continue }
                // Only if the server answered its ping: no TCP connections to servers that are down.
                guard case .reachable = statuses[address] else { continue }
                certificateChecked[address] = .now
                if let certificate = await CertificateProbe.check(address) {
                    certificates[address] = certificate
                }
            }
            // Soon again while servers wait for their first ping answer; rarely after that.
            let waiting = addresses.contains { certificateChecked[$0] == nil }
            try? await Task.sleep(for: .seconds(waiting ? 2 : 15))
        }
    }

    private func ping(_ addresses: Set<ServerAddress>) async {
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
