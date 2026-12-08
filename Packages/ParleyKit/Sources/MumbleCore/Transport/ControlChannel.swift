import Crypto
import Foundation
import Network
import Security

public enum ControlChannelError: Error, Sendable, Equatable {
    /// The server's certificate was rejected by the trust evaluator.
    case untrustedCertificate(ServerCertificateInfo)
    case connectionFailed(String)
    case closedByServer
    case framing(FramingError)
    case timedOut
}

/// The TLS/TCP control connection to a Mumble server.
///
/// Thin wrapper around `NWConnection`: TLS with optional client identity, custom server
/// trust, and frame decoding. All mutable state is confined to `queue`.
final class ControlChannel: @unchecked Sendable {
    let host: String
    let port: UInt16

    /// Batches of frames, in order, one batch per socket read. Finishes with an error when
    /// the connection fails, or normally after `cancel()`.
    let frames: AsyncThrowingStream<[Frame], Error>

    private let connection: NWConnection
    private let queue = DispatchQueue(label: "parley.control-channel")
    private let framesContinuation: AsyncThrowingStream<[Frame], Error>.Continuation

    // Queue-confined state.
    private var decoder = FrameDecoder()
    private let trustCheck: TrustCheck
    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var isFinished = false

    init(host: String, port: UInt16, identity: ClientIdentity?, trust: any ServerTrustEvaluating) {
        self.host = host
        self.port = port
        (frames, framesContinuation) = AsyncThrowingStream.makeStream()

        let tls = NWProtocolTLS.Options()
        let secOptions = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(secOptions, .TLSv12)
        if let identity, let secIdentity = sec_identity_create(identity.secIdentity) {
            sec_protocol_options_set_local_identity(secOptions, secIdentity)
        }

        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.connectionTimeout = 15

        // Must be configured before the connection is created: NWParameters copies the options.
        let trustCheck = TrustCheck(host: host, port: port, evaluator: trust)
        self.trustCheck = trustCheck
        sec_protocol_options_set_verify_block(secOptions, { _, secTrust, complete in
            complete(trustCheck.evaluate(sec_trust_copy_ref(secTrust).takeRetainedValue()))
        }, queue)

        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port) ?? 64738,
            using: NWParameters(tls: tls, tcp: tcp)
        )
        connection.stateUpdateHandler = { [weak self] state in self?.handle(state) }
    }

    /// Connects and completes the TLS handshake.
    func start() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                self.readyContinuation = continuation
                self.connection.start(queue: self.queue)
            }
        }
    }

    func send(_ frame: Frame) {
        connection.send(content: frame.encoded, completion: .contentProcessed { [weak self] error in
            if let error { self?.fail(.connectionFailed(error.localizedDescription)) }
        })
    }

    func cancel() {
        queue.async {
            self.finish(nil)
            self.connection.cancel()
        }
    }

    // MARK: - Queue-confined

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            readyContinuation?.resume()
            readyContinuation = nil
            receive()
        case .failed(let error), .waiting(let error):
            // `.waiting` means no route / refused; for an interactive client that is a failure.
            if let rejected = trustCheck.rejectedCertificate {
                fail(.untrustedCertificate(rejected))
            } else {
                fail(.connectionFailed(Self.describe(error)))
            }
        case .cancelled:
            finish(nil)
        default:
            break
        }
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                do throws(FramingError) {
                    let decoded = try decoder.decode(data)
                    if !decoded.isEmpty { framesContinuation.yield(decoded) }
                } catch {
                    return fail(.framing(error))
                }
            }
            if let error { return fail(.connectionFailed(Self.describe(error))) }
            if isComplete { return fail(.closedByServer) }
            receive()
        }
    }

    private func fail(_ error: ControlChannelError) {
        finish(error)
        connection.cancel()
    }

    private func finish(_ error: ControlChannelError?) {
        guard !isFinished else { return }
        isFinished = true
        if let readyContinuation {
            readyContinuation.resume(throwing: error ?? .closedByServer)
            self.readyContinuation = nil
        }
        framesContinuation.finish(throwing: error)
    }

    private static func describe(_ error: NWError) -> String {
        switch error {
        case .tls(let status):
            (SecCopyErrorMessageString(status, nil) as String?) ?? "TLS error \(status)"
        default:
            error.localizedDescription
        }
    }
}

/// Runs the server trust evaluation during the TLS handshake and remembers a rejected
/// certificate so the failure can be reported as `.untrustedCertificate`.
/// Only touched on the control channel's queue.
private final class TrustCheck: @unchecked Sendable {
    let host: String
    let port: UInt16
    let evaluator: any ServerTrustEvaluating
    private(set) var rejectedCertificate: ServerCertificateInfo?

    init(host: String, port: UInt16, evaluator: any ServerTrustEvaluating) {
        self.host = host
        self.port = port
        self.evaluator = evaluator
    }

    func evaluate(_ secTrust: SecTrust) -> Bool {
        SecTrustSetPolicies(secTrust, SecPolicyCreateSSL(true, host as CFString))
        let isSystemTrusted = SecTrustEvaluateWithError(secTrust, nil)

        guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate], let leaf = chain.first else {
            return false
        }
        let der = SecCertificateCopyData(leaf) as Data
        let info = ServerCertificateInfo(
            host: host,
            port: port,
            sha256Fingerprint: SHA256.hash(data: der).hexString,
            isSystemTrusted: isSystemTrusted
        )
        let accepted = evaluator.shouldTrust(info)
        rejectedCertificate = accepted ? nil : info
        return accepted
    }
}
