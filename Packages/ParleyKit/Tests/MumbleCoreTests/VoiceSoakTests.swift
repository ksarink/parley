import Foundation
import Synchronization
import Testing
@testable import MumbleCore

@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLEY_SOAK"] == "1"))
/// Two users talking over the TCP tunnel for 75 s must stay connected. Enable with PARLEY_SOAK=1.
struct VoiceSoakTests {
    @Test func twoTalkersStayConnected() async throws {
        let counts = Mutex<[String: Int]>([:])
        func make(_ name: String) -> Session {
            Session(configuration: SessionConfiguration(
                address: ServerAddress(host: "127.0.0.1", port: 64739), username: name, identity: nil,
                trust: TrustAllServers(), voiceHandler: { _ in counts.withLock { $0[name, default: 0] += 1 } }))
        }
        let first = make("soak-a")
        let second = make("soak-b")
        for session in [first, second] {
            let ready = Task { for await event in session.events { if case .state(.connected) = event { return } } }
            Task { await session.connect() }
            await ready.value
            _ = await session.voiceProtocol
        }
        let start = ContinuousClock.now
        var frame: UInt64 = 0
        while ContinuousClock.now - start < .seconds(75) {
            let payload = Data((0..<60).map { UInt8(truncatingIfNeeded: $0 &+ Int(frame)) })
            _ = first.voice.send(AudioPacket(frameNumber: frame, opusData: payload))
            _ = second.voice.send(AudioPacket(frameNumber: frame, opusData: payload))
            frame += 2
            try await Task.sleep(for: .milliseconds(20))
            if frame % 500 == 0 {
                print("t=\(ContinuousClock.now - start) a=\(await first.state) b=\(await second.state) recv=\(counts.withLock { $0 })")
            }
        }
        print("final a=\(await first.state) b=\(await second.state) recv=\(counts.withLock { $0 }) sent=\(frame / 2)")
        #expect(await first.state == .connected)
        #expect(await second.state == .connected)
        await first.disconnect()
        await second.disconnect()
    }
}
