import Foundation
import MumbleProto
import Testing
@testable import MumbleCore

/// Channels, moderation, private messages and statistics against the local docker servers
/// (Tools/test-server). Enable with PARLEY_INTEGRATION=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLEY_INTEGRATION"] == "1"), .serialized)
struct AdministrationIntegrationTests {
    private func session(port: UInt16, username: String, password: String = "", tokens: [String] = []) -> Session {
        Session(configuration: SessionConfiguration(
            address: ServerAddress(host: "127.0.0.1", port: port),
            username: username, password: password, accessTokens: tokens, identity: nil, trust: TrustAllServers()
        ))
    }

    private func eventually(timeout: Duration = .seconds(5), _ check: () async -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if await check() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await check()
    }

    private func connected(_ session: Session) async -> Bool {
        Task { await session.connect() }
        return await eventually { await session.state == .connected }
    }

    private func admin(port: UInt16) -> Session {
        session(port: port, username: "SuperUser", password: "parley-dev")
    }

    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func permissionsAndTLSAreKnown(port: UInt16) async throws {
        try await AdminLock.shared.withLock {
            let admin = admin(port: port)
            #expect(await connected(admin))
            let user = session(port: port, username: "parley-perm-\(port)")
            #expect(await connected(user))
            defer { Task { await admin.disconnect(); await user.disconnect() } }

            #expect(await eventually { await admin.model.can([.kick, .ban, .write]) })
            #expect(await eventually { await user.model.can(.enter) })
            #expect(await !user.model.can(.kick))
            // Every channel is asked about after connecting.
            #expect(await eventually {
                let model = await user.model
                return model.channels.keys.allSatisfy { model.permissions[$0] != nil }
            })
            #expect(await admin.serverInfo.tls.hasPrefix("TLS 1."))
        }
    }

    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func createsEditsProtectsAndDeletesChannels(port: UInt16) async throws {
        try await AdminLock.shared.withLock {
            let admin = admin(port: port)
            #expect(await connected(admin))
            defer { Task { await admin.disconnect() } }
            let name = "parley-admin-test-\(UUID().uuidString.prefix(6))"

            await admin.createChannel(named: name, in: ServerModel.rootChannelID, description: "first")
            #expect(await eventually { await admin.model.channels.values.contains { $0.name == name } })
            let id = try #require(await admin.model.channels.values.first { $0.name == name }?.id)
            #expect(await eventually { await admin.model.can(.write, in: id) })

            await admin.editChannel(id, name: name + "-renamed", description: "second")
            #expect(await eventually {
                let channel = await admin.model.channels[id]
                return channel?.name == name + "-renamed" && channel?.description == "second"
            })

            // Password: set, read back, and a user without the token can't enter.
            #expect(await admin.setChannelPassword("secret", of: id))
            #expect(await eventually { await admin.channelPassword(of: id) == "secret" })
            let guest = session(port: port, username: "parley-guest-\(port)")
            #expect(await connected(guest))
            #expect(await eventually { await guest.model.channels[id]?.canEnter == false })
            await guest.setAccessTokens(["secret"])
            #expect(await eventually { await guest.model.channels[id]?.canEnter == true })
            await guest.disconnect()

            #expect(await admin.setChannelPassword(nil, of: id))
            #expect(await eventually { await admin.channelPassword(of: id) == nil })

            // Move under another channel, then delete both.
            await admin.createChannel(named: name + "-parent", in: ServerModel.rootChannelID)
            #expect(await eventually { await admin.model.channels.values.contains { $0.name == name + "-parent" } })
            let parent = try #require(await admin.model.channels.values.first { $0.name == name + "-parent" }?.id)
            await admin.editChannel(id, position: 7, parent: parent)
            #expect(await eventually {
                let channel = await admin.model.channels[id]
                return channel?.parentID == parent && channel?.position == 7
            })
            await admin.removeChannel(parent)
            #expect(await eventually {
                let channels = await admin.model.channels
                return channels[parent] == nil && channels[id] == nil
            })
        }
    }

    /// By default only registered users may make temporary channels, so this uses SuperUser.
    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func temporaryChannelVanishesWhenEmpty(port: UInt16) async throws {
        try await AdminLock.shared.withLock { try await temporaryChannel(port: port) }
    }

    private func temporaryChannel(port: UInt16) async throws {
        let user = admin(port: port)
        #expect(await connected(user))
        let name = "parley-temp-\(UUID().uuidString.prefix(6))"
        await user.createChannel(named: name, in: ServerModel.rootChannelID, temporary: true)
        #expect(await eventually { await user.model.channels.values.contains { $0.name == name && $0.isTemporary } })
        let id = try #require(await user.model.channels.values.first { $0.name == name }?.id)
        // The server moves the creator in; leaving removes it.
        #expect(await eventually { await user.model.ownUser?.channelID == id })
        await user.joinChannel(ServerModel.rootChannelID)
        #expect(await eventually { await user.model.channels[id] == nil })
        await user.disconnect()
    }

    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func privateAndTreeMessagesArrive(port: UInt16) async throws {
        let sender = session(port: port, username: "parley-pm-sender-\(port)")
        let receiver = session(port: port, username: "parley-pm-receiver-\(port)")
        let (messages, continuation) = AsyncStream.makeStream(of: ChatMessage.self)
        Task {
            for await event in receiver.events {
                if case .textMessage(let message) = event { continuation.yield(message) }
            }
        }
        #expect(await connected(sender))
        #expect(await connected(receiver))
        defer { Task { await sender.disconnect(); await receiver.disconnect() } }
        let receiverSession = try #require(await receiver.model.ownSession)

        await sender.sendTextMessage("hello in private", toUsers: [receiverSession])
        await sender.sendTextMessage("hello tree", toTree: ServerModel.rootChannelID)
        var iterator = messages.makeAsyncIterator()
        let first = try #require(await iterator.next())
        #expect(first.html == "hello in private")
        #expect(first.isPrivate)
        let senderSession = await sender.model.ownSession
        #expect(first.sender == senderSession)
        let second = try #require(await iterator.next())
        #expect(second.html == "hello tree")
        #expect(second.isTree)
        #expect(!second.isPrivate)
    }

    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func moderationAndStatistics(port: UInt16) async throws {
        try await AdminLock.shared.withLock {
            let admin = admin(port: port)
            let (statistics, continuation) = AsyncStream.makeStream(of: UserStatistics.self)
            Task {
                for await event in admin.events {
                    if case .userStatistics(let stats) = event { continuation.yield(stats) }
                }
            }
            #expect(await connected(admin))
            defer { Task { await admin.disconnect() } }
            let target = session(port: port, username: "parley-target-\(port)")
            #expect(await connected(target))
            let targetSession = try #require(await target.model.ownSession)
            #expect(await eventually { await admin.model.users[targetSession] != nil })

            await admin.requestStatistics(of: targetSession)
            var iterator = statistics.makeAsyncIterator()
            let stats = try #require(await iterator.next())
            #expect(stats.session == targetSession)
            #expect(stats.release == "Parley")
            #expect(stats.os == "macOS")
            #expect(stats.onlineSeconds != nil)
            #expect(stats.address == "127.0.0.1" || stats.address?.contains(":") == true || stats.address?.hasPrefix("172.") == true)

            await admin.setServerMute(targetSession, mute: false, deafen: true)
            #expect(await eventually {
                let user = await target.model.ownUser
                return user?.isDeafened == true && user?.isMuted == true
            })
            await admin.setServerMute(targetSession, mute: false, deafen: false)
            #expect(await eventually { await target.model.ownUser?.isMuted == false })
            await admin.setPrioritySpeaker(targetSession, true)
            #expect(await eventually { await target.model.ownUser?.isPrioritySpeaker == true })

            await admin.kick(targetSession, reason: "testing")
            #expect(await eventually {
                if case .disconnected(.kicked(let by, let reason, let banned)) = await target.state {
                    return by == "SuperUser" && reason == "testing" && !banned
                }
                return false
            })
        }
    }
}
