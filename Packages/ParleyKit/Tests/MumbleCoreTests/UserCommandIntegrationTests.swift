import Foundation
import MumbleProto
import Testing
@testable import MumbleCore

/// Commands about other users (moving, comments) against the local docker servers
/// (Tools/test-server). Enable with PARLEY_INTEGRATION=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLEY_INTEGRATION"] == "1"), .serialized)
struct UserCommandIntegrationTests {
    private func session(port: UInt16, username: String) -> Session {
        Session(configuration: SessionConfiguration(
            address: ServerAddress(host: "127.0.0.1", port: port),
            username: username, identity: nil, trust: TrustAllServers()
        ))
    }

    /// Polls `check` until it returns true or the timeout passes.
    private func eventually(timeout: Duration = .seconds(5), _ check: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await check() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await check()
    }

    /// SuperUser may move others; an unregistered user may not (the server answers with
    /// PermissionDenied, which also proves the request was understood).
    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func movingUsersNeedsPermission(port: UInt16) async throws {
        try await AdminLock.shared.withLock {
            let admin = Session(configuration: SessionConfiguration(
                address: ServerAddress(host: "127.0.0.1", port: port),
                username: "SuperUser", password: "parley-dev", identity: nil, trust: TrustAllServers()
            ))
            Task { await admin.connect() }
            #expect(await eventually { await admin.state == .connected })

            // A permanent channel to move into (kept in the server's data volume between runs).
            let channelName = "parley-move-test"
            if await !admin.model.channels.values.contains(where: { $0.name == channelName }) {
                var create = MumbleProto_ChannelState()
                create.parent = ServerModel.rootChannelID
                create.name = channelName
                await admin.send(.channelState, create)
            }
            #expect(await eventually { await admin.model.channels.values.contains { $0.name == channelName } })
            let channelID = try #require(await admin.model.channels.values.first { $0.name == channelName }?.id)

            let mover = session(port: port, username: "parley-mover-\(port)")
            let (denials, continuation) = AsyncStream.makeStream(of: String.self)
            Task {
                for await event in mover.events {
                    if case .permissionDenied(let text) = event { continuation.yield(text) }
                }
            }
            Task { await mover.connect() }
            #expect(await eventually { await mover.state == .connected })
            let target = session(port: port, username: "parley-moved-\(port)")
            Task { await target.connect() }
            #expect(await eventually { await target.state == .connected })
            let targetSession = try #require(await target.model.ownSession)
            #expect(await eventually { await mover.model.users[targetSession] != nil })

            // Not allowed for an unregistered user.
            await mover.moveUser(targetSession, to: channelID)
            let denial = await withTaskGroup(of: String?.self) { group in
                group.addTask { await denials.first { _ in true } }
                group.addTask { try? await Task.sleep(for: .seconds(5)); return nil }
                let result = await group.next() ?? nil
                group.cancelAll()
                return result
            }
            #expect(denial != nil)
            #expect(await target.model.ownUser?.channelID == ServerModel.rootChannelID)

            // Allowed for SuperUser; everyone sees the move.
            await admin.moveUser(targetSession, to: channelID)
            #expect(await eventually { await target.model.ownUser?.channelID == channelID })
            #expect(await eventually { await mover.model.users[targetSession]?.channelID == channelID })

            await target.disconnect()
            await mover.disconnect()
            await admin.disconnect()
        }
    }

    /// Long comments reach other clients only as a hash; RequestBlob fetches the text.
    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func longCommentIsFetchedOnRequest(port: UInt16) async throws {
        let author = session(port: port, username: "parley-author-\(port)")
        Task { await author.connect() }
        #expect(await eventually { await author.state == .connected })
        let comment = "<p>" + String(repeating: "A long comment. ", count: 20) + "</p>"
        let authorSession = try #require(await author.model.ownSession)
        await author.setOwnComment(comment)

        let reader = session(port: port, username: "parley-reader-\(port)")
        Task { await reader.connect() }
        #expect(await eventually { await reader.state == .connected })
        #expect(await eventually { await reader.model.users[authorSession]?.hasUnfetchedComment == true })

        await reader.requestComments(of: [authorSession])
        #expect(await eventually { await reader.model.users[authorSession]?.comment == comment })

        // Removing it reaches others too.
        await author.setOwnComment("")
        #expect(await eventually {
            let user = await reader.model.users[authorSession]
            return user?.comment.isEmpty == true && user?.commentHash == nil
        })

        await reader.disconnect()
        await author.disconnect()
    }

    /// Long channel descriptions reach clients only as a hash; RequestBlob fetches the text.
    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func longChannelDescriptionIsFetchedOnRequest(port: UInt16) async throws {
        try await AdminLock.shared.withLock {
            let admin = Session(configuration: SessionConfiguration(
                address: ServerAddress(host: "127.0.0.1", port: port),
                username: "SuperUser", password: "parley-dev", identity: nil, trust: TrustAllServers()
            ))
            Task { await admin.connect() }
            #expect(await eventually { await admin.state == .connected })
            let channelName = "parley-description-test"
            if await !admin.model.channels.values.contains(where: { $0.name == channelName }) {
                var create = MumbleProto_ChannelState()
                create.parent = ServerModel.rootChannelID
                create.name = channelName
                await admin.send(.channelState, create)
            }
            #expect(await eventually { await admin.model.channels.values.contains { $0.name == channelName } })
            let channelID = try #require(await admin.model.channels.values.first { $0.name == channelName }?.id)

            // Unique per run, so the server really sends a new hash.
            let description = "<p>Run \(UUID().uuidString): " + String(repeating: "A long description. ", count: 20) + "</p>"
            var update = MumbleProto_ChannelState()
            update.channelID = channelID
            update.description_p = description
            await admin.send(.channelState, update)
            // Even the sender gets a long description back only as its hash.
            #expect(await eventually { await admin.model.channels[channelID]?.hasUnfetchedDescription == true })

            let reader = session(port: port, username: "parley-description-reader-\(port)")
            Task { await reader.connect() }
            #expect(await eventually { await reader.state == .connected })
            #expect(await eventually { await reader.model.channels[channelID]?.hasUnfetchedDescription == true })

            await reader.requestChannelDescriptions(of: [channelID])
            #expect(await eventually { await reader.model.channels[channelID]?.description == description })

            await reader.disconnect()
            await admin.disconnect()
        }
    }
}
