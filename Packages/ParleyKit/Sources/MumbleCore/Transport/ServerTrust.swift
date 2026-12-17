import Foundation
import Synchronization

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

    /// `AA:BB:CC…` grouping for display.
    public var formattedFingerprint: String { Self.format(fingerprint: sha256Fingerprint) }

    /// `AA:BB:CC…` grouping of a lowercase hex fingerprint.
    public static func format(fingerprint hex: String) -> String {
        stride(from: 0, to: hex.count, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            let end = hex.index(start, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            return String(hex[start..<end]).uppercased()
        }.joined(separator: ":")
    }
}

/// Decides whether to accept a server certificate. Called on a network queue during the
/// TLS handshake: must be fast and must not block on UI.
public protocol ServerTrustEvaluating: Sendable {
    func shouldTrust(_ certificate: ServerCertificateInfo) -> Bool
}

/// What was trusted for a server before it presented a certificate we don't accept.
public enum PreviousServerTrust: Sendable, Equatable {
    /// Never connected (or never trusted anything): ordinary trust on first use.
    case none
    /// Its certificate used to be signed by an authority macOS trusts; now it is not.
    case systemTrusted(fingerprint: String)
    /// The user trusted a different self-signed certificate for it.
    case userTrusted(fingerprint: String)

    /// Whether the server's certificate changed from one that was trusted.
    public var isChange: Bool { self != .none }
}

/// A server certificate remembered by `TrustOnFirstUseStore`.
public struct StoredServerCertificate: Sendable, Hashable, Identifiable {
    public enum Kind: Int, Sendable {
        /// A self-signed certificate the user chose to trust.
        case trustedByUser
        /// Signed by an authority macOS trusts: remembered to notice a switch to self-signed.
        case signedByAuthority
    }

    /// `host:port`, host in lowercase.
    public let address: String
    /// SHA-256 of the certificate, lowercase hex.
    public let sha256Fingerprint: String
    public let kind: Kind

    public init(address: String, sha256Fingerprint: String, kind: Kind) {
        self.address = address
        self.sha256Fingerprint = sha256Fingerprint
        self.kind = kind
    }

    public var id: String { "\(kind.rawValue) \(address)" }
    public var formattedFingerprint: String { ServerCertificateInfo.format(fingerprint: sha256Fingerprint) }
}

/// Trust-on-first-use: accept system-trusted certificates, plus self-signed ones whose
/// fingerprint the user accepted before. Most Mumble servers use self-signed certificates.
///
/// An unknown certificate is rejected; the session reports `.untrustedCertificate` and the
/// UI asks the user, then calls `trust(_:)` (or `allowOnce(_:)`) and reconnects. Servers
/// with a system-trusted certificate are remembered, so that a later self-signed one is
/// reported as a change (`previousTrust(for:)`) rather than as a first use.
public final class TrustOnFirstUseStore: ServerTrustEvaluating, @unchecked Sendable {
    // @unchecked: persistent state lives in UserDefaults, which is thread-safe; the rest
    // is behind a Mutex.
    private let defaults: UserDefaults
    private let key = "TrustedServerFingerprints"
    private let systemTrustedKey = "SystemTrustedServerFingerprints"
    /// Certificates allowed for the next connection only, never saved. Keyed like the stored ones.
    private let allowedOnce = Mutex<[String: String]>([:])

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func shouldTrust(_ certificate: ServerCertificateInfo) -> Bool {
        let entry = Self.entryKey(certificate.host, certificate.port)
        if certificate.isSystemTrusted {
            rememberSystemTrusted(certificate, entry: entry)
            return true
        }
        // Used up by the connection it was given for: the next one warns again.
        let allowed = allowedOnce.withLock { allowed in
            guard allowed[entry] == certificate.sha256Fingerprint else { return false }
            allowed[entry] = nil
            return true
        }
        if allowed { return true }
        return trustedFingerprint(host: certificate.host, port: certificate.port) == certificate.sha256Fingerprint
    }

    /// Trusts a self-signed certificate for its server from now on, replacing whatever was
    /// trusted for it before.
    public func trust(_ certificate: ServerCertificateInfo) {
        let entry = Self.entryKey(certificate.host, certificate.port)
        update(key) { $0[entry] = certificate.sha256Fingerprint }
        update(systemTrustedKey) { $0[entry] = nil }
        allowedOnce.withLock { $0[entry] = nil }
    }

    /// Accepts a certificate for the next connection to its server only, without saving it.
    /// Any later connection (a reconnect too) asks again.
    public func allowOnce(_ certificate: ServerCertificateInfo) {
        let entry = Self.entryKey(certificate.host, certificate.port)
        allowedOnce.withLock { $0[entry] = certificate.sha256Fingerprint }
    }

    public func trustedFingerprint(host: String, port: UInt16) -> String? {
        (defaults.dictionary(forKey: key) as? [String: String])?[Self.entryKey(host, port)]
    }

    /// What was trusted for `certificate`'s server before, other than this certificate.
    public func previousTrust(for certificate: ServerCertificateInfo) -> PreviousServerTrust {
        let entry = Self.entryKey(certificate.host, certificate.port)
        if let old = (defaults.dictionary(forKey: systemTrustedKey) as? [String: String])?[entry],
           !certificate.isSystemTrusted {
            return .systemTrusted(fingerprint: old)
        }
        if let old = trustedFingerprint(host: certificate.host, port: certificate.port),
           old != certificate.sha256Fingerprint {
            return .userTrusted(fingerprint: old)
        }
        return .none
    }

    /// Every server with a stored certificate, sorted by address.
    public func storedCertificates() -> [StoredServerCertificate] {
        func entries(_ key: String, _ kind: StoredServerCertificate.Kind) -> [StoredServerCertificate] {
            (defaults.dictionary(forKey: key) as? [String: String] ?? [:]).map { address, fingerprint in
                StoredServerCertificate(address: address, sha256Fingerprint: fingerprint, kind: kind)
            }
        }
        return (entries(key, .trustedByUser) + entries(systemTrustedKey, .signedByAuthority)).sorted {
            ($0.address, $0.kind.rawValue) < ($1.address, $1.kind.rawValue)
        }
    }

    /// Removes a stored certificate (and an "allow once" for its server). A server you trusted
    /// is then asked about again, like on first use; for one signed by an authority, a later
    /// self-signed certificate is no longer reported as a change.
    public func forget(_ certificate: StoredServerCertificate) {
        switch certificate.kind {
        case .trustedByUser: update(key) { $0[certificate.address] = nil }
        case .signedByAuthority: update(systemTrustedKey) { $0[certificate.address] = nil }
        }
        allowedOnce.withLock { $0[certificate.address] = nil }
    }

    /// Adds certificates from a backup: new servers are added, an existing entry of the same
    /// kind for a server is replaced. Nothing is removed.
    @discardableResult
    public func importCertificates(_ certificates: [StoredServerCertificate]) -> (added: Int, updated: Int) {
        var added = 0
        var updated = 0
        for certificate in certificates {
            let storeKey = certificate.kind == .trustedByUser ? key : systemTrustedKey
            let address = certificate.address.lowercased()
            update(storeKey) { all in
                switch all[address] {
                case nil: added += 1
                case certificate.sha256Fingerprint: return
                default: updated += 1
                }
                all[address] = certificate.sha256Fingerprint
            }
            allowedOnce.withLock { $0[address] = nil }
        }
        return (added, updated)
    }

    private func rememberSystemTrusted(_ certificate: ServerCertificateInfo, entry: String) {
        let stored = (defaults.dictionary(forKey: systemTrustedKey) as? [String: String])?[entry]
        guard stored != certificate.sha256Fingerprint else { return } // no write on every connect
        update(systemTrustedKey) { $0[entry] = certificate.sha256Fingerprint }
    }

    private func update(_ key: String, _ change: (inout [String: String]) -> Void) {
        var all = defaults.dictionary(forKey: key) as? [String: String] ?? [:]
        change(&all)
        defaults.set(all, forKey: key)
    }

    private static func entryKey(_ host: String, _ port: UInt16) -> String { "\(host.lowercased()):\(port)" }
}

/// Accepts every certificate. Only for tests against local servers.
public struct TrustAllServers: ServerTrustEvaluating {
    public init() {}
    public func shouldTrust(_ certificate: ServerCertificateInfo) -> Bool { true }
}
