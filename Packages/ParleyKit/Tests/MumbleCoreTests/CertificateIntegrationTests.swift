import Foundation
import Testing
@testable import MumbleCore

/// The server certificate's details against the local docker servers (Tools/test-server),
/// which use the certificate the server generated itself. Enable with PARLEY_INTEGRATION=1.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PARLEY_INTEGRATION"] == "1"))
struct CertificateIntegrationTests {
    @Test(arguments: SessionIntegrationTests.servers.map(\.port))
    func certificateDetailsAreRead(port: UInt16) async throws {
        let session = Session(configuration: SessionConfiguration(
            address: ServerAddress(host: "127.0.0.1", port: port),
            username: "parley-cert-\(port)", identity: nil, trust: TrustAllServers()
        ))
        Task { await session.connect() }
        let deadline = ContinuousClock.now + .seconds(5)
        while await session.state != .connected, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let certificate = try #require(await session.serverInfo.certificate)
        print("Certificate on \(port): \(certificate)")
        #expect(!certificate.subject.isEmpty && certificate.subject != "?")
        #expect(certificate.issuer != "?")
        #expect(certificate.isSelfSigned)
        #expect(!certificate.isSystemTrusted)
        #expect(certificate.fingerprint.count == 32 * 3 - 1)
        let until = try #require(certificate.validUntil)
        let from = try #require(certificate.validFrom)
        #expect(from < .now && until > .now)
        await session.disconnect()
    }
}

