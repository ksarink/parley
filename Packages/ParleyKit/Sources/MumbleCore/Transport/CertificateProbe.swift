import Foundation
import Network
import Security
import Synchronization

/// Looks at a server's TLS certificate without connecting: the handshake is broken off as
/// soon as the certificate has been seen, so no identity is sent and nobody logs in.
///
/// Each check is a TCP connection, which servers count towards their automatic ban (by
/// default more than 10 connections in 2 minutes): check rarely.
public enum CertificateProbe {
    /// The certificate, or `nil` when the server can't be reached in time.
    public static func check(_ address: ServerAddress, timeout: Duration = .seconds(5)) async -> ServerCertificateDetails? {
        guard let port = NWEndpoint.Port(rawValue: address.port) else { return nil }
        let queue = DispatchQueue(label: "parley.certificate-probe")
        let state = ProbeState()

        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_verify_block(options, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            SecTrustSetPolicies(secTrust, SecPolicyCreateSSL(true, address.host as CFString))
            let isTrusted = SecTrustEvaluateWithError(secTrust, nil)
            let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate] ?? []
            state.found(ServerCertificateDetails(chain: chain, isSystemTrusted: isTrusted))
            complete(false) // Seen enough: break off the handshake.
        }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = Int(timeout.components.seconds)
        let connection = NWConnection(host: NWEndpoint.Host(address.host), port: port, using: NWParameters(tls: tls, tcp: tcp))

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                state.begin(continuation, connection: connection)
                connection.stateUpdateHandler = { newState in
                    switch newState {
                    case .ready, .failed, .waiting, .cancelled: state.finish()
                    default: break
                    }
                }
                connection.start(queue: queue)
                let seconds = Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18
                queue.asyncAfter(deadline: .now() + seconds) { state.finish() }
            }
        } onCancel: {
            state.finish()
        }
    }
}

/// The probe's result and continuation, finished once.
private final class ProbeState: Sendable {
    typealias Continuation = CheckedContinuation<ServerCertificateDetails?, Never>

    private struct Inner {
        var continuation: Continuation?
        var connection: NWConnection?
        var certificate: ServerCertificateDetails?
        var isFinished = false
    }

    private let inner = Mutex(Inner())

    func begin(_ continuation: Continuation, connection: NWConnection) {
        let alreadyFinished = inner.withLock { inner in
            if inner.isFinished { return true } // cancelled before it began
            inner.continuation = continuation
            inner.connection = connection
            return false
        }
        if alreadyFinished { continuation.resume(returning: nil) }
    }

    func found(_ certificate: ServerCertificateDetails?) {
        inner.withLock { $0.certificate = certificate }
    }

    func finish() {
        let ending: (Continuation?, NWConnection?, ServerCertificateDetails?) = inner.withLock { inner in
            guard !inner.isFinished else { return (nil, nil, nil) }
            inner.isFinished = true
            let ending = (inner.continuation, inner.connection, inner.certificate)
            inner.continuation = nil
            inner.connection = nil
            return ending
        }
        ending.1?.cancel()
        ending.0?.resume(returning: ending.2)
    }
}
