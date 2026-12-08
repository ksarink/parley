import Crypto
import Foundation
import Security

/// What the server's certificate says, for the server information.
public struct ServerCertificateDetails: Sendable, Equatable {
    /// Common name (or the summary macOS shows) of the subject, e.g. "mumble.example.com".
    public var subject: String
    /// Common name and organisation of the issuer, e.g. "R11 (Let's Encrypt)".
    public var issuer: String
    public var validFrom: Date?
    public var validUntil: Date?
    /// Host names the certificate is valid for.
    public var dnsNames: [String]
    /// SHA-256 of the leaf certificate, `aa:bb:…`.
    public var fingerprint: String
    /// Whether macOS trusts it for the host we connected to (e.g. Let's Encrypt); otherwise
    /// the user accepted it (typically self-signed).
    public var isSystemTrusted: Bool
    /// Issued by itself (no certificate authority).
    public var isSelfSigned: Bool
    /// Certificates in the chain the server sent, leaf included.
    public var chainLength: Int

    public init(
        subject: String, issuer: String, validFrom: Date?, validUntil: Date?, dnsNames: [String],
        fingerprint: String, isSystemTrusted: Bool, isSelfSigned: Bool, chainLength: Int
    ) {
        self.subject = subject
        self.issuer = issuer
        self.validFrom = validFrom
        self.validUntil = validUntil
        self.dnsNames = dnsNames
        self.fingerprint = fingerprint
        self.isSystemTrusted = isSystemTrusted
        self.isSelfSigned = isSelfSigned
        self.chainLength = chainLength
    }

    /// Reads the leaf of `chain`.
    init?(chain: [SecCertificate], isSystemTrusted: Bool) {
        guard let leaf = chain.first else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        let values = (SecCertificateCopyValues(leaf, nil, nil) as? [String: Any]) ?? [:]
        let subjectName = Self.names(values[kSecOIDX509V1SubjectName as String])
        let issuerName = Self.names(values[kSecOIDX509V1IssuerName as String])

        subject = subjectName[kSecOIDCommonName as String]
            ?? (SecCertificateCopySubjectSummary(leaf) as String?) ?? "?"
        let issuerCN = issuerName[kSecOIDCommonName as String]
        let issuerOrg = issuerName[kSecOIDOrganizationName as String]
        issuer = switch (issuerCN, issuerOrg) {
        case let (name?, org?) where name != org: "\(name) (\(org))"
        case let (name?, _): name
        case let (nil, org?): org
        default: "?"
        }
        validFrom = Self.date(values[kSecOIDX509V1ValidityNotBefore as String])
        validUntil = Self.date(values[kSecOIDX509V1ValidityNotAfter as String])
        dnsNames = Self.dnsNames(values[kSecOIDSubjectAltName as String])
        fingerprint = SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined(separator: ":")
        self.isSystemTrusted = isSystemTrusted
        isSelfSigned = subjectName == issuerName
        chainLength = chain.count
    }

    // MARK: SecCertificateCopyValues parsing

    private static func value(_ entry: Any?) -> Any? {
        (entry as? [String: Any])?[kSecPropertyKeyValue as String]
    }

    /// OID → value of a distinguished name.
    private static func names(_ entry: Any?) -> [String: String] {
        var result: [String: String] = [:]
        for item in value(entry) as? [[String: Any]] ?? [] {
            if let oid = item[kSecPropertyKeyLabel as String] as? String,
               let text = item[kSecPropertyKeyValue as String] as? String, result[oid] == nil {
                result[oid] = text
            }
        }
        return result
    }

    private static func date(_ entry: Any?) -> Date? {
        (value(entry) as? NSNumber).map { Date(timeIntervalSinceReferenceDate: $0.doubleValue) }
    }

    private static func dnsNames(_ entry: Any?) -> [String] {
        (value(entry) as? [[String: Any]] ?? []).compactMap { item in
            guard item[kSecPropertyKeyLabel as String] as? String == "DNS Name" else { return nil }
            return item[kSecPropertyKeyValue as String] as? String
        }
    }
}
