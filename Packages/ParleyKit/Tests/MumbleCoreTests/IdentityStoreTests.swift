import Foundation
import Testing
@testable import MumbleCore

struct IdentityStoreTests {
    private func temporaryStore() -> IdentityStore {
        IdentityStore(fileURL: FileManager.default.temporaryDirectory
            .appending(components: "parley-tests-\(UUID().uuidString)", "identity.p12"))
    }

    /// Published PKCS#12 KDF vectors (password "smeg", one iteration).
    @Test func keyDerivationMatchesKnownVectors() {
        let encryptionKey = PKCS12.deriveKey(
            password: "smeg", salt: Data([0x0A, 0x58, 0xCF, 0x64, 0x53, 0x0D, 0x82, 0x3F]), id: 1, iterations: 1, length: 24
        )
        #expect(encryptionKey.hexString == "8aaae6297b6cb04642ab5b077851284eb7128f1a2a7fbca3")
        let macKey = PKCS12.deriveKey(
            password: "smeg", salt: Data([0x3D, 0x83, 0xC0, 0xE4, 0x54, 0x6A, 0xC1, 0x40]), id: 3, iterations: 1, length: 20
        )
        #expect(macKey.hexString == "8d967d88f6caa9d714800ab3d48051d63f73a312")
    }

    @Test func savesAndLoadsWithoutKeychain() throws {
        let store = temporaryStore()
        defer { try? store.delete() }
        #expect(try store.load() == nil)

        let saved = try store.loadOrCreate(commonName: "parley-file-test")
        let loaded = try #require(try store.load())
        #expect(loaded.sha1Fingerprint == saved.sha1Fingerprint)
        #expect(loaded.commonName == "parley-file-test")
        // Second call must not generate a new certificate (it is the user's account).
        #expect(try store.loadOrCreate(commonName: "other").sha1Fingerprint == saved.sha1Fingerprint)

        let permissions = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? Int
        #expect(permissions == 0o600)

        try store.delete()
        #expect(try store.load() == nil)
    }

    /// The key must actually be usable for signing (what the TLS handshake does).
    @Test func loadedKeyCanSign() throws {
        let store = temporaryStore()
        defer { try? store.delete() }
        let identity = try store.loadOrCreate(commonName: "parley-sign-test")
        var key: SecKey?
        #expect(SecIdentityCopyPrivateKey(identity.secIdentity, &key) == errSecSuccess)
        let privateKey = try #require(key)
        var error: Unmanaged<CFError>?
        let signature = SecKeyCreateSignature(privateKey, .rsaSignatureMessagePKCS1v15SHA256, Data("hi".utf8) as CFData, &error)
        #expect(signature != nil, "\(String(describing: error?.takeRetainedValue()))")
    }

    @Test func exportImportRoundTrip() throws {
        let source = temporaryStore()
        let destination = temporaryStore()
        defer {
            try? source.delete()
            try? destination.delete()
        }
        let original = try source.loadOrCreate(commonName: "parley-export-test")
        let exported = try #require(try source.exportPKCS12(password: "correct horse"))

        #expect(throws: IdentityError.wrongPassword) { try destination.importPKCS12(exported, password: "wrong") }
        let imported = try destination.importPKCS12(exported, password: "correct horse")
        #expect(imported.sha1Fingerprint == original.sha1Fingerprint)
        #expect(try destination.load()?.sha1Fingerprint == original.sha1Fingerprint)
    }

    /// Desktop Mumble exports without a password by default; that must work both ways.
    @Test func exportImportWithoutPassword() throws {
        let source = temporaryStore()
        let destination = temporaryStore()
        defer {
            try? source.delete()
            try? destination.delete()
        }
        let original = try source.loadOrCreate(commonName: "parley-empty-password")
        let exported = try #require(try source.exportPKCS12(password: ""))
        let imported = try destination.importPKCS12(exported, password: "")
        #expect(imported.sha1Fingerprint == original.sha1Fingerprint)
    }
}
