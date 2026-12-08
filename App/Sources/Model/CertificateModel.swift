import Foundation
import MumbleCore
import Observation

/// The user's client certificate for the Settings window: what it is, export, import and
/// replace. Changes apply from the next connection.
@MainActor @Observable
final class CertificateModel {
    struct Info: Equatable {
        var commonName: String
        /// SHA-1, as servers show it, grouped for reading.
        var fingerprint: String
    }

    /// `nil` before the first connection created one.
    private(set) var info: Info?
    private(set) var isWorking = false

    @ObservationIgnored private let store: IdentityStore

    init(store: IdentityStore) {
        self.store = store
    }

    func refresh() async {
        let store = store
        let identity = await Task.detached { try? store.load() }.value
        info = identity.map(Self.info(for:))
    }

    /// The certificate as a `.p12` protected with `password` (may be empty).
    func export(password: String) async throws -> Data {
        let store = store
        let data = try await run { try store.exportPKCS12(password: password) }
        guard let data else { throw IdentityError.noIdentityInFile }
        return data
    }

    /// Replaces the certificate with one from a `.p12` file. Throws `IdentityError.wrongPassword`
    /// if `password` doesn't open it.
    func importFile(_ data: Data, password: String) async throws {
        let store = store
        let identity = try await run { try store.importPKCS12(data, password: password) }
        info = Self.info(for: identity)
    }

    /// Replaces the certificate with a newly generated one.
    func createNew(commonName: String) async throws {
        let store = store
        let identity = try await run {
            try store.save(CertificateGenerator.makeSelfSigned(commonName: commonName))
        }
        info = Self.info(for: identity)
    }

    /// Runs slow key work (RSA generation, PKCS#12) off the main thread.
    private func run<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        isWorking = true
        defer { isWorking = false }
        return try await Task.detached(priority: .userInitiated, operation: work).value
    }

    private static func info(for identity: ClientIdentity) -> Info {
        let hex = identity.sha1Fingerprint ?? ""
        let grouped = stride(from: 0, to: hex.count, by: 2).map { offset -> String in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            return String(hex[start..<hex.index(start, offsetBy: 2)])
        }.joined(separator: ":")
        return Info(commonName: identity.commonName ?? "Unnamed", fingerprint: grouped.uppercased())
    }
}
