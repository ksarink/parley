import Foundation
import Security
import Testing
@testable import MumbleCore

struct CertificateGeneratorTests {
    @Test func generatedCertificateIsUsableBySecurityFramework() throws {
        let generated = try CertificateGenerator.makeSelfSigned(commonName: "parley-test")

        let certificate = try #require(SecCertificateCreateWithData(nil, generated.certificateDER as CFData))
        var commonName: CFString?
        SecCertificateCopyCommonName(certificate, &commonName)
        #expect(commonName as String? == "parley-test")

        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        var error: Unmanaged<CFError>?
        let privateKey = try #require(SecKeyCreateWithData(generated.privateKeyDER as CFData, attributes as CFDictionary, &error))
        #expect(SecKeyGetBlockSize(privateKey) * 8 == 2048)

        // The key belongs to the certificate.
        let certificatePublicKey = try #require(SecCertificateCopyKey(certificate))
        let derivedPublicKey = try #require(SecKeyCopyPublicKey(privateKey))
        #expect(SecKeyCopyExternalRepresentation(certificatePublicKey, nil) as Data?
            == SecKeyCopyExternalRepresentation(derivedPublicKey, nil) as Data?)
    }
}
