import Foundation

/// What the client learned about a server's TLS certificate during the handshake.
public struct ServerCertificateInfo: Sendable, Equatable {
    public let host: String
    public let port: UInt16
    /// SHA-256 of the leaf certificate DER, lowercase hex.
    public let sha256Fingerprint: String
    /// Whether the chain validates against the system trust store for `host`.
    public let isSystemTrusted: Bool

    public init(host: String, port: UInt16, sha256Fingerprint: String, isSystemTrusted: Bool) {
        self.host = host
        self.port = port
        self.sha256Fingerprint = sha256Fingerprint
        self.isSystemTrusted = isSystemTrusted
    }

    /// `aa:bb:cc…` grouping for display.
    public var formattedFingerprint: String {
        stride(from: 0, to: sha256Fingerprint.count, by: 2).map { offset in
            let start = sha256Fingerprint.index(sha256Fingerprint.startIndex, offsetBy: offset)
            let end = sha256Fingerprint.index(start, offsetBy: 2, limitedBy: sha256Fingerprint.endIndex)
                ?? sha256Fingerprint.endIndex
            return String(sha256Fingerprint[start..<end]).uppercased()
        }.joined(separator: ":")
    }
}

/// Decides whether to accept a server certificate. Called on a network queue during the
/// TLS handshake: must be fast and must not block on UI.
public protocol ServerTrustEvaluating: Sendable {
    func shouldTrust(_ certificate: ServerCertificateInfo) -> Bool
}

/// Trust-on-first-use: accept system-trusted certificates, plus self-signed ones whose
/// fingerprint the user accepted before. Most Mumble servers use self-signed certificates.
///
/// An unknown certificate is rejected; the session reports `.untrustedCertificate` and the
/// UI asks the user, then calls `trust(_:)` and reconnects.
public final class TrustOnFirstUseStore: ServerTrustEvaluating, @unchecked Sendable {
    // @unchecked: all state lives in UserDefaults, which is thread-safe.
    private let defaults: UserDefaults
    private let key = "TrustedServerFingerprints"

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func shouldTrust(_ certificate: ServerCertificateInfo) -> Bool {
        if certificate.isSystemTrusted { return true }
        return trustedFingerprint(host: certificate.host, port: certificate.port) == certificate.sha256Fingerprint
    }

    public func trust(_ certificate: ServerCertificateInfo) {
        var all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        all[Self.entryKey(certificate.host, certificate.port)] = certificate.sha256Fingerprint
        defaults.set(all, forKey: key)
    }

    public func trustedFingerprint(host: String, port: UInt16) -> String? {
        (defaults.dictionary(forKey: key) as? [String: String])?[Self.entryKey(host, port)]
    }

    private static func entryKey(_ host: String, _ port: UInt16) -> String { "\(host.lowercased()):\(port)" }
}

/// Accepts every certificate. Only for tests against local servers.
public struct TrustAllServers: ServerTrustEvaluating {
    public init() {}
    public func shouldTrust(_ certificate: ServerCertificateInfo) -> Bool { true }
}
