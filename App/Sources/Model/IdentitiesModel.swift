import Foundation
import MumbleCore
import Observation

/// The user's identities (client certificates) for Settings and the connect screen. File and
/// key work runs off the main thread.
@MainActor @Observable
final class IdentitiesModel {
    struct Entry: Identifiable, Equatable {
        var info: IdentityInfo
        /// SHA-1, as servers show it, grouped for reading.
        var fingerprint: String
        var id: UUID { info.id }
        var name: String { info.name }
    }

    private(set) var entries: [Entry] = []
    private(set) var defaultID: UUID?
    /// Also set by the backup functions (IdentitiesModel+Backup.swift).
    var isWorking = false
    private(set) var loadError: String?

    @ObservationIgnored let library: IdentityLibrary

    init(library: IdentityLibrary = IdentityLibrary()) {
        self.library = library
    }

    func name(of id: UUID?) -> String? {
        entries.first { $0.id == (id ?? defaultID) }?.name
    }

    func refresh() async {
        let library = library
        let result = await Task.detached { () -> Result<([Entry], UUID?), IdentityError> in
            do throws(IdentityError) {
                let entries = try library.identities().map { info in
                    let fingerprint = (try? library.store(for: info.id).load())?.sha1Fingerprint ?? ""
                    return Entry(info: info, fingerprint: Self.grouped(fingerprint))
                }
                return .success((entries, try library.defaultID()))
            } catch {
                return .failure(error)
            }
        }.value
        switch result {
        case .success(let (entries, defaultID)):
            // The default first, the others in the user's order.
            self.entries = entries.filter { $0.id == defaultID } + entries.filter { $0.id != defaultID }
            self.defaultID = defaultID
            loadError = nil
        case .failure(let error):
            loadError = error.description
        }
    }

    /// The chosen identity (or the default; a first one is created if there is none).
    func loadOrCreate(_ id: UUID?, fallbackName: String) async throws -> (IdentityInfo, ClientIdentity) {
        let library = library
        let result = try await Task.detached(priority: .userInitiated) {
            try library.loadOrCreate(id, fallbackName: fallbackName)
        }.value
        if !entries.contains(where: { $0.id == result.0.id }) { await refresh() }
        return result
    }

    func create(name: String) async throws {
        let library = library
        try await run { try library.create(name: name) }
    }

    func importFile(_ data: Data, password: String) async throws {
        let library = library
        try await run { try library.importPKCS12(data, password: password) }
    }

    func export(_ id: UUID, password: String) async throws -> Data {
        let store = library.store(for: id)
        let data = try await Task.detached(priority: .userInitiated) { try store.exportPKCS12(password: password) }.value
        guard let data else { throw IdentityError.noIdentityInFile }
        return data
    }

    func rename(_ id: UUID, to name: String) async throws {
        let library = library
        try await run { try library.rename(id, to: name) }
    }

    func delete(_ id: UUID) async throws {
        let library = library
        try await run { try library.delete(id) }
    }

    /// Reorders the identities after the default one (which always stays first), with offsets
    /// as SwiftUI's `onMove` gives them for that part of the list.
    func moveOthers(fromOffsets source: IndexSet, toOffset destination: Int) async throws {
        var others = entries.filter { $0.id != defaultID }
        others.move(fromOffsets: source, toOffset: destination)
        let order = entries.filter { $0.id == defaultID }.map(\.id) + others.map(\.id)
        // Show it right away; the reload after saving confirms it.
        entries = order.compactMap { id in entries.first { $0.id == id } }
        let library = library
        try await run { try library.setOrder(order) }
    }

    /// Moves one of the non-default identities one place up (-1) or down (+1).
    func move(_ id: UUID, by step: Int) async throws {
        let others = entries.filter { $0.id != defaultID }
        guard let position = others.firstIndex(where: { $0.id == id }) else { return }
        let target = position + step
        guard others.indices.contains(target) else { return }
        try await moveOthers(fromOffsets: [position], toOffset: step > 0 ? target + 1 : target)
    }

    func canMove(_ id: UUID, by step: Int) -> Bool {
        let others = entries.filter { $0.id != defaultID }
        guard let position = others.firstIndex(where: { $0.id == id }) else { return false }
        return others.indices.contains(position + step)
    }

    func setDefault(_ id: UUID) async throws {
        let library = library
        try await run { try library.setDefault(id) }
    }

    /// Runs a change off the main thread, then reloads the list.
    private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws {
        isWorking = true
        defer { isWorking = false }
        _ = try await Task.detached(priority: .userInitiated, operation: work).value
        await refresh()
    }

    private nonisolated static func grouped(_ hex: String) -> String {
        stride(from: 0, to: hex.count, by: 2).map { offset -> String in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return String(hex[start..<hex.index(start, offsetBy: 2)])
        }.joined(separator: ":").uppercased()
    }
}
