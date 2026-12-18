import Foundation
import Testing
@testable import MumbleCore

struct ServerPingTests {
    @Test func requestIsZeroThenIdent() {
        let request = ServerPing.request(ident: 0x0102_0304_0506_0708)
        #expect(request.count == 12)
        #expect(request.prefix(4) == Data([0, 0, 0, 0]))
        // Echoed verbatim by the server, so the byte order only has to match our own parser.
        #expect(request.dropFirst(4).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) } == 0x0102_0304_0506_0708)
    }

    @Test func parsesAnswer() throws {
        let ident: UInt64 = 0xDEAD_BEEF_0000_0042
        var answer = Data([0x00, 0x01, 0x05, 0x02]) // 1.5.2
        answer.append(ServerPing.request(ident: ident).dropFirst(4))
        answer.append(contentsOf: [0, 0, 0, 7]) // users
        answer.append(contentsOf: [0, 0, 0x01, 0xF4]) // max users 500
        answer.append(contentsOf: [0, 0x01, 0x38, 0x80]) // 80 000 bit/s

        let parsed = try #require(ServerPing.parse(answer, ident: ident))
        #expect(parsed.version == ProtocolVersion(1, 5, 2))
        #expect(parsed.users == 7)
        #expect(parsed.maxUsers == 500)
        #expect(parsed.maxBandwidth == 80_000)
    }

    @Test func rejectsWrongIdentOrSize() {
        let answer = Data(count: 4) + ServerPing.request(ident: 1).dropFirst(4) + Data(count: 12)
        #expect(ServerPing.parse(answer, ident: 1) != nil)
        #expect(ServerPing.parse(answer, ident: 2) == nil)
        #expect(ServerPing.parse(answer.dropLast(), ident: 1) == nil)
        #expect(ServerPing.parse(Data(), ident: 1) == nil)
    }

    @Test func noAnswerTimesOut() async {
        // Nothing listens on the discard port locally; expect nil, not a hang. The limit is
        // generous because busy CI machines can take seconds to get to it.
        let start = ContinuousClock.now
        let result = await ServerPing.ping(ServerAddress(host: "127.0.0.1", port: 9), timeout: .milliseconds(300))
        #expect(result == nil)
        #expect(ContinuousClock.now - start < .seconds(20))
    }

    @Test func cancellingStopsThePing() async {
        let task = Task { await ServerPing.ping(ServerAddress(host: "192.0.2.1", port: 64738), timeout: .seconds(30)) }
        try? await Task.sleep(for: .milliseconds(100))
        task.cancel()
        #expect(await task.value == nil)
    }
}

/// Against the local docker servers (Tools/test-server). Enable with PARLEY_INTEGRATION=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLEY_INTEGRATION"] == "1"))
struct ServerPingIntegrationTests {
    @Test(arguments: [(UInt16(64738), ProtocolVersion(1, 4, 0)), (UInt16(64739), ProtocolVersion(1, 5, 0))])
    func answersWithVersionAndUsers(port: UInt16, atLeast version: ProtocolVersion) async throws {
        let result = try #require(await ServerPing.ping(ServerAddress(host: "127.0.0.1", port: port)))
        #expect(result.version >= version)
        #expect(result.maxUsers > 0)
        #expect(result.maxBandwidth > 0)
        #expect(result.latency < .seconds(1))

        // Counts connected users. Other tests use the same servers in parallel, so only check
        // that our own connection is visible.
        let session = Session(configuration: SessionConfiguration(
            address: ServerAddress(host: "127.0.0.1", port: port),
            username: "parley-ping-\(port)", identity: nil, trust: TrustAllServers()
        ))
        Task { await session.connect() }
        var users = 0
        for _ in 0..<50 where users == 0 {
            try await Task.sleep(for: .milliseconds(100))
            if await session.state == .connected {
                users = await ServerPing.ping(ServerAddress(host: "127.0.0.1", port: port))?.users ?? 0
            }
        }
        #expect(users >= 1)
        await session.disconnect()
    }
}
