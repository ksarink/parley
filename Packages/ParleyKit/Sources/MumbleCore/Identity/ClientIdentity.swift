import Crypto
import Foundation
import Security

/// A TLS client identity (certificate + private key), as used to authenticate to servers.
///
/// `SecIdentity` is an immutable CoreFoundation object and safe to share across threads.
public struct ClientIdentity: @unchecked Sendable {
    public let secIdentity: SecIdentity

    public init(_ secIdentity: SecIdentity) {
        self.secIdentity = secIdentity
    }

    public var certificate: SecCertificate? {
        var cert: SecCertificate?
        SecIdentityCopyCertificate(secIdentity, &cert)
        return cert
    }

    public var commonName: String? {
        guard let certificate else { return nil }
        var name: CFString?
        SecCertificateCopyCommonName(certificate, &name)
        return name as String?
    }

    /// SHA-1 of the certificate — the "certificate hash" servers use to recognise registered users.
    public var sha1Fingerprint: String? {
        guard let certificate else { return nil }
        let der = SecCertificateCopyData(certificate) as Data
        return Insecure.SHA1.hash(data: der).hexString
    }
}

public enum IdentityError: Error, Equatable, CustomStringConvertible {
    case keychain(OSStatus)
    case invalidCertificate
    case invalidPrivateKey(String)
    case wrongPassword
    case noIdentityInFile

    public var description: String {
        switch self {
        case .keychain(let status):
            (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"
        case .invalidCertificate: "The certificate could not be read."
        case .invalidPrivateKey(let reason): "The private key could not be read: \(reason)"
        case .wrongPassword: "The password for the certificate file is wrong."
        case .noIdentityInFile: "The file does not contain a certificate with a private key."
        }
    }
}

/// Stores the user's client identity in the login keychain.
///
/// The private key carries our label; the certificate is found through the key's public-key
/// hash (macOS forces certificate labels to the certificate's common name).
///
/// Uses the file-based login keychain so that it works for ad-hoc signed development builds
/// (the data-protection keychain requires a signing team). During development macOS may ask
/// once per build for access to the key; choose "Always Allow".
public struct KeychainIdentityStore: Sendable {
    public let label: String

    public init(label: String = "Parley Client Certificate") {
        self.label = label
    }

    /// The stored identity, if any.
    public func load() throws(IdentityError) -> ClientIdentity? {
        guard let publicKeyHash = try storedKeyHash(),
              let certificate = try certificate(publicKeyHash: publicKeyHash) else {
            return nil
        }
        var identity: SecIdentity?
        let status = SecIdentityCreateWithCertificate(nil, certificate, &identity)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let identity else { throw .keychain(status) }
        return ClientIdentity(identity)
    }

    /// Returns the stored identity, generating and storing a new one on first use.
    public func loadOrCreate(commonName: String) throws -> ClientIdentity {
        if let existing = try load() { return existing }
        return try save(CertificateGenerator.makeSelfSigned(commonName: commonName))
    }

    /// Stores a generated certificate + key, replacing any stored identity.
    @discardableResult
    public func save(_ generated: GeneratedCertificate) throws(IdentityError) -> ClientIdentity {
        guard let certificate = SecCertificateCreateWithData(nil, generated.certificateDER as CFData) else {
            throw .invalidCertificate
        }
        let keyAttributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(generated.privateKeyDER as CFData, keyAttributes as CFDictionary, &error) else {
            let reason = error?.takeRetainedValue().localizedDescription ?? "unknown"
            throw .invalidPrivateKey(reason)
        }
        // The keychain pairs a certificate with its private key through the key's application
        // label: SHA-1 of the public key. Keys created from raw data don't get one automatically.
        guard let publicKey = SecKeyCopyPublicKey(key),
              let publicKeyData = SecKeyCopyExternalRepresentation(publicKey, nil) as Data? else {
            throw .invalidPrivateKey("could not derive public key")
        }
        let publicKeyHash = Data(Insecure.SHA1.hash(data: publicKeyData))

        try delete()
        try add([kSecClass: kSecClassCertificate, kSecValueRef: certificate])
        try add([
            kSecClass: kSecClassKey,
            kSecValueRef: key,
            kSecAttrLabel: label,
            kSecAttrApplicationLabel: publicKeyHash,
        ])

        var identity: SecIdentity?
        let status = SecIdentityCreateWithCertificate(nil, certificate, &identity)
        guard status == errSecSuccess, let identity else { throw .keychain(status) }
        return ClientIdentity(identity)
    }

    /// Imports a `.p12` exported from desktop Mumble (or another client), replacing the stored identity.
    @discardableResult
    public func importPKCS12(_ data: Data, password: String) throws(IdentityError) -> ClientIdentity {
        var items: CFArray?
        let status = SecPKCS12Import(data as CFData, [kSecImportExportPassphrase: password] as CFDictionary, &items)
        if status == errSecAuthFailed || status == errSecPkcs12VerifyFailure { throw .wrongPassword }
        guard status == errSecSuccess else { throw .keychain(status) }
        guard let entries = items as? [[CFString: Any]],
              let identityRef = entries.first?[kSecImportItemIdentity] else {
            throw .noIdentityInFile
        }
        // swiftlint:disable:next force_cast
        let identity = identityRef as! SecIdentity // kSecImportItemIdentity is always a SecIdentity

        var key: SecKey?
        let keyStatus = SecIdentityCopyPrivateKey(identity, &key)
        guard keyStatus == errSecSuccess, let key else { throw .keychain(keyStatus) }

        try delete()
        // SecPKCS12Import added certificate and key to the keychain; label the key so `load()` finds it.
        let update = SecItemUpdate(
            [kSecClass: kSecClassKey, kSecValueRef: key, kSecUseDataProtectionKeychain: false] as CFDictionary,
            [kSecAttrLabel: label] as CFDictionary
        )
        guard update == errSecSuccess else { throw .keychain(update) }
        return ClientIdentity(identity)
    }

    /// Removes the stored key and its certificate.
    public func delete() throws(IdentityError) {
        guard let publicKeyHash = try storedKeyHash() else { return }
        try deleteItems([kSecClass: kSecClassCertificate, kSecAttrPublicKeyHash: publicKeyHash])
        try deleteItems([kSecClass: kSecClassKey, kSecAttrLabel: label])
    }

    // MARK: - Private

    /// Public-key hash (application label) of the private key stored under our label.
    private func storedKeyHash() throws(IdentityError) -> Data? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey,
            kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrLabel: label,
            kSecUseDataProtectionKeychain: false,
            kSecReturnAttributes: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw .keychain(status) }
        return (result as? [CFString: Any])?[kSecAttrApplicationLabel] as? Data
    }

    private func certificate(publicKeyHash: Data) throws(IdentityError) -> SecCertificate? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassCertificate,
            kSecAttrPublicKeyHash: publicKeyHash,
            kSecUseDataProtectionKeychain: false,
            kSecReturnRef: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let item, CFGetTypeID(item) == SecCertificateGetTypeID() else {
            throw .keychain(status)
        }
        // swiftlint:disable:next force_cast
        return (item as! SecCertificate) // type checked above
    }

    private func add(_ attributes: [CFString: Any]) throws(IdentityError) {
        var attributes = attributes
        // Explicitly the file-based login keychain: the data-protection keychain needs a signing team.
        attributes[kSecUseDataProtectionKeychain] = false
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else { throw .keychain(status) }
    }

    private func deleteItems(_ query: [CFString: Any]) throws(IdentityError) {
        var query = query
        query[kSecUseDataProtectionKeychain] = false
        query[kSecMatchLimit] = kSecMatchLimitAll
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw .keychain(status) }
    }
}

extension Sequence<UInt8> {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
