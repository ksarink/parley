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
    case file(String)

    public var description: String {
        switch self {
        case .keychain(let status):
            (SecCopyErrorMessageString(status, nil) as String?) ?? "Keychain error \(status)"
        case .invalidCertificate: "The certificate could not be read."
        case .invalidPrivateKey(let reason): "The private key could not be read: \(reason)"
        case .wrongPassword: "The password for the certificate file is wrong."
        case .noIdentityInFile: "The file does not contain a certificate with a private key."
        case .file(let reason): "The certificate file could not be saved: \(reason)"
        }
    }
}

/// Stores the user's client identity as a PKCS#12 file, readable only by the user
/// (`~/Library/Application Support/Parley/identity.p12` by default), like desktop Mumble
/// keeps its certificate in its own settings.
///
/// Why not the keychain: macOS ties a login-keychain key to the exact app build that created
/// it unless the app is signed with a developer team. Ad-hoc signed builds change identity on
/// every build and are then silently refused the key during the TLS handshake. The identity
/// is loaded into memory only (`kSecImportToMemoryOnly`), so the keychain is never involved.
public struct IdentityStore: Sendable {
    public let fileURL: URL

    /// Fixed: the file permissions protect the file. Exports use a password the user chooses.
    private static let filePassword = "parley"

    public init(fileURL: URL = IdentityStore.defaultFileURL) {
        self.fileURL = fileURL
    }

    public static var defaultFileURL: URL {
        URL.applicationSupportDirectory.appending(components: "Parley", "identity.p12")
    }

    /// The stored identity, if any.
    public func load() throws(IdentityError) -> ClientIdentity? {
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        return try Self.identity(fromPKCS12: data, password: Self.filePassword)
    }

    /// Returns the stored identity, generating and storing a new one on first use.
    public func loadOrCreate(commonName: String) throws -> ClientIdentity {
        if let existing = try load() { return existing }
        return try save(CertificateGenerator.makeSelfSigned(commonName: commonName))
    }

    /// Stores a generated certificate + key, replacing any stored identity.
    @discardableResult
    public func save(_ generated: GeneratedCertificate) throws(IdentityError) -> ClientIdentity {
        try save(certificateDER: generated.certificateDER, pkcs1PrivateKeyDER: generated.privateKeyDER)
    }

    /// Imports a `.p12` exported from desktop Mumble (or another client), replacing the stored identity.
    @discardableResult
    public func importPKCS12(_ data: Data, password: String) throws(IdentityError) -> ClientIdentity {
        let imported = try Self.identity(fromPKCS12: data, password: password)
        guard let certificate = imported.certificate else { throw .invalidCertificate }
        var key: SecKey?
        let status = SecIdentityCopyPrivateKey(imported.secIdentity, &key)
        guard status == errSecSuccess, let key else { throw .keychain(status) }
        let attributes = SecKeyCopyAttributes(key) as? [CFString: Any]
        guard (attributes?[kSecAttrKeyType] as? String) == (kSecAttrKeyTypeRSA as String) else {
            throw .invalidPrivateKey("only RSA keys are supported")
        }
        guard let keyDER = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
            throw .invalidPrivateKey("the key cannot be exported")
        }
        return try save(certificateDER: SecCertificateCopyData(certificate) as Data, pkcs1PrivateKeyDER: keyDER)
    }

    /// The stored identity as a `.p12` protected with `password`, e.g. to move it to desktop Mumble.
    public func exportPKCS12(password: String) throws(IdentityError) -> Data? {
        guard let identity = try load(), let certificate = identity.certificate else { return nil }
        var key: SecKey?
        let status = SecIdentityCopyPrivateKey(identity.secIdentity, &key)
        guard status == errSecSuccess, let key, let keyDER = SecKeyCopyExternalRepresentation(key, nil) as Data? else {
            throw .invalidPrivateKey("the key cannot be exported")
        }
        do {
            return try PKCS12.encode(
                certificateDER: SecCertificateCopyData(certificate) as Data, pkcs1PrivateKeyDER: keyDER,
                password: password, friendlyName: identity.commonName ?? "Parley"
            )
        } catch {
            throw .file(String(describing: error))
        }
    }

    /// Removes the stored identity.
    public func delete() throws(IdentityError) {
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            throw .file(error.localizedDescription)
        }
    }

    // MARK: - Private

    private func save(certificateDER: Data, pkcs1PrivateKeyDER: Data) throws(IdentityError) -> ClientIdentity {
        let commonName = SecCertificateCreateWithData(nil, certificateDER as CFData).flatMap { certificate in
            var name: CFString?
            SecCertificateCopyCommonName(certificate, &name)
            return name as String?
        }
        let data: Data
        do {
            data = try PKCS12.encode(
                certificateDER: certificateDER, pkcs1PrivateKeyDER: pkcs1PrivateKeyDER,
                password: Self.filePassword, friendlyName: commonName ?? "Parley"
            )
        } catch {
            throw .file(String(describing: error))
        }
        // Verify before replacing anything.
        let identity = try Self.identity(fromPKCS12: data, password: Self.filePassword)
        do {
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            // Create with owner-only permissions before any key material is written.
            let temporary = directory.appending(component: ".\(fileURL.lastPathComponent).\(UUID().uuidString)")
            guard FileManager.default.createFile(atPath: temporary.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let handle = try FileHandle(forWritingTo: temporary)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: temporary)
        } catch {
            throw .file(error.localizedDescription)
        }
        return identity
    }

    /// Reads a `.p12` in memory only (nothing is stored).
    static func identity(fromPKCS12 data: Data, password: String) throws(IdentityError) -> ClientIdentity {
        do {
            return try decode(pkcs12: data, passphrase: password)
        } catch IdentityError.wrongPassword where password.isEmpty {
            // PKCS#12 can encode an empty password two ways. OpenSSL, and so desktop Mumble (which
            // exports without a password by default), uses just the terminating NUL; macOS takes
            // "" as no bytes at all and only accepts such files as "\0".
            return try decode(pkcs12: data, passphrase: "\u{0}")
        }
    }

    private static func decode(pkcs12 data: Data, passphrase password: String) throws(IdentityError) -> ClientIdentity {
        var items: CFArray?
        let options: [CFString: Any] = [kSecImportExportPassphrase: password, kSecImportToMemoryOnly: true]
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &items)
        if status == errSecAuthFailed || status == errSecPkcs12VerifyFailure { throw .wrongPassword }
        guard status == errSecSuccess else { throw .keychain(status) }
        guard let entries = items as? [[CFString: Any]],
              let identityRef = entries.first?[kSecImportItemIdentity],
              CFGetTypeID(identityRef as CFTypeRef) == SecIdentityGetTypeID() else {
            throw .noIdentityInFile
        }
        // swiftlint:disable:next force_cast
        return ClientIdentity(identityRef as! SecIdentity) // type checked above
    }
}

extension Sequence<UInt8> {
    var hexString: String { map { String(format: "%02x", $0) }.joined() }
}
