import Foundation
import Testing
@testable import MumbleCore

struct TrustOnFirstUseStoreTests {
    private func makeStore() throws -> TrustOnFirstUseStore {
        TrustOnFirstUseStore(defaults: try #require(UserDefaults(suiteName: "parley-trust-\(UUID().uuidString)")))
    }

    private func certificate(_ fingerprint: String, system: Bool = false, host: String = "voice.example") -> ServerCertificateInfo {
        ServerCertificateInfo(host: host, port: 64738, sha256Fingerprint: fingerprint, isSystemTrusted: system)
    }

    @Test func unknownSelfSignedIsFirstUse() throws {
        let store = try makeStore()
        #expect(!store.shouldTrust(certificate("aa")))
        #expect(store.previousTrust(for: certificate("aa")) == .none)
    }

    @Test func changedSelfSignedCertificateIsReportedAsChange() throws {
        let store = try makeStore()
        store.trust(certificate("aa"))
        #expect(store.shouldTrust(certificate("aa")))
        #expect(!store.shouldTrust(certificate("bb")))
        #expect(store.previousTrust(for: certificate("bb")) == .userTrusted(fingerprint: "aa"))
        // Host names compare case-insensitively.
        #expect(store.previousTrust(for: certificate("bb", host: "VOICE.example")) == .userTrusted(fingerprint: "aa"))
    }

    @Test func selfSignedAfterAuthoritySignedIsReportedAsChange() throws {
        let store = try makeStore()
        #expect(store.shouldTrust(certificate("ca", system: true)))
        #expect(!store.shouldTrust(certificate("bb")))
        #expect(store.previousTrust(for: certificate("bb")) == .systemTrusted(fingerprint: "ca"))
        // Another server is unaffected.
        #expect(store.previousTrust(for: certificate("bb", host: "other.example")) == .none)
    }

    @Test func trustingReplacesThePreviousTrust() throws {
        let store = try makeStore()
        _ = store.shouldTrust(certificate("ca", system: true))
        store.trust(certificate("bb"))
        #expect(store.shouldTrust(certificate("bb")))
        #expect(store.previousTrust(for: certificate("bb")) == .none)
        #expect(store.previousTrust(for: certificate("cc")) == .userTrusted(fingerprint: "bb"))
    }

    @Test func allowOnceIsNotSaved() throws {
        let suite = "parley-trust-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let store = TrustOnFirstUseStore(defaults: defaults)
        store.trust(certificate("aa"))
        store.allowOnce(certificate("bb"))
        #expect(!store.shouldTrust(certificate("cc"))) // only the certificate that was allowed
        #expect(store.shouldTrust(certificate("bb")))
        #expect(store.trustedFingerprint(host: "voice.example", port: 64738) == "aa")

        // The next connection warns again: the allowance was used up, nothing was saved.
        #expect(!store.shouldTrust(certificate("bb")))
        #expect(store.previousTrust(for: certificate("bb")) == .userTrusted(fingerprint: "aa"))
        let restarted = TrustOnFirstUseStore(defaults: defaults)
        #expect(!restarted.shouldTrust(certificate("bb")))
    }

    @Test func listsAndForgetsStoredCertificates() throws {
        let store = try makeStore()
        store.trust(certificate("bb", host: "b.example"))
        _ = store.shouldTrust(certificate("ca", system: true, host: "A.example"))
        store.allowOnce(certificate("cc", host: "b.example"))

        let stored = store.storedCertificates()
        #expect(stored.map(\.address) == ["a.example:64738", "b.example:64738"])
        #expect(stored.map(\.kind) == [.signedByAuthority, .trustedByUser])
        #expect(stored[1].sha256Fingerprint == "bb")

        store.forget(stored[1])
        #expect(!store.shouldTrust(certificate("bb", host: "b.example")))
        #expect(!store.shouldTrust(certificate("cc", host: "b.example"))) // allow once is gone too
        #expect(store.previousTrust(for: certificate("bb", host: "b.example")) == .none)

        store.forget(stored[0])
        #expect(store.previousTrust(for: certificate("dd", host: "a.example")) == .none)
        #expect(store.storedCertificates().isEmpty)
    }
}
