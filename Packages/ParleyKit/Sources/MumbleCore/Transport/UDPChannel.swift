import Foundation
import Network
import os

/// A connected UDP socket to the server's voice port (the same address and port as TCP).
///
/// Datagrams go out from the local address the TCP connection uses: the server only accepts
/// UDP from the IP address it knows from TCP (with IPv6 privacy addresses, the system could
/// otherwise pick another one). Thread-safe; datagrams arrive on a private queue.
final class UDPChannel: Sendable {
    /// Larger datagrams are dropped, like upstream (`MAX_UDP_PACKET_SIZE`).
    static let maxDatagramSize = 1024

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "parley.udp", qos: .userInteractive)
    private static let log = Logger(subsystem: "Parley", category: "Network")

    init(remote: NWEndpoint, local: NWEndpoint?) {
        let parameters = NWParameters.udp
        parameters.serviceClass = .interactiveVoice
        if case .hostPort(let host, _) = local {
            parameters.requiredLocalEndpoint = .hostPort(host: host, port: .any)
        }
        connection = NWConnection(to: remote, using: parameters)
    }

    /// Starts the socket; `receive` is called on a private queue for every datagram.
    func start(receive: @escaping @Sendable (Data) -> Void) {
        let connection = connection
        connection.stateUpdateHandler = { state in
            switch state {
            case .ready:
                let local = connection.currentPath?.localEndpoint.map { "\($0)" } ?? "?"
                let remote = connection.currentPath?.remoteEndpoint.map { "\($0)" } ?? "?"
                Self.log.notice("UDP ready: \(local, privacy: .public) → \(remote, privacy: .public)")
            case .failed(let error), .waiting(let error):
                Self.log.error("UDP socket problem: \(String(describing: error), privacy: .public)")
            default:
                break
            }
        }
        Self.receiveLoop(connection, receive: receive)
        connection.start(queue: queue)
    }

    func send(_ datagram: Data) {
        connection.send(content: datagram, completion: .idempotent)
    }

    func cancel() {
        connection.cancel()
    }

    private static func receiveLoop(_ connection: NWConnection, receive: @escaping @Sendable (Data) -> Void) {
        connection.receiveMessage { data, _, _, error in
            if let data, !data.isEmpty, data.count <= maxDatagramSize {
                receive(data)
            }
            guard let error else { return receiveLoop(connection, receive: receive) }
            switch connection.state {
            case .cancelled, .failed:
                return
            default:
                // E.g. an ICMP "port unreachable" bounced back. Keep listening; while nothing
                // arrives, voice uses TCP.
                log.error("UDP receive failed: \(String(describing: error), privacy: .public)")
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) {
                    receiveLoop(connection, receive: receive)
                }
            }
        }
    }
}
