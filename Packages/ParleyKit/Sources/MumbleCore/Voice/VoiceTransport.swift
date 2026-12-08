import Foundation
import MumbleProto
import Network
import os
import Synchronization

/// How voice currently travels.
public enum VoiceRoute: Sendable, Equatable, CustomStringConvertible {
    /// Encrypted UDP datagrams: lowest latency, no head-of-line blocking.
    case udp
    /// Tunnelled through the TLS control connection (`UDPTunnel`): always works, but a lost
    /// TCP segment delays everything behind it.
    case tcp

    public var description: String {
        switch self {
        case .udp: "UDP"
        case .tcp: "TCP"
        }
    }
}

/// Carries voice packets both ways, over UDP when it works and through the TCP tunnel
/// otherwise.
///
/// Starts on TCP. Once the server answers an encrypted UDP ping (so UDP works both ways),
/// voice moves to UDP; when nothing valid has arrived over UDP for `udpTimeout`, it moves
/// back to TCP and keeps pinging to find out when UDP works again. The server mirrors our
/// choice: it answers on the route our last voice packet took.
///
/// `send` is callable from any thread — in practice the audio encoder's — so packets go out
/// in encoding order without hopping through the `Session` actor.
public final class VoiceTransport: Sendable {
    /// Without a valid UDP packet for this long, voice falls back to TCP.
    let udpTimeout: Duration
    /// Ask for a new decrypt nonce when decryption has failed for this long (upstream: 5 s).
    static let resyncDelay: Duration = .seconds(5)

    private struct State {
        var channel: ControlChannel?
        var format: VoiceProtocol = .legacy
        /// False while we are muted by ourselves or the server: nothing is sent then.
        var isAllowed = false

        var crypt: CryptStateOCB2?
        var udp: UDPChannel?
        var route: VoiceRoute = .tcp
        var lastGoodUDP: ContinuousClock.Instant?
        var lastResyncRequest: ContinuousClock.Instant?
        var udpPings = RunningStatistics()
    }

    private let state = Mutex(State())
    private let clock = ContinuousClock()
    private let start = ContinuousClock.now
    private let packetHandler: (@Sendable (AudioPacket) -> Void)?
    private let routeHandler: @Sendable (VoiceRoute) -> Void

    private static let log = Logger(subsystem: "Parley", category: "Network")

    init(
        udpTimeout: Duration = .seconds(6),
        packetHandler: (@Sendable (AudioPacket) -> Void)?,
        routeHandler: @escaping @Sendable (VoiceRoute) -> Void
    ) {
        self.udpTimeout = udpTimeout
        self.packetHandler = packetHandler
        self.routeHandler = routeHandler
    }

    /// Whether audio would currently be sent. A hint for the capture side; `send` checks again.
    public var canTransmit: Bool {
        state.withLock { $0.channel != nil && $0.isAllowed }
    }

    public var route: VoiceRoute {
        state.withLock { $0.route }
    }

    /// Sends one audio packet. Returns `false` if it was dropped (not connected, muted, or
    /// too large).
    @discardableResult
    public func send(_ packet: AudioPacket) -> Bool {
        let format = state.withLock { $0.format }
        guard let payload = VoiceCodec.encode(.audio(packet), as: format, direction: .clientToServer) else {
            return false
        }
        return state.withLock { state in
            guard state.isAllowed, let channel = state.channel else { return false }
            if state.route == .udp, let udp = state.udp, state.crypt != nil {
                udp.send(Data(state.crypt?.encrypt([UInt8](payload)) ?? []))
            } else {
                channel.send(Frame(type: MessageType.udpTunnel.rawValue, payload: payload))
            }
            return true
        }
    }

    // MARK: - Session side

    func open(channel: ControlChannel, format: VoiceProtocol) {
        state.withLock {
            $0.channel = channel
            $0.format = format
        }
    }

    func setAllowed(_ allowed: Bool) {
        state.withLock { $0.isAllowed = allowed }
    }

    /// Sets up encryption and the UDP socket (full `CryptSetup` from the server). Calling it
    /// again (a re-key) replaces both.
    func setUpUDP(key: Data, clientNonce: Data, serverNonce: Data, endpoints: (remote: NWEndpoint, local: NWEndpoint?)) {
        let udp = UDPChannel(remote: endpoints.remote, local: endpoints.local)
        let (valid, old) = state.withLock { state -> (Bool, UDPChannel?) in
            // Created inside the lock: the cipher state never leaves it.
            guard let crypt = CryptStateOCB2(key: key, encryptIV: clientNonce, decryptIV: serverNonce) else {
                return (false, nil)
            }
            let old = state.udp
            state.crypt = crypt
            state.udp = udp
            state.lastGoodUDP = nil
            return (true, old)
        }
        guard valid else {
            Self.log.error("Ignoring invalid UDP crypt parameters from the server")
            return
        }
        old?.cancel()
        udp.start { [weak self] datagram in self?.receive(datagram) }
        setRoute(.tcp, reason: "UDP not confirmed yet")
        pingUDP() // don't wait for the first periodic ping
    }

    /// The server sent a new nonce for our receive direction (answer to a resync request).
    func resync(serverNonce: Data) {
        state.withLock { state in
            guard state.crypt?.setDecryptIV(serverNonce) == true else { return }
            state.crypt?.stats.resync += 1
        }
        Self.log.notice("UDP decrypt nonce resynchronised")
    }

    /// Our current encrypt nonce, for the server's resync request.
    var encryptNonce: Data? {
        state.withLock { $0.crypt.map { Data($0.encryptIV) } }
    }

    /// Sends a UDP ping and falls back to TCP if UDP has gone quiet. Called periodically.
    func pingUDP() {
        let (format, now) = (state.withLock { $0.format }, clock.now)
        guard let ping = VoiceCodec.encode(.ping(timestamp: timestamp()), as: format, direction: .clientToServer) else { return }
        let timedOut = state.withLock { state -> Bool in
            guard let udp = state.udp, state.crypt != nil else { return false }
            udp.send(Data(state.crypt?.encrypt([UInt8](ping)) ?? []))
            guard state.route == .udp else { return false }
            return state.lastGoodUDP.map { now - $0 > udpTimeout } ?? true
        }
        if timedOut {
            setRoute(.tcp, reason: "nothing received over UDP for \(udpTimeout)")
            // Any UDPTunnel message makes the server send our voice over TCP again.
            state.withLock { state in
                state.channel?.send(Frame(type: MessageType.udpTunnel.rawValue, payload: ping))
            }
        }
    }

    /// Statistics for the TCP ping message.
    func fillStatistics(_ ping: inout MumbleProto_Ping) {
        state.withLock { state in
            guard let stats = state.crypt?.stats else { return }
            ping.good = stats.good
            ping.late = stats.late
            ping.lost = stats.lost
            ping.resync = stats.resync
            ping.udpPackets = UInt32(clamping: state.udpPings.count)
            if !state.udpPings.isEmpty {
                ping.udpPingAvg = Float(state.udpPings.mean)
                ping.udpPingVar = Float(state.udpPings.variance)
            }
        }
    }

    func close() {
        let udp = state.withLock { state -> UDPChannel? in
            let udp = state.udp
            state = State()
            return udp
        }
        udp?.cancel()
    }

    // MARK: - Receiving (UDP queue)

    private func receive(_ datagram: Data) {
        let now = clock.now
        let decrypted = state.withLock { state -> (plain: [UInt8], format: VoiceProtocol)? in
            guard state.crypt != nil else { return nil }
            if let plain = state.crypt?.decrypt([UInt8](datagram)) {
                state.lastGoodUDP = now
                return (plain, state.format)
            }
            // Lost sync (e.g. many packets lost): ask the server for its current nonce.
            let lastGood = state.lastGoodUDP ?? start
            let lastRequest = state.lastResyncRequest ?? start
            if now - lastGood > Self.resyncDelay, now - lastRequest > Self.resyncDelay {
                state.lastResyncRequest = now
                if let request = try? Frame(.cryptSetup, MumbleProto_CryptSetup()) {
                    state.channel?.send(request)
                    Self.log.notice("UDP decryption failing; requesting a nonce resync")
                }
            }
            return nil
        }
        guard let decrypted else { return }

        switch VoiceCodec.decode(Data(decrypted.plain), as: decrypted.format, direction: .serverToClient) {
        case .ping(let sent):
            let rtt = Double(timestamp() &- sent) / 1000 // ms
            if rtt >= 0, rtt < 60_000 { state.withLock { $0.udpPings.add(rtt) } }
            setRoute(.udp, reason: "server answers UDP pings")
        case .audio(let packet):
            packetHandler?(packet)
        case nil:
            break
        }
    }

    private func setRoute(_ route: VoiceRoute, reason: String) {
        let changed = state.withLock { state -> Bool in
            guard state.route != route else { return false }
            state.route = route
            return true
        }
        guard changed else { return }
        Self.log.notice("Voice now over \(route.description, privacy: .public): \(reason, privacy: .public)")
        routeHandler(route)
    }

    /// Microseconds since this transport was created; echoed back in UDP pings.
    private func timestamp() -> UInt64 {
        let elapsed = clock.now - start
        return UInt64(elapsed.components.seconds) * 1_000_000 + UInt64(elapsed.components.attoseconds / 1_000_000_000_000)
    }
}

/// Mean and variance of a series, updated one value at a time (Welford).
struct RunningStatistics {
    private(set) var count = 0
    private(set) var mean = 0.0
    private var sumOfSquares = 0.0

    // swiftlint:disable:next empty_count
    var isEmpty: Bool { count == 0 }
    var variance: Double { count > 1 ? sumOfSquares / Double(count) : 0 }

    mutating func add(_ value: Double) {
        count += 1
        let delta = value - mean
        mean += delta / Double(count)
        sumOfSquares += delta * (value - mean)
    }
}
