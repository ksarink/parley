import Foundation
import MumbleProto
import Testing
@testable import MumbleCore

/// Runs against the local docker servers (Tools/test-server). Enable with PARLEY_INTEGRATION=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLEY_INTEGRATION"] == "1"), .serialized)
struct SessionIntegrationTests {
    static let servers: [(name: String, port: UInt16, protobufVoice: Bool)] = [
        ("legacy 1.4", 64738, false),
        ("current", 64739, true),
    ]

    private func makeSession(
        port: UInt16,
        username: String,
        trust: any ServerTrustEvaluating = TrustAllServers(),
        allowsUDP: Bool = true,
        voiceHandler: (@Sendable (AudioPacket) -> Void)? = nil
    ) -> Session {
        Session(configuration: SessionConfiguration(
            address: ServerAddress(host: "127.0.0.1", port: port),
            username: username,
            identity: nil,
            trust: trust,
            voiceHandler: voiceHandler,
            allowsUDP: allowsUDP
        ))
    }

    /// Connects a session that reports received voice packets on the returned stream.
    private func connectListening(
        port: UInt16, username: String, allowsUDP: Bool = true
    ) async -> (Session, AsyncStream<AudioPacket>) {
        let (packets, continuation) = AsyncStream.makeStream(of: AudioPacket.self)
        let session = makeSession(port: port, username: username, allowsUDP: allowsUDP) { continuation.yield($0) }
        Task { await session.connect() }
        let state = await waitFor(session) { $0 == .connected || !$0.isActive && $0 != .idle }
        #expect(state == .connected, "\(state)")
        // Let the actor finish handling ServerSync (voice permission is set after model updates).
        _ = await session.voiceProtocol
        return (session, packets)
    }

    /// Collects up to `count` packets, or whatever arrived before the timeout.
    private func collect(_ count: Int, from packets: AsyncStream<AudioPacket>, timeout: Duration = .seconds(5)) async -> [AudioPacket] {
        await withTaskGroup(of: [AudioPacket]?.self) { group in
            group.addTask {
                var received: [AudioPacket] = []
                for await packet in packets {
                    received.append(packet)
                    if received.count == count { break }
                }
                return received
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return nil
            }
            let result = await group.next() ?? nil
            group.cancelAll()
            return result ?? []
        }
    }

    private static func fakeOpus(_ index: Int) -> Data {
        Data((0..<40).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ index) })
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

    /// Users already muted + deafened when we join must show as both (the server sends only "deaf").
    @Test(arguments: servers.map(\.port))
    func lateJoinerSeesMutedAndDeafened(port: UInt16) async throws {
        let early = makeSession(port: port, username: "parley-deaf-\(port)")
        Task { await early.connect() }
        #expect(await waitFor(early) { $0 == .connected } == .connected)
        await early.setSelfMute(true, deafen: true)
        try await Task.sleep(for: .milliseconds(300))

        let late = makeSession(port: port, username: "parley-late-\(port)")
        Task { await late.connect() }
        #expect(await waitFor(late) { $0 == .connected } == .connected)
        let seen = await late.model.users.values.first { $0.name == "parley-deaf-\(port)" }
        #expect(seen?.isSelfDeafened == true)
        #expect(seen?.isSelfMuted == true)

        await early.disconnect()
        await late.disconnect()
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

    /// Stores a throwaway identity in a temporary file, connects with the reloaded identity and
    /// checks the server sees our certificate.
    @Test func clientCertificateFromFile() async throws {
        let store = IdentityStore(fileURL: FileManager.default.temporaryDirectory
            .appending(components: "parley-it-\(UUID().uuidString)", "identity.p12"))
        defer { try? store.delete() }

        try store.save(CertificateGenerator.makeSelfSigned(commonName: "parley-cert-test"))
        let identity = try #require(try store.load())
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

    /// Target 31 makes the server send our own voice straight back.
    @Test(arguments: servers.map(\.port))
    func serverLoopbackEchoesVoice(port: UInt16) async throws {
        let (session, packets) = await connectListening(port: port, username: "parley-loop-\(port)")
        let expected = Self.servers.first { $0.port == port }?.protobufVoice == true ? VoiceProtocol.protobuf : .legacy
        #expect(await session.voiceProtocol == expected)
        #expect(session.voice.canTransmit)

        for index in 0..<5 {
            let packet = AudioPacket(
                targetOrContext: AudioPacket.serverLoopback, frameNumber: UInt64(index * 2),
                opusData: Self.fakeOpus(index), isTerminator: index == 4
            )
            #expect(session.voice.send(packet))
        }
        let received = await collect(5, from: packets)
        #expect(received.map(\.frameNumber) == [0, 2, 4, 6, 8])
        #expect(received.map(\.opusData) == (0..<5).map(Self.fakeOpus))
        #expect(received.map(\.isTerminator) == [false, false, false, false, true])
        let ownSession = await session.model.ownSession
        #expect(received.allSatisfy { $0.senderSession == ownSession })
        await session.disconnect()
        #expect(!session.voice.canTransmit)
    }

    @Test(arguments: servers.map(\.port))
    func voiceReachesOtherUserInChannel(port: UInt16) async throws {
        let (listener, packets) = await connectListening(port: port, username: "parley-ear-\(port)")
        let (speaker, _) = await connectListening(port: port, username: "parley-mouth-\(port)")
        try await Task.sleep(for: .milliseconds(300))

        for index in 0..<3 {
            let packet = AudioPacket(frameNumber: UInt64(100 + index * 2), opusData: Self.fakeOpus(index), isTerminator: index == 2)
            #expect(speaker.voice.send(packet))
        }
        let received = await collect(3, from: packets)
        let speakerSession = await speaker.model.ownSession
        #expect(received.count == 3)
        #expect(received.allSatisfy { $0.senderSession == speakerSession && $0.targetOrContext == AudioPacket.normalTalking })
        #expect(received.map(\.frameNumber) == [100, 102, 104])
        #expect(received.map(\.opusData) == (0..<3).map(Self.fakeOpus))
        #expect(received.last?.isTerminator == true)

        await speaker.disconnect()
        await listener.disconnect()
    }

    /// Polls until voice uses `route`, or gives up after `timeout`.
    private func waitForRoute(_ route: VoiceRoute, of session: Session, timeout: Duration = .seconds(8)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if session.voice.route == route { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return session.voice.route == route
    }

    /// Good UDP packets received so far, as reported in TCP pings.
    private func goodUDPPackets(_ session: Session) -> UInt32 {
        var ping = MumbleProto_Ping()
        session.voice.fillStatistics(&ping)
        return ping.good
    }

    @Test(arguments: servers.map(\.port))
    func voiceMovesToUDPAndLoopsBack(port: UInt16) async throws {
        let (session, packets) = await connectListening(port: port, username: "parley-udp-\(port)")
        #expect(await waitForRoute(.udp, of: session), "UDP never confirmed")
        let goodBefore = goodUDPPackets(session)

        for index in 0..<5 {
            let packet = AudioPacket(
                targetOrContext: AudioPacket.serverLoopback, frameNumber: UInt64(index * 2),
                opusData: Self.fakeOpus(index), isTerminator: index == 4
            )
            #expect(session.voice.send(packet))
        }
        let received = await collect(5, from: packets)
        #expect(received.map(\.frameNumber) == [0, 2, 4, 6, 8])
        #expect(received.map(\.opusData) == (0..<5).map(Self.fakeOpus))
        // The echo came back over UDP (decrypted packets), not the TCP tunnel.
        #expect(goodUDPPackets(session) >= goodBefore + 5)
        await session.disconnect()
    }

    @Test(arguments: servers.map(\.port))
    func voiceOverUDPReachesOtherUser(port: UInt16) async throws {
        let (listener, packets) = await connectListening(port: port, username: "parley-udp-ear-\(port)")
        let (speaker, _) = await connectListening(port: port, username: "parley-udp-mouth-\(port)")
        #expect(await waitForRoute(.udp, of: listener))
        #expect(await waitForRoute(.udp, of: speaker))

        for index in 0..<3 {
            let packet = AudioPacket(frameNumber: UInt64(index * 2), opusData: Self.fakeOpus(index), isTerminator: index == 2)
            #expect(speaker.voice.send(packet))
        }
        let received = await collect(3, from: packets)
        #expect(received.map(\.frameNumber) == [0, 2, 4])
        #expect(received.map(\.opusData) == (0..<3).map(Self.fakeOpus))

        await speaker.disconnect()
        await listener.disconnect()
    }

    @Test func voiceStaysOnTCPWhenUDPIsOff() async throws {
        let (session, packets) = await connectListening(port: 64739, username: "parley-tcp-only", allowsUDP: false)
        try await Task.sleep(for: .seconds(5))
        #expect(session.voice.route == .tcp)

        let packet = AudioPacket(targetOrContext: AudioPacket.serverLoopback, frameNumber: 0, opusData: Self.fakeOpus(0))
        #expect(session.voice.send(packet))
        #expect(await collect(1, from: packets).count == 1)
        await session.disconnect()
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
