import Foundation
import MumbleCore

/// Exporting and importing identities and trusted server certificates (Settings › Identities).
extension IdentitiesModel {
    /// What an export of `identities` identities and `certificates` certificates produces: a
    /// single file when there is only one thing to write, a zip otherwise.
    enum BackupFormat: Equatable {
        case pkcs12, certificates, archive

        init?(identities: Int, certificates: Int) {
            switch (identities, certificates) {
            case (0, 0): return nil
            case (1, 0): self = .pkcs12
            case (0, _): self = .certificates
            default: self = .archive
            }
        }
    }

    /// One identity's result in an import.
    enum ImportOutcome: Sendable {
        case imported(String)
        case alreadyPresent(String)
        case needsPassword(IdentityBackup.Identity)
        case failed(String, String)
    }

    /// Writes the chosen identities (all protected with `password`) and certificates to `url`.
    func exportBackup(
        identityIDs: [UUID], certificates: [StoredServerCertificate], password: String, to url: URL
    ) async throws {
        guard let format = BackupFormat(identities: identityIDs.count, certificates: certificates.count) else { return }
        let library = library
        let names = Dictionary(entries.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        isWorking = true
        defer { isWorking = false }
        try await Task.detached(priority: .userInitiated) {
            let identities = try identityIDs.map { id in
                guard let data = try library.store(for: id).exportPKCS12(password: password) else {
                    throw IdentityError.noIdentityInFile
                }
                return IdentityBackup.Identity(name: names[id] ?? "Identity", pkcs12: data)
            }
            switch format {
            case .pkcs12:
                try identities[0].pkcs12.write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            case .certificates:
                try IdentityBackup.encodeCertificates(certificates).write(to: url, options: .atomic)
            case .archive:
                try IdentityBackup.writeArchive(identities: identities, certificates: certificates, to: url)
            }
        }.value
    }

    /// Reads backup files (zip, p12, certificates json) off the main thread.
    nonisolated static func readBackup(_ urls: [URL]) async throws -> IdentityBackup.Contents {
        try await Task.detached(priority: .userInitiated) { try IdentityBackup.read(urls) }.value
    }

    /// Imports identities whose certificate isn't here yet. Ones that need another password
    /// come back as `.needsPassword`.
    func importIdentities(_ identities: [IdentityBackup.Identity], password: String) async -> [ImportOutcome] {
        let library = library
        isWorking = true
        let outcomes = await Task.detached(priority: .userInitiated) {
            identities.map { identity -> ImportOutcome in
                do {
                    let added = try library.importPKCS12IfNew(identity.pkcs12, password: password, name: identity.name)
                    return added == nil ? .alreadyPresent(identity.name) : .imported(identity.name)
                } catch IdentityError.wrongPassword {
                    return .needsPassword(identity)
                } catch {
                    return .failed(identity.name, String(describing: error))
                }
            }
        }.value
        isWorking = false
        await refresh()
        return outcomes
    }
}
