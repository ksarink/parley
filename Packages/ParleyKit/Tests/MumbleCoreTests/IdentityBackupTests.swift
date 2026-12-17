import Foundation
import Testing
@testable import MumbleCore

struct IdentityBackupTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(component: "parley-backup-test-\(UUID().uuidString)")
    }

    private let fingerprintA = String(repeating: "ab", count: 32)
    private let fingerprintB = String(repeating: "cd", count: 32)

    @Test func certificatesFileRoundTripsAndDropsInvalidEntries() throws {
        let certificates = [
            StoredServerCertificate(address: "voice.example:64738", sha256Fingerprint: fingerprintA, kind: .trustedByUser),
            StoredServerCertificate(address: "ca.example:443", sha256Fingerprint: fingerprintB, kind: .signedByAuthority),
        ]
        let data = try IdentityBackup.encodeCertificates(certificates)
        #expect(try IdentityBackup.decodeCertificates(data) == certificates)

        let mixed = Data("""
            {"format":"parley-server-certificates","version":1,"certificates":[
              {"address":"ok.example:1","sha256":"\(fingerprintA.uppercased())","kind":"trusted"},
              {"address":"no-port","sha256":"\(fingerprintA)","kind":"trusted"},
              {"address":"short.example:1","sha256":"abcd","kind":"trusted"}]}
            """.utf8)
        #expect(try IdentityBackup.decodeCertificates(mixed).map(\.address) == ["ok.example:1"])
        #expect(throws: IdentityBackup.BackupError.self) { try IdentityBackup.decodeCertificates(Data("{}".utf8)) }
    }

    @Test func fileNamesAreSafeAndUnique() {
        var taken: Set<String> = []
        #expect(IdentityBackup.fileName(for: "Work", taken: &taken) == "Work.p12")
        #expect(IdentityBackup.fileName(for: "work", taken: &taken) == "work 2.p12")
        #expect(IdentityBackup.fileName(for: "../a/b:c", taken: &taken) == "-a-b-c.p12")
        #expect(IdentityBackup.fileName(for: "  ", taken: &taken) == "Identity.p12")
    }

    @Test func archiveRoundTripsIdentitiesAndCertificates() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = IdentityLibrary(directory: directory.appending(component: "ids"), legacyFile: nil)
        let alice = try library.create(name: "alice")
        let work = try library.create(name: "work/home")
        let identities = try [alice, work].map { info in
            IdentityBackup.Identity(name: info.name, pkcs12: try #require(try library.store(for: info.id).exportPKCS12(password: "secret")))
        }
        let certificate = StoredServerCertificate(address: "voice.example:64738", sha256Fingerprint: fingerprintA, kind: .trustedByUser)
        let archive = directory.appending(component: "backup.zip")

        try IdentityBackup.writeArchive(identities: identities, certificates: [certificate], to: archive)
        let contents = try IdentityBackup.read([archive])

        #expect(contents.identities.map(\.name).sorted() == ["alice", "work-home"])
        #expect(contents.certificates == [certificate])
        #expect(contents.skipped.isEmpty)
    }

    @Test func importSkipsIdentitiesThatAreAlreadyThere() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = IdentityLibrary(directory: directory.appending(component: "a"), legacyFile: nil)
        let original = try source.create(name: "alice")
        let data = try #require(try source.store(for: original.id).exportPKCS12(password: "pw"))

        let target = IdentityLibrary(directory: directory.appending(component: "b"), legacyFile: nil)
        #expect(throws: IdentityError.wrongPassword) { try target.importPKCS12IfNew(data, password: "") }
        let imported = try #require(try target.importPKCS12IfNew(data, password: "pw", name: "Alice (Laptop)"))
        #expect(imported.name == "Alice (Laptop)")
        #expect(try target.identities().map(\.name) == ["Alice (Laptop)"])
        // The same certificate again: nothing added.
        #expect(try target.importPKCS12IfNew(data, password: "pw", name: "again") == nil)
        #expect(try target.identities().count == 1)
    }

    @Test func importedCertificatesAreAddedOrReplacedButNeverRemoved() throws {
        let store = TrustOnFirstUseStore(defaults: try #require(UserDefaults(suiteName: "parley-trust-\(UUID().uuidString)")))
        store.trust(ServerCertificateInfo(host: "Old.example", port: 1, sha256Fingerprint: fingerprintA, isSystemTrusted: false))
        store.trust(ServerCertificateInfo(host: "keep.example", port: 2, sha256Fingerprint: fingerprintA, isSystemTrusted: false))

        let result = store.importCertificates([
            StoredServerCertificate(address: "old.example:1", sha256Fingerprint: fingerprintB, kind: .trustedByUser),
            StoredServerCertificate(address: "new.example:3", sha256Fingerprint: fingerprintA, kind: .trustedByUser),
            StoredServerCertificate(address: "keep.example:2", sha256Fingerprint: fingerprintA, kind: .trustedByUser),
        ])

        #expect(result.added == 1)
        #expect(result.updated == 1)
        #expect(store.trustedFingerprint(host: "old.example", port: 1) == fingerprintB)
        #expect(store.trustedFingerprint(host: "new.example", port: 3) == fingerprintA)
        #expect(store.trustedFingerprint(host: "keep.example", port: 2) == fingerprintA)
    }
}
