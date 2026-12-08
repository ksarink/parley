import Foundation
import Testing
@testable import MumbleCore

/// Ported from upstream Mumble's `src/tests/TestCrypt/TestCrypt.cpp`.
struct CryptStateOCB2Tests {
    static let rawKey: [UInt8] = Array(0...15)
    static let nonce: [UInt8] = [0xFF, 0xEE, 0xDD, 0xCC, 0xBB, 0xAA, 0x99, 0x88, 0x77, 0x66, 0x55, 0x44, 0x33, 0x22, 0x11, 0x00]
    static let secret = Array("abcdefghi\0".utf8)

    /// A sender with a random key and a forced encrypt nonce, and a receiver that matches it.
    private static func pair() throws -> (CryptStateOCB2, CryptStateOCB2) {
        func random() -> [UInt8] { (0..<16).map { _ in UInt8.random(in: 0...255) } }
        let key = random()
        let sendIV = [UInt8](repeating: 0x55, count: 16)
        let receiveIV = random()
        let sender = try #require(CryptStateOCB2(key: key, encryptIV: sendIV, decryptIV: receiveIV))
        let receiver = try #require(CryptStateOCB2(key: key, encryptIV: receiveIV, decryptIV: sendIV))
        return (sender, receiver)
    }

    @Test func testVectors() throws {
        // From draft-krovetz-ocb-00.txt.
        let state = try #require(CryptStateOCB2(key: Self.rawKey, encryptIV: Self.rawKey, decryptIV: Self.rawKey))

        let blank = state.ocbEncrypt([], nonce: Self.rawKey)
        #expect(blank.ok)
        #expect(blank.tag == [0xBF, 0x31, 0x08, 0x13, 0x07, 0x73, 0xAD, 0x5E, 0xC7, 0x0E, 0xC6, 0x9E, 0x78, 0x75, 0xA7, 0xB0])

        let long = state.ocbEncrypt(Array(0..<40), nonce: Self.rawKey)
        #expect(long.ok)
        #expect(long.tag == [0x9D, 0xB0, 0xCD, 0xF8, 0x80, 0xF7, 0x3E, 0x3E, 0x10, 0xD4, 0xEB, 0x32, 0x17, 0x76, 0x66, 0x88])
        #expect(long.encrypted == [
            0xF7, 0x5D, 0x6B, 0xC8, 0xB4, 0xDC, 0x8D, 0x66, 0xB8, 0x36, 0xA2, 0xB0, 0x8B, 0x32, 0xA6, 0x36, 0x9F, 0x1C, 0xD3, 0xC5,
            0x22, 0x8D, 0x79, 0xFD, 0x6C, 0x26, 0x7F, 0x5F, 0x6A, 0xA7, 0xB2, 0x31, 0xC7, 0xDF, 0xB9, 0xD5, 0x99, 0x51, 0xAE, 0x9C,
        ])
    }

    @Test func authenticatedRoundTripForAllLengths() throws {
        let state = try #require(CryptStateOCB2(key: Self.rawKey, encryptIV: Self.nonce, decryptIV: Self.nonce))
        for length in 0..<128 {
            let source = (0..<length).map { UInt8(truncatingIfNeeded: $0 + 1) }
            let encrypted = state.ocbEncrypt(source, nonce: Self.nonce)
            let decrypted = state.ocbDecrypt(encrypted.encrypted, nonce: Self.nonce)
            #expect(encrypted.ok && decrypted.ok, "length \(length)")
            #expect(encrypted.tag == decrypted.tag, "length \(length)")
            #expect(decrypted.plain == source, "length \(length)")
        }
    }

    /// Section 4.1 of https://eprint.iacr.org/2019/311.
    @Test func xexStarAttackIsPrevented() throws {
        let state = try #require(CryptStateOCB2(key: Self.rawKey, encryptIV: Self.nonce, decryptIV: Self.nonce))
        var source = [UInt8](repeating: 0, count: 32)
        source[15] = 16 * 8 // first block = len(second block)
        for index in 16..<32 { source[index] = 42 }

        let unmodified = state.ocbEncrypt(source, nonce: Self.nonce, modifyPlainOnXEXStarAttack: false)
        var forged = unmodified.encrypted
        forged[15] ^= 16 * 8
        let forgedTag = (0..<16).map { source[16 + $0] ^ unmodified.encrypted[16 + $0] }
        let attacked = state.ocbDecrypt(Array(forged[0..<16]), nonce: Self.nonce)

        #expect(attacked.tag == forgedTag, "the attack itself must work, or this test proves nothing")
        #expect(!unmodified.ok)
        #expect(!attacked.ok)

        // Normal encryption flips a bit instead of failing.
        let encrypted = state.ocbEncrypt(source, nonce: Self.nonce)
        let decrypted = state.ocbDecrypt(encrypted.encrypted, nonce: Self.nonce)
        #expect(encrypted.ok && decrypted.ok)
        #expect(encrypted.tag == decrypted.tag)
        #expect(decrypted.plain[0] == 1)
    }

    @Test func tamperedPacketsAreRejected() throws {
        var state = try #require(CryptStateOCB2(key: Self.rawKey, encryptIV: Self.nonce, decryptIV: Self.nonce))
        let message = Array("It was a funky funky town!\0".utf8)
        var encrypted = state.encrypt(message)
        for bit in 0..<message.count * 8 {
            encrypted[bit / 8] ^= 1 << (bit % 8)
            #expect(state.decrypt(encrypted) == nil, "bit \(bit)")
            encrypted[bit / 8] ^= 1 << (bit % 8)
        }
        #expect(state.decrypt(encrypted) == message)
    }

    @Test func ivRecovery() throws {
        var (sender, receiver) = try Self.pair()

        var packet = sender.encrypt(Self.secret)
        #expect(receiver.decrypt(packet) == Self.secret)
        #expect(receiver.decrypt(packet) == nil, "the same nonce must not be accepted twice")

        // Recover from lost packets.
        for _ in 0..<16 { packet = sender.encrypt(Self.secret) }
        #expect(receiver.decrypt(packet) != nil)

        // Wraparound.
        for _ in 0..<128 {
            receiver.stats.lost = 0
            for _ in 0..<15 { packet = sender.encrypt(Self.secret) }
            #expect(receiver.decrypt(packet) != nil)
            #expect(receiver.stats.lost == 14)
        }
        #expect(sender.encryptIV == receiver.decryptIV)

        // Too far: needs a resync.
        for _ in 0..<257 { packet = sender.encrypt(Self.secret) }
        #expect(receiver.decrypt(packet) == nil)

        let resynced = receiver.setDecryptIV(sender.encryptIV)
        #expect(resynced)
        packet = sender.encrypt(Self.secret)
        #expect(receiver.decrypt(packet) != nil)
    }

    @Test func outOfOrderAndReplay() throws {
        var (sender, receiver) = try Self.pair()

        // Out of order: up to 30 packets late, but not beyond.
        var packets = (0..<128).map { _ in sender.encrypt(Self.secret) }
        for index in 0..<30 { #expect(receiver.decrypt(packets[127 - index]) != nil, "late \(index)") }
        for index in 30..<128 { #expect(receiver.decrypt(packets[127 - index]) == nil, "too late \(index)") }
        for index in 0..<30 { #expect(receiver.decrypt(packets[127 - index]) == nil, "replay \(index)") }

        // Replays.
        packets = (0..<512).map { _ in sender.encrypt(Self.secret) }
        for packet in packets { #expect(receiver.decrypt(packet) != nil) }
        for packet in packets { #expect(receiver.decrypt(packet) == nil) }
    }

    @Test func rejectsBadKeys() {
        #expect(CryptStateOCB2(key: [1, 2, 3], encryptIV: Self.nonce, decryptIV: Self.nonce) == nil)
    }

    @Test func rejectsShortPacketsAndBadNonces() throws {
        var state = try #require(CryptStateOCB2(key: Self.rawKey, encryptIV: Self.nonce, decryptIV: Self.nonce))
        let short = state.decrypt([1, 2, 3])
        let badNonce = state.setDecryptIV([1])
        #expect(short == nil)
        #expect(!badNonce)
    }
}
