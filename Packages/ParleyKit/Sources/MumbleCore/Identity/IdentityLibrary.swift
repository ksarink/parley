import Foundation

/// One of the user's identities: a name for it and the certificate it uses.
public struct IdentityInfo: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public var name: String

    public init(id: UUID = UUID(), name: String) {
        self.id = id
        self.name = name
    }
}

/// Several client identities, each a `.p12` in its own file (see `IdentityStore`), plus an
/// index with their names, their order and which one is the default:
///
///     ~/Library/Application Support/Parley/Identities/index.json
///     ~/Library/Application Support/Parley/Identities/<id>.p12
///
/// The single `identity.p12` of earlier versions becomes the first (default) identity.
/// Not thread-safe by itself; the app uses it from one place at a time, off the main thread.
public struct IdentityLibrary: Sendable {
    public let directory: URL
    private let legacyFile: URL?

    private struct Index: Codable {
        var identities: [IdentityInfo] = []
        var defaultID: UUID?
    }

    public init(
        directory: URL = URL.applicationSupportDirectory.appending(components: "Parley", "Identities"),
        legacyFile: URL? = IdentityStore.defaultFileURL
    ) {
        self.directory = directory
        self.legacyFile = legacyFile
    }

    // MARK: Reading

    /// All identities in the user's order. Moves a legacy `identity.p12` in on first use.
    public func identities() throws(IdentityError) -> [IdentityInfo] {
        try loadIndex().identities
    }

    public func defaultID() throws(IdentityError) -> UUID? {
        let index = try loadIndex()
        return index.defaultID ?? index.identities.first?.id
    }

    public func store(for id: UUID) -> IdentityStore {
        IdentityStore(fileURL: directory.appending(component: "\(id.uuidString).p12"))
    }

    /// The identity `id`, or the default one if `id` is nil or unknown. Creates a first identity
    /// named `fallbackName` when there is none yet.
    public func loadOrCreate(_ id: UUID?, fallbackName: String) throws -> (IdentityInfo, ClientIdentity) {
        var index = try loadIndex()
        let chosen = index.identities.first { $0.id == id }
            ?? index.identities.first { $0.id == index.defaultID }
            ?? index.identities.first
        if let chosen, let identity = try store(for: chosen.id).load() {
            return (chosen, identity)
        }
        let info = try create(name: fallbackName, in: &index)
        guard let identity = try store(for: info.id).load() else { throw IdentityError.noIdentityInFile }
        return (info, identity)
    }

    // MARK: Changing

    /// Generates a new self-signed identity whose certificate carries `name`.
    @discardableResult
    public func create(name: String) throws -> IdentityInfo {
        var index = try loadIndex()
        return try create(name: name, in: &index)
    }

    /// Adds an identity from a `.p12` (e.g. exported from desktop Mumble), named after its
    /// certificate.
    @discardableResult
    public func importPKCS12(_ data: Data, password: String) throws(IdentityError) -> IdentityInfo {
        var index = try loadIndex()
        let id = UUID()
        let identity = try store(for: id).importPKCS12(data, password: password)
        let info = IdentityInfo(id: id, name: identity.commonName ?? "Imported")
        index.identities.append(info)
        if index.defaultID == nil { index.defaultID = id }
        try save(index)
        return info
    }

    /// Adds a `.p12` unless an identity with the same certificate is already here; returns nil
    /// then. `name` (e.g. the backup's file name) replaces the certificate's name if given.
    public func importPKCS12IfNew(_ data: Data, password: String, name: String? = nil) throws(IdentityError) -> IdentityInfo? {
        let incoming = try IdentityStore.identity(fromPKCS12: data, password: password)
        guard let fingerprint = incoming.sha1Fingerprint else { throw .invalidCertificate }
        for info in try identities() {
            let existing = (try? store(for: info.id).load()).flatMap { $0 }
            if existing?.sha1Fingerprint == fingerprint { return nil }
        }
        var info = try importPKCS12(data, password: password)
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty {
            try rename(info.id, to: trimmed)
            info.name = trimmed
        }
        return info
    }

    public func rename(_ id: UUID, to name: String) throws(IdentityError) {
        var index = try loadIndex()
        guard let position = index.identities.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        index.identities[position].name = trimmed
        try save(index)
    }

    /// Puts the identities in this order. Ids not listed keep their relative order after the
    /// listed ones; unknown ids are ignored.
    public func setOrder(_ ids: [UUID]) throws(IdentityError) {
        var index = try loadIndex()
        let listed = ids.compactMap { id in index.identities.first { $0.id == id } }
        let rest = index.identities.filter { identity in !ids.contains(identity.id) }
        index.identities = listed + rest
        try save(index)
    }

    public func setDefault(_ id: UUID) throws(IdentityError) {
        var index = try loadIndex()
        guard index.identities.contains(where: { $0.id == id }) else { return }
        index.defaultID = id
        try save(index)
    }

    /// Removes the identity and its certificate file.
    public func delete(_ id: UUID) throws(IdentityError) {
        var index = try loadIndex()
        index.identities.removeAll { $0.id == id }
        if index.defaultID == id { index.defaultID = index.identities.first?.id }
        try save(index)
        try store(for: id).delete()
    }

    // MARK: - Private

    private var indexURL: URL { directory.appending(component: "index.json") }

    private func create(name: String, in index: inout Index) throws -> IdentityInfo {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let info = IdentityInfo(name: trimmed.isEmpty ? "Parley" : trimmed)
        try store(for: info.id).save(CertificateGenerator.makeSelfSigned(commonName: info.name))
        index.identities.append(info)
        if index.defaultID == nil { index.defaultID = info.id }
        try save(index)
        return info
    }

    private func loadIndex() throws(IdentityError) -> Index {
        if let data = try? Data(contentsOf: indexURL) {
            guard let index = try? JSONDecoder().decode(Index.self, from: data) else {
                throw .file("The list of identities is damaged (\(indexURL.path)).")
            }
            return index
        }
        return try migrateLegacyFile()
    }

    /// Earlier versions kept one identity in `identity.p12`: make it the first identity.
    private func migrateLegacyFile() throws(IdentityError) -> Index {
        var index = Index()
        guard let legacyFile, let identity = try IdentityStore(fileURL: legacyFile).load() else { return index }
        let info = IdentityInfo(name: identity.commonName ?? "Default")
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.moveItem(at: legacyFile, to: store(for: info.id).fileURL)
        } catch {
            throw .file(error.localizedDescription)
        }
        index.identities = [info]
        index.defaultID = info.id
        try save(index)
        return index
    }

    private func save(_ index: Index) throws(IdentityError) {
        do {
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(index).write(to: indexURL, options: .atomic)
        } catch {
            throw .file(error.localizedDescription)
        }
    }
}
