import Foundation
import Testing
@testable import MumbleCore

/// Runs against the local docker servers (Tools/test-server). Enable with PARLEY_INTEGRATION=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLEY_INTEGRATION"] == "1"), .serialized)
struct SessionIntegrationTests {
    static let servers: [(name: String, port: UInt16, protobufVoice: Bool)] = [
        ("legacy 1.4", 64738, false),
        ("current", 64739, true),
    ]

    private func makeSession(port: UInt16, username: String, trust: any ServerTrustEvaluating = TrustAllServers()) -> Session {
        Session(configuration: SessionConfiguration(
            address: ServerAddress(host: "127.0.0.1", port: port),
            username: username,
            identity: nil,
            trust: trust
        ))
    }

    /// Waits until `condition` holds for some event, or fails after a timeout.
    private func waitFor(
        _ session: Session,
        timeout: Duration = .seconds(10),
        until condition: @escaping @Sendable (SessionState) -> Bool
    ) async -> SessionState {
        await withTaskGroup(of: SessionState?.self) { group in
            group.addTask {
                for await event in session.events {
                    if case .state(let state) = event, condition(state) { return state }
                }
                return await session.state
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            if let result { return result }
            return await session.state
        }
    }

    @Test(arguments: servers.map(\.port))
    func connectsAndSynchronizes(port: UInt16) async throws {
        let session = makeSession(port: port, username: "parley-it-\(port)")
        Task { await session.connect() }
        let state = await waitFor(session) { $0 == .connected || !$0.isActive && $0 != .idle }
        #expect(state == .connected, "\(state)")

        let model = await session.model
        #expect(model.channels[ServerModel.rootChannelID] != nil)
        #expect(model.ownUser?.name == "parley-it-\(port)")
        #expect(await session.cryptParameters?.key.count == 16)

        let info = await session.serverInfo
        let expectProtobuf = Self.servers.first { $0.port == port }?.protobufVoice
        #expect(info.version?.usesProtobufVoice == expectProtobuf)

        await session.disconnect()
        #expect(await session.state == .disconnected(.userRequested))
    }

    @Test func seesOtherUsersJoinAndLeave() async throws {
        let observer = makeSession(port: 64739, username: "parley-observer")
        Task { await observer.connect() }
        #expect(await waitFor(observer) { $0 == .connected } == .connected)

        let other = makeSession(port: 64739, username: "parley-other")
        Task { await other.connect() }
        #expect(await waitFor(other) { $0 == .connected } == .connected)

        try await Task.sleep(for: .milliseconds(500))
        #expect(await observer.model.users.values.contains { $0.name == "parley-other" })

        await other.disconnect()
        try await Task.sleep(for: .milliseconds(500))
        #expect(await !observer.model.users.values.contains { $0.name == "parley-other" })
        await observer.disconnect()
    }

    @Test func unknownSelfSignedCertificateIsReportedForTOFU() async throws {
        let defaults = try #require(UserDefaults(suiteName: "parley-tests-\(UUID().uuidString)"))
        let store = TrustOnFirstUseStore(defaults: defaults)

        let first = makeSession(port: 64739, username: "parley-tofu", trust: store)
        Task { await first.connect() }
        let state = await waitFor(first) { !$0.isActive && $0 != .idle }
        guard case .disconnected(.untrustedCertificate(let info)) = state else {
            Issue.record("Expected untrusted certificate, got \(state)")
            return
        }
        #expect(info.sha256Fingerprint.count == 64)

        // After the user accepts it, the same server connects.
        store.trust(info)
        let second = makeSession(port: 64739, username: "parley-tofu", trust: store)
        Task { await second.connect() }
        #expect(await waitFor(second) { $0 == .connected } == .connected)
        await second.disconnect()
    }

    /// Stores a throwaway identity in the login keychain (own label, removed afterwards),
    /// connects with it and checks the server sees our certificate.
    @Test func clientCertificateFromKeychain() async throws {
        let store = KeychainIdentityStore(label: "Parley Integration Test \(UUID().uuidString)")
        defer { try? store.delete() }

        let identity = try store.save(CertificateGenerator.makeSelfSigned(commonName: "parley-cert-test"))
        #expect(try store.load()?.sha1Fingerprint == identity.sha1Fingerprint)
        #expect(identity.commonName == "parley-cert-test")

        let session = Session(configuration: SessionConfiguration(
            address: ServerAddress(host: "127.0.0.1", port: 64739),
            username: "parley-cert-test",
            identity: identity,
            trust: TrustAllServers()
        ))
        Task { await session.connect() }
        #expect(await waitFor(session) { $0 == .connected } == .connected)
        let hash = await session.model.ownUser?.certificateHash
        #expect(hash == identity.sha1Fingerprint)
        await session.disconnect()

        try store.delete()
        #expect(try store.load() == nil)
    }

    @Test func connectionRefusedIsAFailureNotAHang() async {
        let session = makeSession(port: 1, username: "nobody")
        Task { await session.connect() }
        let state = await waitFor(session, timeout: .seconds(20)) { !$0.isActive && $0 != .idle }
        guard case .disconnected(.connectionFailed) = state else {
            Issue.record("Expected connection failure, got \(state)")
            return
        }
    }
}
