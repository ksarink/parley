import Foundation
import Network
import Synchronization
import Testing
@testable import MumbleCore

/// UDP route switching against a fake voice server on localhost.
@Suite(.serialized)
struct VoiceTransportTests {
    static let key: [UInt8] = (0..<16).map { _ in UInt8.random(in: 0...255) }
    static let clientNonce: [UInt8] = (0..<16).map { _ in UInt8.random(in: 0...255) }
    static let serverNonce: [UInt8] = (0..<16).map { _ in UInt8.random(in: 0...255) }

    @Test func switchesToUDPFallsBackAndRecovers() async throws {
        let server = try await FakeVoiceServer()
        defer { server.stop() }
        let routes = Mutex<[VoiceRoute]>([])
        let transport = VoiceTransport(udpTimeout: .milliseconds(600), packetHandler: nil) { route in
            routes.withLock { $0.append(route) }
        }
        defer { transport.close() }
        transport.setUpUDP(
            key: Data(Self.key), clientNonce: Data(Self.clientNonce), serverNonce: Data(Self.serverNonce),
            endpoints: (remote: .hostPort(host: "127.0.0.1", port: server.port), local: nil)
        )

        #expect(await waitFor(.udp, transport), "the first ping's answer should switch to UDP")

        server.isAnswering.withLock { $0 = false }
        #expect(await waitFor(.tcp, transport), "silence on UDP should fall back to TCP")

        server.isAnswering.withLock { $0 = true }
        #expect(await waitFor(.udp, transport), "UDP should be used again once it answers")
        #expect(routes.withLock { $0 } == [.udp, .tcp, .udp])
    }

    @Test func staysOnTCPWhenNobodyAnswers() async throws {
        let server = try await FakeVoiceServer()
        defer { server.stop() }
        server.isAnswering.withLock { $0 = false }
        let transport = VoiceTransport(udpTimeout: .milliseconds(600), packetHandler: nil) { _ in }
        defer { transport.close() }
        transport.setUpUDP(
            key: Data(Self.key), clientNonce: Data(Self.clientNonce), serverNonce: Data(Self.serverNonce),
            endpoints: (remote: .hostPort(host: "127.0.0.1", port: server.port), local: nil)
        )
        #expect(!(await waitFor(.udp, transport, timeout: .seconds(1))))
        #expect(server.pingsReceived.withLock { $0 } > 0)
    }

    /// Pings like the session does (faster), until the route is `route`.
    private func waitFor(_ route: VoiceRoute, _ transport: VoiceTransport, timeout: Duration = .seconds(5)) async -> Bool {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            if transport.route == route { return true }
            transport.pingUDP()
            try? await Task.sleep(for: .milliseconds(100))
        }
        return transport.route == route
    }
}

/// Answers encrypted UDP pings like a Mumble server (legacy voice format).
private final class FakeVoiceServer: Sendable {
    let isAnswering = Mutex(true)
    let pingsReceived = Mutex(0)
    private let crypt: Mutex<CryptStateOCB2>
    private let listener: NWListener
    private let queue = DispatchQueue(label: "fake-voice-server")

    var port: NWEndpoint.Port { listener.port ?? .any }

    init() async throws {
        guard let crypt = CryptStateOCB2(
            key: VoiceTransportTests.key,
            encryptIV: VoiceTransportTests.serverNonce,
            decryptIV: VoiceTransportTests.clientNonce
        ) else { throw CancellationError() }
        self.crypt = Mutex(crypt)
        let parameters = NWParameters.udp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: DispatchQueue(label: "fake-voice-connection"))
            self?.receive(on: connection)
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumed = Mutex(false)
            listener.stateUpdateHandler = { state in
                guard case .ready = state, !resumed.withLock({ $0 }) else { return }
                resumed.withLock { $0 = true }
                continuation.resume()
            }
            listener.start(queue: queue)
        }
    }

    func stop() {
        listener.cancel()
    }

    private func receive(on connection: NWConnection) {
        connection.receiveMessage { [weak self] data, _, _, error in
            guard let self, error == nil else { return }
            if let data {
                let reply = crypt.withLock { crypt -> Data? in
                    guard let plain = crypt.decrypt([UInt8](data)),
                          case .ping = VoiceCodec.decode(Data(plain), as: .legacy, direction: .clientToServer) else { return nil }
                    pingsReceived.withLock { $0 += 1 }
                    guard isAnswering.withLock({ $0 }) else { return nil }
                    return Data(crypt.encrypt(plain)) // a ping is echoed unchanged
                }
                if let reply { connection.send(content: reply, completion: .idempotent) }
            }
            receive(on: connection)
        }
    }
}
