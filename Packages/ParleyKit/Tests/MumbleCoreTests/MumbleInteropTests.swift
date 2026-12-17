import Foundation
import Testing
@testable import MumbleCore

/// `.p12` files as desktop Mumble writes them: through OpenSSL, without a password by default.
/// The fixtures were made with `openssl pkcs12 -export -passout pass:` (OpenSSL 4.1) from a
/// throwaway self-signed RSA key, once with the current defaults (PBES2/AES-256, SHA-256 MAC)
/// and once with `-legacy` (3DES/RC2, SHA-1 MAC, as older Mumble versions wrote them).
struct MumbleInteropTests {
    private static let modernWithoutPassword = """
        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
        """

    private static let legacyWithoutPassword = """
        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
        """

    private func fixture(_ base64: String) throws -> Data {
        try #require(Data(base64Encoded: base64.filter { !$0.isWhitespace }))
    }

    @Test(arguments: [modernWithoutPassword, legacyWithoutPassword])
    func importsPasswordlessOpenSSLExport(base64: String) throws {
        let directory = FileManager.default.temporaryDirectory.appending(component: "parley-interop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = IdentityLibrary(directory: directory, legacyFile: nil)
        let info = try library.importPKCS12(try fixture(base64), password: "")
        let identity = try #require(try library.store(for: info.id).load())
        #expect(identity.commonName == "mumble-user")
    }
}
