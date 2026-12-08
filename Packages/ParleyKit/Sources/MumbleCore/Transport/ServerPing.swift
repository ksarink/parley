import Foundation
import Network
import Synchronization

/// What a server tells anyone who pings it, without connecting.
public struct ServerPingResult: Sendable, Equatable {
    public var latency: Duration
    public var version: ProtocolVersion
    public var users: Int
    public var maxUsers: Int
    /// Bits per second allowed per user.
    public var maxBandwidth: Int
}

/// Mumble's connectionless UDP ping, as used by desktop Mumble's server browser.
///
/// Request: 12 bytes, a zero `UInt32` followed by 8 bytes the server echoes back.
/// Answer: 24 bytes, big-endian `UInt32` version (v1 encoding), the 8 echoed bytes, then
/// big-endian `UInt32` users, maximum users and maximum bandwidth. Servers 1.5+ still answer
/// this legacy form.
public enum ServerPing {
    /// Pings once. `nil` when there is no answer in time (or the task is cancelled).
    public static func ping(_ address: ServerAddress, timeout: Duration = .seconds(2)) async -> ServerPingResult? {
        guard let port = NWEndpoint.Port(rawValue: address.port) else { return nil }
        let ident = UInt64.random(in: 1...UInt64.max)
        let connection = NWConnection(host: NWEndpoint.Host(address.host), port: port, using: .udp)
        let outcome = PingOutcome()
        let queue = DispatchQueue(label: "parley.ping")

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                outcome.begin(continuation, connection: connection)
                let sentAt = Mutex(ContinuousClock.now)
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        sentAt.withLock { $0 = .now }
                        connection.send(content: request(ident: ident), completion: .idempotent)
                    case .failed, .cancelled:
                        outcome.finish(nil)
                    default:
                        break
                    }
                }
                receive(on: connection, ident: ident) { answer in
                    let latency = ContinuousClock.now - sentAt.withLock { $0 }
                    outcome.finish(ServerPingResult(
                        latency: latency, version: answer.version, users: answer.users,
                        maxUsers: answer.maxUsers, maxBandwidth: answer.maxBandwidth
                    ))
                }
                connection.start(queue: queue)
                queue.asyncAfter(deadline: .now() + timeout.timeInterval) { outcome.finish(nil) }
            }
        } onCancel: {
            outcome.finish(nil)
        }
    }

    // MARK: - Wire format

    struct Answer: Equatable {
        var version: ProtocolVersion
        var users: Int
        var maxUsers: Int
        var maxBandwidth: Int
    }

    static func request(ident: UInt64) -> Data {
        var data = Data(count: 4)
        withUnsafeBytes(of: ident) { data.append(contentsOf: $0) }
        return data
    }

    /// Parses an answer to the request with this `ident`; `nil` for anything else.
    static func parse(_ data: Data, ident: UInt64) -> Answer? {
        guard data.count == 24 else { return nil }
        let bytes = [UInt8](data)
        func word(_ offset: Int) -> UInt32 {
            bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) }
        }
        let echoed = bytes[4..<12].withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }
        guard echoed == ident else { return nil }
        return Answer(
            version: ProtocolVersion(v1: word(0)),
            users: Int(word(12)), maxUsers: Int(word(16)), maxBandwidth: Int(word(20))
        )
    }

    // MARK: - Private

    private static func receive(on connection: NWConnection, ident: UInt64, answered: @escaping @Sendable (Answer) -> Void) {
        connection.receiveMessage { data, _, _, error in
            if let data, let answer = parse(data, ident: ident) {
                answered(answer)
            } else if error == nil {
                receive(on: connection, ident: ident, answered: answered) // something else: keep waiting
            }
        }
    }
}

/// Resumes the continuation exactly once and closes the socket.
private final class PingOutcome: Sendable {
    private struct State {
        var continuation: CheckedContinuation<ServerPingResult?, Never>?
        var connection: NWConnection?
        var finished = false
    }
    private let state = Mutex(State())

    func begin(_ continuation: CheckedContinuation<ServerPingResult?, Never>, connection: NWConnection) {
        let alreadyFinished = state.withLock { state in
            state.connection = connection
            if state.finished { return true }
            state.continuation = continuation
            return false
        }
        if alreadyFinished { // cancelled before we started
            connection.cancel()
            continuation.resume(returning: nil)
        }
    }

    func finish(_ result: ServerPingResult?) {
        let (continuation, connection) = state.withLock { state in
            guard !state.finished else { return (nil, nil) as (CheckedContinuation<ServerPingResult?, Never>?, NWConnection?) }
            state.finished = true
            defer { state.continuation = nil; state.connection = nil }
            return (state.continuation, state.connection)
        }
        connection?.cancel()
        continuation?.resume(returning: result)
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
