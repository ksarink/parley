import Foundation
import Testing
@testable import MumbleCore

/// Avatars against the local docker servers (Tools/test-server). Enable with PARLEY_INTEGRATION=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLEY_INTEGRATION"] == "1"), .serialized)
struct AvatarIntegrationTests {
    private func session(port: UInt16, username: String) -> Session {
        Session(configuration: SessionConfiguration(
            address: ServerAddress(host: "127.0.0.1", port: port),
            username: username, identity: nil, trust: TrustAllServers()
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

    /// A tiny valid PNG (1×1 pixel), padded past the size at which servers send only the hash.
    private static let image: Data = {
        let base64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg=="
        var data = Data(base64Encoded: base64) ?? Data()
        // Data after the IEND chunk is ignored by image decoders.
        data.append(Data(repeating: 0x20, count: 300))
        return data
    }()

    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func setFetchAndRemoveAvatar(port: UInt16) async throws {
        let owner = session(port: port, username: "parley-avatar-\(port)")
        let viewer = session(port: port, username: "parley-viewer-\(port)")
        Task { await owner.connect() }
        Task { await viewer.connect() }
        #expect(await eventually { await owner.state == .connected })
        #expect(await eventually { await viewer.state == .connected })
        defer { Task { await owner.disconnect(); await viewer.disconnect() } }
        let ownerSession = try #require(await owner.model.ownSession)
        #expect(await (owner.serverInfo.imageMessageLength ?? 0) > 1000)

        await owner.setOwnAvatar(Self.image)
        // Others learn that there is one (usually only its hash), and fetch it on request.
        #expect(await eventually { await viewer.model.users[ownerSession]?.hasAvatar == true })
        if await viewer.model.users[ownerSession]?.hasUnfetchedAvatar == true {
            await viewer.requestAvatars(of: [ownerSession])
        }
        #expect(await eventually { await viewer.model.users[ownerSession]?.avatar == Self.image })

        await owner.setOwnAvatar(Data())
        #expect(await eventually { await viewer.model.users[ownerSession]?.hasAvatar == false })
    }
}
