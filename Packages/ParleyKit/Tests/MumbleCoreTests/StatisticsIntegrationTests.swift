import Foundation
import Testing
@testable import MumbleCore

/// User statistics against the local docker servers (Tools/test-server). Enable with
/// PARLEY_INTEGRATION=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLEY_INTEGRATION"] == "1"), .serialized)
struct StatisticsIntegrationTests {
    private func eventually(timeout: Duration = .seconds(5), _ check: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await check() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await check()
    }

    /// Statistics of someone in a channel we may not enter are refused; that refusal must not
    /// reach the user as "You don't have permission to do that".
    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func refusedStatisticsAreNotAnError(port: UInt16) async throws {
        try await AdminLock.shared.withLock {
            let admin = Session(configuration: SessionConfiguration(
                address: ServerAddress(host: "127.0.0.1", port: port),
                username: "SuperUser", password: "parley-dev", identity: nil, trust: TrustAllServers()
            ))
            Task { await admin.connect() }
            #expect(await eventually { await admin.state == .connected })
            let name = "parley-stats-locked"
            if await !admin.model.channels.values.contains(where: { $0.name == name }) {
                await admin.createChannel(named: name, in: ServerModel.rootChannelID)
            }
            #expect(await eventually { await admin.model.channels.values.contains { $0.name == name } })
            let channelID = try #require(await admin.model.channels.values.first { $0.name == name }?.id)
            #expect(await admin.setChannelPassword("secret", of: channelID))
            await admin.joinChannel(channelID)
            #expect(await eventually { await admin.model.ownUser?.channelID == channelID })
            let adminSession = try #require(await admin.model.ownSession)

            let viewer = Session(configuration: SessionConfiguration(
                address: ServerAddress(host: "127.0.0.1", port: port),
                username: "parley-stats-viewer-\(port)", identity: nil, trust: TrustAllServers()
            ))
            let (events, continuation) = AsyncStream.makeStream(of: String.self)
            Task {
                for await event in viewer.events {
                    switch event {
                    case .userStatisticsDenied(let session): continuation.yield("denied \(session)")
                    case .permissionDenied(let text): continuation.yield("error \(text)")
                    default: break
                    }
                }
            }
            Task { await viewer.connect() }
            #expect(await eventually { await viewer.state == .connected })
            #expect(await eventually { await viewer.model.users[adminSession]?.channelID == channelID })

            await viewer.requestStatistics(of: adminSession)
            let first = await withTaskGroup(of: String?.self) { group in
                group.addTask { await events.first { _ in true } }
                group.addTask { try? await Task.sleep(for: .seconds(5)); return nil }
                let result = await group.next() ?? nil
                group.cancelAll()
                return result
            }
            #expect(first == "denied \(adminSession)")

            await viewer.disconnect()
            await admin.disconnect()
        }
    }
}
