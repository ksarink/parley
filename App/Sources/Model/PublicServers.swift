import Foundation
import MumbleCore
import Observation

/// Mumble's public server list, loaded when it is first shown. User counts and ping times are
/// off until the user wants them: getting them means contacting every server in the list.
@MainActor @Observable
final class PublicServers {
    private(set) var servers: [PublicServer] = []
    private(set) var isLoading = false
    private(set) var loadFailed = false
    /// Missing until a server's first ping finished.
    private(set) var statuses: [ServerAddress: ServerStatusMonitor.Status] = [:]

    var showsStatus = UserDefaults.standard.bool(forKey: "PublicServersShowStatus") {
        didSet { UserDefaults.standard.set(showsStatus, forKey: "PublicServersShowStatus") }
    }

    @ObservationIgnored private var loadedAt: Date?
    /// Desktop Mumble keeps the list for a day, too.
    private static let maxAge: TimeInterval = 24 * 60 * 60
    /// Time between two pings, like desktop Mumble: the whole list takes about 15 seconds.
    private static let pingSpacing: Duration = .milliseconds(50)
    private static let pingInterval: Duration = .seconds(30)

    func name(of address: ServerAddress) -> String? {
        let address = ServerAddress(host: address.host.lowercased(), port: address.port)
        return servers.first { $0.address == address }?.name
    }

    /// Loads the list unless there is a recent one. After an error, an older list stays.
    func load() async {
        if let loadedAt, Date.now.timeIntervalSince(loadedAt) < Self.maxAge { return }
        guard !isLoading else { return }
        isLoading = true
        loadFailed = false
        defer { isLoading = false }
        do {
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
            // Random order, like desktop Mumble: some operators pick names that sort first.
            servers = try await PublicServerDirectory.fetch(userAgent: "Parley/\(version)").shuffled()
            loadedAt = .now
        } catch {
            loadFailed = !Task.isCancelled
        }
    }

    /// Pings all servers again and again, spread out over time, until the task is cancelled.
    func runPings() async {
        while !Task.isCancelled {
            await pingAll()
            try? await Task.sleep(for: Self.pingInterval)
        }
    }

    private func pingAll() async {
        await withTaskGroup(of: (ServerAddress, ServerPingResult?)?.self) { group in
            for (index, server) in servers.enumerated() {
                let address = server.address
                group.addTask {
                    do { try await Task.sleep(for: Self.pingSpacing * index) } catch { return nil }
                    return (address, await ServerPing.ping(address, timeout: .seconds(3)))
                }
            }
            // Shown a few at a time, so the table isn't rebuilt for every answer.
            var pending: [ServerAddress: ServerPingResult?] = [:]
            var shownAt = ContinuousClock.now
            for await answer in group where !Task.isCancelled {
                guard let (address, result) = answer else { continue }
                pending.updateValue(result, forKey: address)
                if ContinuousClock.now - shownAt > .milliseconds(500) {
                    show(pending)
                    pending = [:]
                    shownAt = .now
                }
            }
            if !Task.isCancelled { show(pending) }
        }
    }

    private func show(_ results: [ServerAddress: ServerPingResult?]) {
        var updated = statuses
        for (address, result) in results {
            updated[address] = result.map { .reachable($0) } ?? .unreachable
        }
        statuses = updated
    }
}
