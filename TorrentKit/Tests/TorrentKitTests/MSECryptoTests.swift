//
//  MSECryptoTests.swift
//  TorrentKitTests
//
//  Crypto unit tests for MSE/PE (BEP-8): bignum modular exponentiation against
//  Python-generated reference vectors, RC4 known-answer vectors, the Diffie–
//  Hellman round-trip, and hostile-input totality of `modPow`.
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("MSE crypto")
struct MSECryptoTests {
    // MARK: - Helpers

    static func hex(_ bytes: [UInt8]) -> String {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func bytes(hex: String) -> [UInt8] {
        MSECrypto.hexToBytes(hex)
    }

    /// Big-endian-encode a bignum to 96 bytes as hex (the wire form).
    static func enc96(_ n: MSEBignum) -> String {
        hex(n.bigEndianBytes(count: 96))
    }

    // MARK: - Prime sanity

    @Test("MSE prime is the canonical 768-bit value")
    func primeSanity() {
        #expect(MSECrypto.primeHex.count == 192)  // 768 bits
        #expect(MSECrypto.prime.bitWidth == 768)
        // Fermat: g^(p-1) ≡ 1 (mod p) for prime p, base 2.
        let pMinus1 = MSEBignum(bigEndianBytes: {
            var b = MSECrypto.prime.bigEndianBytes(count: 96)
            // subtract 1
            var i = b.count - 1
            while i >= 0 { if b[i] == 0 { b[i] = 0xFF; i -= 1 } else { b[i] -= 1; break } }
            return b
        }())
        let one = MSECrypto.generator.modPow(exponent: pMinus1, modulus: MSECrypto.prime)
        #expect(Self.enc96(one).hasSuffix("0000000000000001"))
        #expect(one.bitWidth == 1)
    }

    // MARK: - modexp reference vectors (g^X mod P), from Python pow(2, X, P)

    @Test("modexp g^X mod P matches Python reference vectors", arguments: [
        // (X, expected 96-byte big-endian hex of 2^X mod P)
        (MSEBignum(1),
         "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000002"),
        (MSEBignum(255),
         "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000008000000000000000000000000000000000000000000000000000000000000000"),
        (MSEBignum(65537),
         "90bebd74b81b239d8cd10f49edd7e2644e6869fa9e17960705045171439fde1d1cde8700fd439210ccb2344b22b088facde58058d5061f125ac133b0b0a2d3d03d042eeb805beaca763afb81369faf9cacd9e985dd69277b74ea3d1baa6bea09"),
        (MSEBignum(bigEndianBytes: MSECrypto.hexToBytes("1234567890ABCDEF")),
         "f7d9d85840f38c2837bbf34673fd95c319e25bd3e484bc3e5d89b9a203508cdd4a5f2631b92292abef3b6a90cb2edbcb44c17f8838da9008aa639a036f5ebac82c7244948629eec6250e15f668f1c9d5b49a82be455f57c74d993ebe96bbe0f3"),
    ])
    func modexpReference(_ x: MSEBignum, _ expected: String) {
        let result = MSECrypto.generator.modPow(exponent: x, modulus: MSECrypto.prime)
        #expect(Self.enc96(result) == expected)
    }

    @Test("modexp with the 159-bit X vector matches Python")
    func modexpLargeX() {
        // X = (1<<159) | 7
        var xb = [UInt8](repeating: 0, count: 20)
        xb[0] = 0x80
        xb[19] = 0x07
        let x = MSEBignum(bigEndianBytes: xb)
        let result = MSECrypto.generator.modPow(exponent: x, modulus: MSECrypto.prime)
        #expect(Self.enc96(result) ==
            "767b110a074b97bbfb29cf914446061608c294e5f120a29a6642f1d178cfa01bd57633dd15fb07f7b3074d7aaab475acacac1e7085767fc9952255415d3aa7e91965884a77d5244f5d450406696d76e25667c3556e86be822e30c60bdd3a1116")
    }

    @Test("modexp edge cases never trap (X=0,1; Y=0,1,P-1)")
    func modexpEdges() {
        let p = MSECrypto.prime
        // X = 0 → 1.
        #expect(MSECrypto.generator.modPow(exponent: MSEBignum(0), modulus: p).bitWidth == 1)
        // X = 1 → base mod p.
        #expect(MSEBignum(2).modPow(exponent: MSEBignum(1), modulus: p) == MSEBignum(2))
        let x = MSECrypto.randomExponent(bits: 160)
        // Y = 0 → 0.
        #expect(MSEBignum(0).modPow(exponent: x, modulus: p).isZero)
        // Y = 1 → 1.
        #expect(MSEBignum(1).modPow(exponent: x, modulus: p) == MSEBignum(1))
        // Y = P-1 → does not trap; result < P.
        let pBytes = p.bigEndianBytes(count: 96)
        var pm1 = pBytes
        pm1[95] -= 1  // P ends in ...0563, so subtracting 1 needs no borrow
        let yb = MSEBignum(bigEndianBytes: pm1)
        let r = yb.modPow(exponent: x, modulus: p)
        #expect(MSEBignum.compare(r, p) < 0)
    }

    // MARK: - 96-byte encode/decode round-trips

    @Test("bignum big-endian decode/encode round-trips at 96 bytes")
    func encodeRoundTrip() {
        let sample = MSECrypto.hexToBytes(
            "deee5f8eead1acff72082e61fbbbbf8a62a86feee43678a4c571f858edea4f29" +
            "93ce2bc8a369f41baed69f3807d10cb5eef7e1822cf9d3fc6abe17b1de73768f" +
            "8f07a3b1c70060cd5f762a08623064ff47bc50fa95b990897fae84183be35579")
        let n = MSEBignum(bigEndianBytes: sample)
        #expect(n.bigEndianBytes(count: 96) == sample)
        // Leading-zero input is preserved on re-encode.
        var padded = [UInt8](repeating: 0, count: 96)
        padded[95] = 0x42
        let small = MSEBignum(bigEndianBytes: padded)
        #expect(small.bigEndianBytes(count: 96) == padded)
        #expect(small == MSEBignum(0x42))
    }

    // MARK: - RC4 known-answer vectors

    @Test("RC4 known-answer vectors", arguments: [
        ("Key", "Plaintext", "bbf316e8d940af0ad3"),
        ("Wiki", "pedia", "1021bf0420"),
        ("Secret", "Attack at dawn", "45a01f645fc35b383552544b9bf5"),
    ])
    func rc4KAT(_ key: String, _ plaintext: String, _ expectedHex: String) {
        let cipher = RC4(key: Array(key.utf8))
        let out = cipher.process(Array(plaintext.utf8))
        #expect(Self.hex(out) == expectedHex)
        // Symmetric: decrypting reproduces the plaintext.
        let dec = RC4(key: Array(key.utf8)).process(out)
        #expect(dec == Array(plaintext.utf8))
    }

    @Test("RC4 keystream-drop matches Python reference")
    func rc4Drop() {
        // key "Key", drop 1024, first 8 keystream bytes.
        let cipher = RC4(key: Array("Key".utf8), drop: 1024)
        #expect(Self.hex(cipher.keystream(8)) == "ca88075fe00acd8a")
    }

    // MARK: - Diffie–Hellman round-trip

    @Test("DH round-trip: two endpoints derive the same 96-byte S")
    func dhRoundTrip() {
        let a = MSECrypto.generateKeyPair()
        let b = MSECrypto.generateKeyPair()
        let skey = [UInt8](repeating: 0xAB, count: 20)
        let sa = MSECrypto.sharedSecret(peerPublicKey: b.publicKey, privateExponent: a.privateExponent)
        let sb = MSECrypto.sharedSecret(peerPublicKey: a.publicKey, privateExponent: b.privateExponent)
        #expect(sa == sb)
        #expect(sa.count == 96)
        // The derived directional keys agree on both sides.
        #expect(MSECrypto.keyA(secret: sa, skey: skey) == MSECrypto.keyA(secret: sb, skey: skey))
        #expect(MSECrypto.keyB(secret: sa, skey: skey) == MSECrypto.keyB(secret: sb, skey: skey))
    }

    @Test("DH with fixed exponents matches the Python reference S")
    func dhFixedVector() {
        // Xa = (1<<158) | 0xABCDEF ; Xb = (1<<157) | 0x123456
        func exp(setBit: Int, low: UInt32) -> MSEBignum {
            var bytes = [UInt8](repeating: 0, count: 20)
            let byteIndex = 19 - (setBit / 8)
            bytes[byteIndex] |= UInt8(1 << (setBit % 8))
            bytes[17] |= UInt8((low >> 16) & 0xFF)
            bytes[18] |= UInt8((low >> 8) & 0xFF)
            bytes[19] |= UInt8(low & 0xFF)
            return MSEBignum(bigEndianBytes: bytes)
        }
        let xa = exp(setBit: 158, low: 0xABCDEF)
        let xb = exp(setBit: 157, low: 0x123456)
        let ya = MSECrypto.keyPair(privateExponent: xa)
        let yb = MSECrypto.keyPair(privateExponent: xb)
        #expect(Self.hex(ya.publicKey) ==
            "deee5f8eead1acff72082e61fbbbbf8a62a86feee43678a4c571f858edea4f29" +
            "93ce2bc8a369f41baed69f3807d10cb5eef7e1822cf9d3fc6abe17b1de73768f" +
            "8f07a3b1c70060cd5f762a08623064ff47bc50fa95b990897fae84183be35579")
        let s = MSECrypto.sharedSecret(peerPublicKey: yb.publicKey, privateExponent: xa)
        #expect(Self.hex(s) ==
            "82ca0b5749b75cb3062e85157a6095fcf1b26f120374d1c4df9ae1e5c9f63dfd" +
            "9bc6f564eeaec08b2514295b6812d8979930d6cf8d42d4ff1e71ba04281ad4c8" +
            "067fd463d6e79418b44d602a116edf52298646d20791fa530481b38bf7729213")

        // Pin the libtorrent-compatible key/req derivations off this exact S
        // (SKEY = 0x5A*20). These match a Python MSE reference computed with the
        // zero-padded 96-byte S — the interop-critical form. A regression here
        // would mean we'd derive different keys than a real libtorrent peer.
        let skey = [UInt8](repeating: 0x5A, count: 20)
        #expect(Array(MSECrypto.keyA(secret: s, skey: skey).prefix(4)) == [187, 173, 50, 54])
        #expect(Array(MSECrypto.keyB(secret: s, skey: skey).prefix(4)) == [216, 137, 144, 151])
        #expect(Array(MSECrypto.req1(secret: s).prefix(4)) == [176, 33, 222, 102])
        // The keyB-encrypted VC (first 8 keyB keystream bytes after the 1024 discard).
        let vc = RC4(key: MSECrypto.keyB(secret: s, skey: skey), drop: MSECrypto.rc4Discard)
            .process(MSECrypto.verificationConstant)
        #expect(vc == [219, 35, 219, 171, 105, 114, 198, 198])
    }
}
