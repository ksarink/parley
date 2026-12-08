import CommonCrypto
import Crypto
import Foundation

/// Minimal PKCS#12 (RFC 7292) writer: one certificate and its RSA private key.
///
/// Same layout as `openssl pkcs12 -export` (OpenSSL 3 defaults): the key in a
/// `pkcs8ShroudedKeyBag` encrypted with PBES2 (PBKDF2-HMAC-SHA256, AES-256-CBC), the
/// certificate unencrypted, and an HMAC-SHA1 password MAC. macOS only imports encrypted key
/// bags; a plain `keyBag` is silently skipped.
enum PKCS12 {
    static func encode(certificateDER: Data, pkcs1PrivateKeyDER: Data, password: String, friendlyName: String) throws -> Data {
        // Pairs key and certificate for importers.
        let localKeyID = Data(Insecure.SHA1.hash(data: certificateDER))
        let attributes = DERWriter.set([
            DERWriter.sequence([DERWriter.oid(OID.localKeyID), DERWriter.set([DERWriter.octetString(localKeyID)])]),
            DERWriter.sequence([DERWriter.oid(OID.friendlyName), DERWriter.set([DERWriter.bmpString(friendlyName)])]),
        ])

        let certBag = DERWriter.sequence([
            DERWriter.oid(OID.certBag),
            DERWriter.explicit(0, DERWriter.sequence([
                DERWriter.oid(OID.x509Certificate),
                DERWriter.explicit(0, DERWriter.octetString(certificateDER)),
            ])),
            attributes,
        ])
        let privateKeyInfo = DERWriter.sequence([
            DERWriter.integer(0),
            DERWriter.sequence([DERWriter.oid(OID.rsaEncryption), DERWriter.null]),
            DERWriter.octetString(pkcs1PrivateKeyDER),
        ])
        let keyBag = DERWriter.sequence([
            DERWriter.oid(OID.shroudedKeyBag),
            DERWriter.explicit(0, try encryptPBES2(privateKeyInfo, password: password)),
            attributes,
        ])

        let authenticatedSafe = DERWriter.sequence([
            dataContentInfo(DERWriter.sequence([certBag])),
            dataContentInfo(DERWriter.sequence([keyBag])),
        ])

        let salt = randomBytes(16)
        let macKey = deriveKey(password: password, salt: salt, id: 3, iterations: iterations, length: 20)
        let mac = Data(HMAC<Insecure.SHA1>.authenticationCode(for: authenticatedSafe, using: SymmetricKey(data: macKey)))
        let macData = DERWriter.sequence([
            DERWriter.sequence([DERWriter.sequence([DERWriter.oid(OID.sha1), DERWriter.null]), DERWriter.octetString(mac)]),
            DERWriter.octetString(salt),
            DERWriter.integer(iterations),
        ])

        return DERWriter.sequence([DERWriter.integer(3), dataContentInfo(authenticatedSafe), macData])
    }

    private static let iterations = 2048

    private static func randomBytes(_ count: Int) -> Data {
        var generator = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) })
    }

    /// `EncryptedPrivateKeyInfo` with PBES2 (RFC 8018). The password is used as UTF-8, as
    /// OpenSSL does for PBES2 inside PKCS#12.
    private static func encryptPBES2(_ plaintext: Data, password: String) throws -> Data {
        let salt = randomBytes(16)
        let initializationVector = randomBytes(kCCBlockSizeAES128)
        let passwordBytes = Array(password.utf8)

        var key = [UInt8](repeating: 0, count: kCCKeySizeAES256)
        let derived = salt.withUnsafeBytes { saltBytes in
            passwordBytes.withUnsafeBufferPointer { passwordBuffer in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBuffer.baseAddress.map { UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self) },
                    passwordBytes.count,
                    saltBytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                    &key, key.count
                )
            }
        }
        guard derived == kCCSuccess else { throw PKCS12Error.encryptionFailed(derived) }

        var ciphertext = [UInt8](repeating: 0, count: plaintext.count + kCCBlockSizeAES128)
        var written = 0
        let status = plaintext.withUnsafeBytes { input in
            initializationVector.withUnsafeBytes { ivBytes in
                CCCrypt(
                    CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                    key, key.count, ivBytes.baseAddress,
                    input.baseAddress, plaintext.count,
                    &ciphertext, ciphertext.count, &written
                )
            }
        }
        guard status == kCCSuccess else { throw PKCS12Error.encryptionFailed(status) }

        let algorithm = DERWriter.sequence([
            DERWriter.oid(OID.pbes2),
            DERWriter.sequence([
                DERWriter.sequence([
                    DERWriter.oid(OID.pbkdf2),
                    DERWriter.sequence([
                        DERWriter.octetString(salt),
                        DERWriter.integer(iterations),
                        DERWriter.sequence([DERWriter.oid(OID.hmacWithSHA256), DERWriter.null]),
                    ]),
                ]),
                DERWriter.sequence([DERWriter.oid(OID.aes256CBC), DERWriter.octetString(initializationVector)]),
            ]),
        ])
        return DERWriter.sequence([algorithm, DERWriter.octetString(Data(ciphertext.prefix(written)))])
    }

    private static func dataContentInfo(_ content: Data) -> Data {
        DERWriter.sequence([DERWriter.oid(OID.data), DERWriter.explicit(0, DERWriter.octetString(content))])
    }

    /// RFC 7292 appendix B.2 key derivation with SHA-1.
    static func deriveKey(password: String, salt: Data, id: UInt8, iterations: Int, length: Int) -> Data {
        let blockSize = 64 // SHA-1 input block size
        // Password as BMPString with terminating NUL; an empty password is empty.
        var passwordBytes = Data()
        if !password.isEmpty {
            for unit in password.utf16 { passwordBytes += [UInt8(unit >> 8), UInt8(unit & 0xFF)] }
            passwordBytes += [0, 0]
        }
        func stretch(_ data: Data) -> Data {
            guard !data.isEmpty else { return Data() }
            let count = blockSize * ((data.count + blockSize - 1) / blockSize)
            return Data((0..<count).map { data[data.startIndex + $0 % data.count] })
        }
        let diversifier = Data(repeating: id, count: blockSize)
        var input = [UInt8](stretch(salt) + stretch(passwordBytes))

        var result = Data()
        while result.count < length {
            var block = Data(Insecure.SHA1.hash(data: diversifier + input))
            for _ in 1..<iterations { block = Data(Insecure.SHA1.hash(data: block)) }
            result += block
            guard result.count < length else { break }
            // I_j = (I_j + B + 1) mod 2^(blockSize·8) for each blockSize-byte block of I.
            let filler = [UInt8](stretch(block))
            for start in stride(from: 0, to: input.count, by: blockSize) {
                var carry = 1
                for index in (0..<blockSize).reversed() {
                    let sum = Int(input[start + index]) + Int(filler[index]) + carry
                    input[start + index] = UInt8(sum & 0xFF)
                    carry = sum >> 8
                }
            }
        }
        return result.prefix(length)
    }

    private enum OID {
        static let data = "1.2.840.113549.1.7.1"
        static let shroudedKeyBag = "1.2.840.113549.1.12.10.1.2"
        static let pbes2 = "1.2.840.113549.1.5.13"
        static let pbkdf2 = "1.2.840.113549.1.5.12"
        static let hmacWithSHA256 = "1.2.840.113549.2.9"
        static let aes256CBC = "2.16.840.1.101.3.4.1.42"
        static let certBag = "1.2.840.113549.1.12.10.1.3"
        static let x509Certificate = "1.2.840.113549.1.9.22.1"
        static let localKeyID = "1.2.840.113549.1.9.21"
        static let friendlyName = "1.2.840.113549.1.9.20"
        static let rsaEncryption = "1.2.840.113549.1.1.1"
        static let sha1 = "1.3.14.3.2.26"
    }
}

enum PKCS12Error: Error {
    case encryptionFailed(CCCryptorStatus)
}

/// Just enough DER encoding for `PKCS12`.
enum DERWriter {
    static func tlv(_ tag: UInt8, _ content: Data) -> Data {
        var out = Data([tag])
        if content.count < 0x80 {
            out.append(UInt8(content.count))
        } else {
            var length = content.count
            var bytes: [UInt8] = []
            while length > 0 {
                bytes.insert(UInt8(length & 0xFF), at: 0)
                length >>= 8
            }
            out.append(0x80 | UInt8(bytes.count))
            out += bytes
        }
        return out + content
    }

    static func sequence(_ items: [Data]) -> Data { tlv(0x30, items.reduce(Data(), +)) }
    static func set(_ items: [Data]) -> Data { tlv(0x31, items.sorted { $0.lexicographicallyPrecedes($1) }.reduce(Data(), +)) }
    static func octetString(_ data: Data) -> Data { tlv(0x04, data) }
    static func explicit(_ number: UInt8, _ content: Data) -> Data { tlv(0xA0 | number, content) }
    static let null = Data([0x05, 0x00])

    static func bmpString(_ string: String) -> Data {
        tlv(0x1E, Data(string.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }))
    }

    static func integer(_ value: Int) -> Data {
        var bytes: [UInt8] = []
        var rest = value
        repeat {
            bytes.insert(UInt8(rest & 0xFF), at: 0)
            rest >>= 8
        } while rest > 0
        if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
        return tlv(0x02, Data(bytes))
    }

    static func oid(_ dotted: String) -> Data {
        let arcs = dotted.split(separator: ".").compactMap { UInt64($0) }
        var bytes: [UInt8] = [UInt8(arcs[0] * 40 + arcs[1])]
        for arc in arcs.dropFirst(2) {
            var chunk: [UInt8] = [UInt8(arc & 0x7F)]
            var rest = arc >> 7
            while rest > 0 {
                chunk.insert(UInt8(rest & 0x7F) | 0x80, at: 0)
                rest >>= 7
            }
            bytes += chunk
        }
        return tlv(0x06, Data(bytes))
    }
}
