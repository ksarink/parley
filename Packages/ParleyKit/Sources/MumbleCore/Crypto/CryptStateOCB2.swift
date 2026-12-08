// Ported from Mumble's CryptStateOCB2.cpp.
// Copyright The Mumble Developers. BSD 3-Clause License; see Protos/LICENSE.

import CommonCrypto
import Foundation

/// UDP packet counters of one direction, as exchanged in TCP pings.
public struct PacketStats: Sendable, Equatable {
    /// Packets that decrypted fine.
    public var good: UInt32 = 0
    /// Packets that arrived out of order (but within the replay window).
    public var late: UInt32 = 0
    /// Packets that never arrived (gaps in the sequence).
    public var lost: UInt32 = 0
    /// Times the decrypt nonce was resynchronised through the control channel.
    public var resync: UInt32 = 0

    public init() {}
}

/// Mumble's UDP voice encryption: OCB2-AES128 with a 4-byte header per packet.
///
/// Wire format: `[nonce byte 0, tag bytes 0–2, ciphertext…]`. Each side increments its
/// encrypt nonce per packet (little-endian over all 16 bytes); the receiver rebuilds the full
/// nonce from the first byte, accepting packets up to 30 late and rejecting replays.
///
/// Includes upstream's mitigations for the OCB2 XEX* attack (eprint 2019/311, section 9).
/// Not thread-safe: guard it with a lock.
struct CryptStateOCB2 {
    static let blockSize = 16
    /// Bytes added to every packet.
    static let overhead = 4

    private let cipher: AESBlockCipher
    private(set) var rawKey: [UInt8]
    private(set) var encryptIV: [UInt8]
    private(set) var decryptIV: [UInt8]
    /// For each value of the nonce's first byte: the second byte last seen (replay check).
    private var decryptHistory = [UInt8](repeating: 0, count: 256)

    /// Our receive statistics.
    var stats = PacketStats()

    /// `nil` unless the key is 16 bytes and both nonces are 16 bytes.
    init?(key: some Collection<UInt8>, encryptIV: some Collection<UInt8>, decryptIV: some Collection<UInt8>) {
        guard key.count == Self.blockSize, encryptIV.count == Self.blockSize, decryptIV.count == Self.blockSize,
              let cipher = AESBlockCipher(key: Array(key)) else { return nil }
        self.cipher = cipher
        rawKey = Array(key)
        self.encryptIV = Array(encryptIV)
        self.decryptIV = Array(decryptIV)
    }

    /// Sets the nonce of the next packet we receive (resync from the server).
    mutating func setDecryptIV(_ nonce: some Collection<UInt8>) -> Bool {
        guard nonce.count == Self.blockSize else { return false }
        decryptIV = Array(nonce)
        return true
    }

    mutating func setEncryptIV(_ nonce: some Collection<UInt8>) -> Bool {
        guard nonce.count == Self.blockSize else { return false }
        encryptIV = Array(nonce)
        return true
    }

    // MARK: - Packets

    /// Encrypts one packet; the result is 4 bytes longer.
    mutating func encrypt(_ plain: [UInt8]) -> [UInt8] {
        for index in 0..<Self.blockSize {
            encryptIV[index] &+= 1
            if encryptIV[index] != 0 { break }
        }
        let (encrypted, tag, _) = ocbEncrypt(plain, nonce: encryptIV)
        return [encryptIV[0], tag[0], tag[1], tag[2]] + encrypted
    }

    /// Decrypts one packet, or returns `nil` if it is forged, corrupt, a replay or too far
    /// out of sequence. Updates `stats`.
    mutating func decrypt(_ packet: [UInt8]) -> [UInt8]? {
        guard packet.count >= Self.overhead else { return nil }
        let savedIV = decryptIV
        guard let sequence = advanceDecryptIV(to: packet[0]) else {
            decryptIV = savedIV
            return nil
        }

        let (plain, tag, ok) = ocbDecrypt(Array(packet[Self.overhead...]), nonce: decryptIV)
        guard ok, tag[0] == packet[1], tag[1] == packet[2], tag[2] == packet[3] else {
            decryptIV = savedIV
            return nil
        }
        decryptHistory[Int(decryptIV[0])] = decryptIV[1]
        if sequence.isLate { decryptIV = savedIV }

        stats.good &+= 1
        // Like upstream: a late packet was counted as lost before; never wrap below zero.
        if sequence.isLate {
            stats.late &+= 1
            if stats.lost > 1 { stats.lost -= 1 }
        } else {
            stats.lost &+= UInt32(sequence.lost)
        }
        return plain
    }

    /// Rebuilds the full nonce of a packet from its first byte. Returns `nil` for a replay or
    /// a packet too far out of sequence. A late packet's nonce must be undone after use.
    private mutating func advanceDecryptIV(to ivByte: UInt8) -> (isLate: Bool, lost: Int)? {
        let current = decryptIV[0]
        if current &+ 1 == ivByte {
            // In order, as expected.
            decryptIV[0] = ivByte
            if ivByte < current { incrementIV(from: 1) } // wrapped around
            return (false, 0)
        }

        // Out of order, or a repeat.
        var diff = Int(ivByte) - Int(current)
        if diff > 128 {
            diff -= 256
        } else if diff < -128 {
            diff += 256
        }

        let result: (isLate: Bool, lost: Int)
        if diff > -30, diff < 0 {
            // Late packet; if its byte is higher, it is from before the last wraparound.
            result = (true, 0)
            if ivByte > current { decrementIV(from: 1) }
        } else if diff > 0 {
            // Lost a few packets (possibly across a wraparound).
            result = (false, diff - 1)
            if ivByte < current { incrementIV(from: 1) }
        } else {
            return nil
        }
        decryptIV[0] = ivByte

        guard decryptHistory[Int(decryptIV[0])] != decryptIV[1] else { return nil } // replay
        return result
    }

    private mutating func incrementIV(from start: Int) {
        for index in start..<Self.blockSize {
            decryptIV[index] &+= 1
            if decryptIV[index] != 0 { break }
        }
    }

    private mutating func decrementIV(from start: Int) {
        for index in start..<Self.blockSize {
            let borrows = decryptIV[index] == 0
            decryptIV[index] &-= 1
            if !borrows { break }
        }
    }

    // MARK: - OCB2

    /// OCB2 encryption. `ok` is false only when a block that enables the XEX* attack was found
    /// and `modifyPlainOnXEXStarAttack` is off (tests only); normally such a block gets one bit
    /// flipped instead, which is inaudible.
    func ocbEncrypt(
        _ plain: [UInt8], nonce: [UInt8], modifyPlainOnXEXStarAttack: Bool = true
    ) -> (encrypted: [UInt8], tag: [UInt8], ok: Bool) {
        var ok = true
        var encrypted = [UInt8](repeating: 0, count: plain.count)
        var delta = cipher.encrypt(Block(nonce))
        var checksum = Block.zero
        var offset = 0
        var remaining = plain.count

        while remaining > Self.blockSize {
            // The second to last block must not be all zero except its last byte.
            var flipABit = false
            if remaining - Self.blockSize <= Self.blockSize {
                let isCritical = plain[offset..<offset + Self.blockSize - 1].allSatisfy { $0 == 0 }
                if isCritical {
                    if modifyPlainOnXEXStarAttack {
                        flipABit = true
                    } else {
                        ok = false
                    }
                }
            }
            delta.double()
            let plainBlock = Block(plain[offset..<offset + Self.blockSize])
            var tmp = delta ^ plainBlock
            if flipABit { tmp.flipFirstBit() }
            tmp = cipher.encrypt(tmp)
            (delta ^ tmp).store(into: &encrypted, at: offset)
            checksum = checksum ^ plainBlock
            if flipABit { checksum.flipFirstBit() }
            remaining -= Self.blockSize
            offset += Self.blockSize
        }

        delta.double()
        let pad = cipher.encrypt(Block(high: 0, low: UInt64(remaining * 8)) ^ delta)
        // Last (partial) block, filled up with the pad's bytes.
        var lastBytes = pad.bytes
        lastBytes.replaceSubrange(0..<remaining, with: plain[offset..<offset + remaining])
        let last = Block(lastBytes)
        checksum = checksum ^ last
        let lastEncrypted = (pad ^ last).bytes
        encrypted.replaceSubrange(offset..<offset + remaining, with: lastEncrypted[0..<remaining])

        delta.triple()
        let tag = cipher.encrypt(delta ^ checksum)
        return (encrypted, tag.bytes, ok)
    }

    /// OCB2 decryption. `ok` is false when the packet looks like an XEX* attack.
    func ocbDecrypt(_ encrypted: [UInt8], nonce: [UInt8]) -> (plain: [UInt8], tag: [UInt8], ok: Bool) {
        var ok = true
        var plain = [UInt8](repeating: 0, count: encrypted.count)
        var delta = cipher.encrypt(Block(nonce))
        var checksum = Block.zero
        var offset = 0
        var remaining = encrypted.count

        while remaining > Self.blockSize {
            delta.double()
            let tmp = cipher.decrypt(delta ^ Block(encrypted[offset..<offset + Self.blockSize]))
            let plainBlock = delta ^ tmp
            plainBlock.store(into: &plain, at: offset)
            checksum = checksum ^ plainBlock
            remaining -= Self.blockSize
            offset += Self.blockSize
        }

        delta.double()
        let pad = cipher.encrypt(Block(high: 0, low: UInt64(remaining * 8)) ^ delta)
        var lastBytes = [UInt8](repeating: 0, count: Self.blockSize)
        lastBytes.replaceSubrange(0..<remaining, with: encrypted[offset..<offset + remaining])
        let last = Block(lastBytes) ^ pad
        checksum = checksum ^ last
        let lastPlain = last.bytes
        plain.replaceSubrange(offset..<offset + remaining, with: lastPlain[0..<remaining])

        // In an attack the decrypted last block equals `delta ^ len(128)`; only the last byte
        // depends on the length, so compare all others.
        if lastPlain[0..<Self.blockSize - 1] == delta.bytes[0..<Self.blockSize - 1] {
            ok = false
        }

        delta.triple()
        let tag = cipher.encrypt(delta ^ checksum)
        return (plain, tag.bytes, ok)
    }
}

/// A 128-bit block as two big-endian halves, for OCB's GF(2^128) doubling.
struct Block: Equatable {
    var high: UInt64
    var low: UInt64

    static let zero = Block(high: 0, low: 0)

    init(high: UInt64, low: UInt64) {
        self.high = high
        self.low = low
    }

    /// From exactly 16 bytes.
    init(_ bytes: some Collection<UInt8>) {
        var high: UInt64 = 0
        var low: UInt64 = 0
        for (index, byte) in bytes.enumerated() {
            if index < 8 {
                high = high << 8 | UInt64(byte)
            } else {
                low = low << 8 | UInt64(byte)
            }
        }
        self.init(high: high, low: low)
    }

    var bytes: [UInt8] {
        var out = [UInt8](repeating: 0, count: 16)
        store(into: &out, at: 0)
        return out
    }

    func store(into array: inout [UInt8], at offset: Int) {
        for index in 0..<8 {
            array[offset + index] = UInt8(truncatingIfNeeded: high >> (56 - 8 * index))
            array[offset + 8 + index] = UInt8(truncatingIfNeeded: low >> (56 - 8 * index))
        }
    }

    static func ^ (lhs: Block, rhs: Block) -> Block {
        Block(high: lhs.high ^ rhs.high, low: lhs.low ^ rhs.low)
    }

    /// Multiplication by x in GF(2^128) (upstream `S2`).
    mutating func double() {
        let carry = high >> 63
        high = high << 1 | low >> 63
        low = low << 1 ^ carry * 0x87
    }

    /// Multiplication by x + 1 (upstream `S3`).
    mutating func triple() {
        var doubled = self
        doubled.double()
        self = self ^ doubled
    }

    /// Flips the lowest bit of the first byte.
    mutating func flipFirstBit() {
        high ^= 1 << 56
    }
}

/// Single-block AES-128 (ECB, no padding) through CommonCrypto.
private final class AESBlockCipher {
    private let encryptor: CCCryptorRef
    private let decryptor: CCCryptorRef

    init?(key: [UInt8]) {
        var encryptor: CCCryptorRef?
        var decryptor: CCCryptorRef?
        let options = CCOptions(kCCOptionECBMode)
        let algorithm = CCAlgorithm(kCCAlgorithmAES)
        guard CCCryptorCreate(CCOperation(kCCEncrypt), algorithm, options, key, key.count, nil, &encryptor) == kCCSuccess,
              CCCryptorCreate(CCOperation(kCCDecrypt), algorithm, options, key, key.count, nil, &decryptor) == kCCSuccess,
              let encryptor, let decryptor else { return nil }
        self.encryptor = encryptor
        self.decryptor = decryptor
    }

    deinit {
        CCCryptorRelease(encryptor)
        CCCryptorRelease(decryptor)
    }

    func encrypt(_ block: Block) -> Block { run(encryptor, block) }
    func decrypt(_ block: Block) -> Block { run(decryptor, block) }

    private func run(_ cryptor: CCCryptorRef, _ block: Block) -> Block {
        var input = (block.high.bigEndian, block.low.bigEndian)
        var output: (UInt64, UInt64) = (0, 0)
        var moved = 0
        withUnsafeBytes(of: &input) { inputBytes in
            withUnsafeMutableBytes(of: &output) { outputBytes in
                _ = CCCryptorUpdate(cryptor, inputBytes.baseAddress, 16, outputBytes.baseAddress, 16, &moved)
            }
        }
        return Block(high: UInt64(bigEndian: output.0), low: UInt64(bigEndian: output.1))
    }
}
