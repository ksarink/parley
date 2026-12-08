import _CryptoExtras
import Foundation
import SwiftASN1
import X509

/// A freshly generated client certificate and its private key, in DER form.
public struct GeneratedCertificate: Sendable {
    /// X.509 certificate, DER.
    public let certificateDER: Data
    /// RSA private key, PKCS#1 DER (the format `SecKeyCreateWithData` expects).
    public let privateKeyDER: Data
}

/// Creates self-signed client certificates, as desktop Mumble does.
///
/// Servers identify registered users by the certificate's hash, so the certificate *is*
/// the user's account: it must be generated once and kept (Keychain + export).
public enum CertificateGenerator {
    /// RSA-2048 for maximum server compatibility (desktop Mumble uses RSA-2048 too).
    public static func makeSelfSigned(
        commonName: String,
        validity: TimeInterval = 20 * 365 * 24 * 3600,
        now: Date = Date()
    ) throws -> GeneratedCertificate {
        let rsaKey = try _RSA.Signing.PrivateKey(keySize: .bits2048)
        let key = Certificate.PrivateKey(rsaKey)
        let name = try DistinguishedName { CommonName(commonName) }

        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: key.publicKey,
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(validity),
            issuer: name,
            subject: name,
            signatureAlgorithm: .sha256WithRSAEncryption,
            extensions: try Certificate.Extensions {
                Critical(BasicConstraints.notCertificateAuthority)
                Critical(KeyUsage(digitalSignature: true, keyEncipherment: true))
                try ExtendedKeyUsage([.clientAuth])
            },
            issuerPrivateKey: key
        )

        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return GeneratedCertificate(
            certificateDER: Data(serializer.serializedBytes),
            privateKeyDER: rsaKey.derRepresentation
        )
    }
}
