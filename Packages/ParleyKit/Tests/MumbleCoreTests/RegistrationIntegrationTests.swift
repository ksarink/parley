import Foundation
import MumbleProto
import Testing
@testable import MumbleCore

/// Self-registration and access tokens against the local docker servers (Tools/test-server).
/// Enable with PARLEY_INTEGRATION=1.
///
/// Also sets up the channel "Password" (access token "abc123") on both test servers, like
/// desktop Mumble's channel password: @all may not enter, the token group #abc123 may.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLEY_INTEGRATION"] == "1"), .serialized)
struct RegistrationIntegrationTests {
    static let passwordChannel = "Password"
    static let password = "abc123"

    /// Mumble's ChanACL permission bits.
    private enum Permission {
        static let traverse: UInt32 = 0x2
        static let enter: UInt32 = 0x4
        static let speak: UInt32 = 0x8
        static let whisper: UInt32 = 0x100
        static let textMessage: UInt32 = 0x200
    }

    private func session(port: UInt16, username: String, password: String = "", tokens: [String] = [],
                         identity: ClientIdentity? = nil) -> Session {
        Session(configuration: SessionConfiguration(
            address: ServerAddress(host: "127.0.0.1", port: port),
            username: username, password: password, accessTokens: tokens,
            identity: identity, trust: TrustAllServers()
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

    /// Creates the password channel if needed and (re)applies its ACL. Returns its id.
    private func preparePasswordChannel(port: UInt16) async throws -> ChannelID {
        let admin = session(port: port, username: "SuperUser", password: "parley-dev")
        #expect(await connected(admin))
        defer { Task { await admin.disconnect() } }
        if await !admin.model.channels.values.contains(where: { $0.name == Self.passwordChannel }) {
            var create = MumbleProto_ChannelState()
            create.parent = ServerModel.rootChannelID
            create.name = Self.passwordChannel
            create.description_p = "Password protected test channel. Access token: \(Self.password)"
            await admin.send(.channelState, create)
        }
        #expect(await eventually { await admin.model.channels.values.contains { $0.name == Self.passwordChannel } })
        let channelID = try #require(await admin.model.channels.values.first { $0.name == Self.passwordChannel }?.id)

        var deny = MumbleProto_ACL.ChanACL()
        deny.applyHere = true
        deny.applySubs = true
        deny.group = "all"
        deny.deny = Permission.enter | Permission.speak | Permission.whisper | Permission.textMessage
        var allow = MumbleProto_ACL.ChanACL()
        allow.applyHere = true
        allow.applySubs = true
        allow.group = "#\(Self.password)"
        allow.grant = Permission.traverse | Permission.enter | Permission.speak | Permission.whisper | Permission.textMessage
        var acl = MumbleProto_ACL()
        acl.channelID = channelID
        acl.inheritAcls = true
        acl.acls = [deny, allow]
        await admin.send(.acl, acl)
        try await Task.sleep(for: .milliseconds(300))
        return channelID
    }

    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func passwordChannelNeedsTheAccessToken(port: UInt16) async throws {
        try await AdminLock.shared.withLock {
            let channelID = try await preparePasswordChannel(port: port)

            // Without the token: shown as locked, and joining is refused.
            let guest = session(port: port, username: "parley-guest-\(port)")
            #expect(await connected(guest))
            #expect(await eventually { await guest.model.channels[channelID]?.canEnter == false })
            #expect(await guest.model.channels[channelID]?.isEnterRestricted == true)
            await guest.joinChannel(channelID)
            try await Task.sleep(for: .milliseconds(500))
            #expect(await guest.model.ownUser?.channelID != channelID)

            // Adding the token during the session unlocks it.
            await guest.setAccessTokens([Self.password])
            try await Task.sleep(for: .milliseconds(300))
            await guest.joinChannel(channelID)
            #expect(await eventually { await guest.model.ownUser?.channelID == channelID })
            await guest.disconnect()

            // A token given when connecting works too.
            let member = session(port: port, username: "parley-member-\(port)", tokens: [Self.password])
            #expect(await connected(member))
            await member.joinChannel(channelID)
            #expect(await eventually { await member.model.ownUser?.channelID == channelID })
            await member.disconnect()
        }
    }

    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func registersWithACertificate(port: UInt16) async throws {
        let store = IdentityStore(fileURL: FileManager.default.temporaryDirectory
            .appending(components: "parley-it-\(UUID().uuidString)", "identity.p12"))
        defer { try? store.delete() }
        // A fresh name and certificate each run: registrations stay in the server's database.
        let name = "parley-reg-\(UUID().uuidString.prefix(8))"
        let identity = try store.loadOrCreate(commonName: name)

        let user = session(port: port, username: name, identity: identity)
        #expect(await connected(user))
        #expect(await user.model.ownUser?.userID == nil)
        await user.registerSelf()
        #expect(await eventually { await user.model.ownUser?.userID != nil })
        await user.disconnect()

        // Reconnecting with the same certificate: recognised as that registered user.
        let again = session(port: port, username: name, identity: identity)
        #expect(await connected(again))
        #expect(await again.model.ownUser?.userID != nil)
        await again.disconnect()
    }

    @Test func registeringWithoutCertificateIsRefused() async throws {
        let user = session(port: 64739, username: "parley-nocert")
        let (denials, continuation) = AsyncStream.makeStream(of: String.self)
        Task {
            for await event in user.events {
                if case .permissionDenied(let text) = event { continuation.yield(text) }
            }
        }
        #expect(await connected(user))
        await user.registerSelf()
        let denial = await withTaskGroup(of: String?.self) { group in
            group.addTask { await denials.first { _ in true } }
            group.addTask { try? await Task.sleep(for: .seconds(5)); return nil }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result
        }
        #expect(denial != nil, "server should refuse registration without a certificate")
        #expect(await user.model.ownUser?.userID == nil)
        await user.disconnect()
    }
}
