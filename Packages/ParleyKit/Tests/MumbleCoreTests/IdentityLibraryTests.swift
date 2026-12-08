import Foundation
import Testing
@testable import MumbleCore

struct IdentityLibraryTests {
    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appending(component: "parley-library-\(UUID().uuidString)")
    }

    @Test func createsFirstIdentityOnDemandAndKeepsTheDefault() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = IdentityLibrary(directory: directory, legacyFile: nil)
        #expect(try library.identities().isEmpty)

        let (first, identity) = try library.loadOrCreate(nil, fallbackName: "alice")
        #expect(first.name == "alice")
        #expect(identity.commonName == "alice")
        #expect(try library.defaultID() == first.id)

        let second = try library.create(name: "alice-work")
        #expect(try library.identities().map(\.name) == ["alice", "alice-work"])
        // Asking for a specific one gives that one; nil or an unknown id gives the default.
        #expect(try library.loadOrCreate(second.id, fallbackName: "x").0 == second)
        #expect(try library.loadOrCreate(nil, fallbackName: "x").0 == first)
        #expect(try library.loadOrCreate(UUID(), fallbackName: "x").0 == first)

        try library.setDefault(second.id)
        #expect(try library.loadOrCreate(nil, fallbackName: "x").0 == second)
    }

    @Test func renameDeleteAndImport() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = IdentityLibrary(directory: directory, legacyFile: nil)
        let first = try library.create(name: "one")
        let second = try library.create(name: "two")

        try library.rename(second.id, to: "  Work  ")
        #expect(try library.identities().last?.name == "Work")
        try library.rename(second.id, to: "   ") // ignored
        #expect(try library.identities().last?.name == "Work")

        let exported = try #require(try library.store(for: first.id).exportPKCS12(password: ""))
        try library.delete(first.id)
        #expect(try library.identities().map(\.id) == [second.id])
        #expect(try library.defaultID() == second.id) // default moved on
        #expect(try library.store(for: first.id).load() == nil)

        let imported = try library.importPKCS12(exported, password: "")
        #expect(imported.name == "one")
        #expect(try library.identities().count == 2)
    }

    @Test func keepsTheChosenOrder() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = IdentityLibrary(directory: directory, legacyFile: nil)
        let one = try library.create(name: "one")
        let two = try library.create(name: "two")
        let three = try library.create(name: "three")
        try library.setOrder([three.id, one.id])
        #expect(try library.identities().map(\.name) == ["three", "one", "two"])
        try library.setOrder([UUID(), two.id])
        #expect(try library.identities().map(\.name) == ["two", "three", "one"])
    }

    @Test func migratesTheSingleLegacyIdentity() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let legacy = IdentityStore(fileURL: directory.appending(components: "old", "identity.p12"))
        let old = try legacy.loadOrCreate(commonName: "legacy-user")

        let library = IdentityLibrary(directory: directory.appending(component: "Identities"), legacyFile: legacy.fileURL)
        let identities = try library.identities()
        #expect(identities.map(\.name) == ["legacy-user"])
        #expect(try library.defaultID() == identities.first?.id)
        let first = try #require(identities.first)
        let migrated = try #require(try library.store(for: first.id).load())
        #expect(migrated.sha1Fingerprint == old.sha1Fingerprint) // same certificate, so registrations still work
        #expect(!FileManager.default.fileExists(atPath: legacy.fileURL.path))
        // A second look doesn't migrate again.
        #expect(try library.identities().count == 1)
    }
}
