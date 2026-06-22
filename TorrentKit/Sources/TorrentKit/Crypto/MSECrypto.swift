//
//  MSECrypto.swift
//  TorrentKit — Crypto
//
//  The cryptographic primitives of MSE/PE (BEP-8): the Diffie–Hellman group
//  (the canonical 768-bit MSE prime + generator 2), keypair generation, shared-
//  secret derivation, and the SHA-1 key/req hashes the handshake mixes.
//
//  These are pure value computations with no I/O; the stateful handshake driver
//  (`MSEHandshake`) composes them with the transport. Keeping them here makes the
//  exact byte forms — especially the zero-padded 96-byte `S` (the classic interop
//  pitfall) — auditable in one place.
//

import Foundation

/// MSE/PE Diffie–Hellman + key-derivation primitives.
enum MSECrypto {
    // MARK: - Group parameters

    /// The canonical 768-bit MSE/PE Diffie–Hellman prime `P` (RFC-style MODP-768
    /// variant used by Vuze/libtorrent). Verified 192 hex chars = 768 bits.
    ///
    /// This is the *interop* prime taken from libtorrent's `pe_crypto.cpp`; it is
    /// NOT the 1024-bit MODP Group 2 prime (a common copy-paste confusion).
    static let primeHex =
        "FFFFFFFFFFFFFFFFC90FDAA22168C234C4C6628B80DC1CD129024E088A67CC74" +
        "020BBEA63B139B22514A08798E3404DDEF9519B3CD3A431B302B0A6DF25F1437" +
        "4FE1356D6D51C245E485B576625E7EC6F44C42E9A63A36210000000000090563"

    /// The prime `P` as a bignum.
    static let prime = MSEBignum(bigEndianBytes: hexToBytes(primeHex))

    /// The generator `G = 2`.
    static let generator = MSEBignum(2)

    /// The fixed byte length of `Ya`/`Yb`/`S` on the wire (768 bits, zero-padded).
    static let keyByteCount = 96

    /// `VC` — the verification constant: 8 zero bytes.
    static let verificationConstant = [UInt8](repeating: 0, count: 8)

    /// Crypto-provide / crypto-select flags.
    static let cryptoPlaintext: UInt32 = 0x01
    static let cryptoRC4: UInt32 = 0x02

    /// Bytes discarded from each RC4 keystream before use.
    static let rc4Discard = 1024

    // MARK: - Keypair

    /// A Diffie–Hellman keypair: the private exponent `Xa` and the 96-byte public
    /// value `Ya = G^Xa mod P`.
    struct KeyPair: Sendable {
        let privateExponent: MSEBignum
        /// The 96-byte big-endian public key.
        let publicKey: [UInt8]
    }

    /// Generates a fresh keypair with a 160-bit random private exponent.
    static func generateKeyPair() -> KeyPair {
        let xa = randomExponent(bits: 160)
        let ya = generator.modPow(exponent: xa, modulus: prime)
        return KeyPair(privateExponent: xa, publicKey: ya.bigEndianBytes(count: keyByteCount))
    }

    /// Generates a keypair from a caller-supplied exponent (used by tests for
    /// determinism / reference-vector checks).
    static func keyPair(privateExponent xa: MSEBignum) -> KeyPair {
        let ya = generator.modPow(exponent: xa, modulus: prime)
        return KeyPair(privateExponent: xa, publicKey: ya.bigEndianBytes(count: keyByteCount))
    }

    /// Derives the shared secret `S = peerPublic^Xa mod P` as a zero-padded
    /// 96-byte big-endian value.
    ///
    /// `peerPublicKey` is attacker-controlled; this is total for any byte input
    /// (the bignum decode + `modPow` never trap). We always return exactly 96
    /// bytes, zero-padded — matching libtorrent. A trimmed `S` would silently
    /// derive different keys than a real peer, so this padding is load-bearing.
    static func sharedSecret(peerPublicKey: [UInt8], privateExponent xa: MSEBignum) -> [UInt8] {
        let yb = MSEBignum(bigEndianBytes: peerPublicKey)
        let s = yb.modPow(exponent: xa, modulus: prime)
        return s.bigEndianBytes(count: keyByteCount)
    }

    // MARK: - Hashes

    /// `HASH(label, data...)` = SHA-1 over the concatenation of the ASCII label
    /// and the given byte chunks.
    static func hash(_ label: String, _ chunks: [UInt8]...) -> [UInt8] {
        var input = Array(label.utf8)
        for chunk in chunks { input.append(contentsOf: chunk) }
        return SHA1.digest(input)
    }

    /// The RC4 key for the initiator→responder direction: `HASH('keyA', S, SKEY)`.
    static func keyA(secret s: [UInt8], skey: [UInt8]) -> [UInt8] {
        hash("keyA", s, skey)
    }

    /// The RC4 key for the responder→initiator direction: `HASH('keyB', S, SKEY)`.
    static func keyB(secret s: [UInt8], skey: [UInt8]) -> [UInt8] {
        hash("keyB", s, skey)
    }

    /// `req1 = HASH('req1', S)` — the 20-byte stream synchronization hash.
    static func req1(secret s: [UInt8]) -> [UInt8] { hash("req1", s) }

    /// `req2 = HASH('req2', SKEY)` — keyed on the info-hash (the SKEY).
    static func req2(skey: [UInt8]) -> [UInt8] { hash("req2", skey) }

    /// `req3 = HASH('req3', S)` — XOR-masked with `req2` on the wire.
    static func req3(secret s: [UInt8]) -> [UInt8] { hash("req3", s) }

    /// `req2(SKEY) xor req3(S)` — the 20-byte obfuscated info-hash selector.
    static func req2XorReq3(skey: [UInt8], secret s: [UInt8]) -> [UInt8] {
        let a = req2(skey: skey)
        let b = req3(secret: s)
        return zip(a, b).map { $0 ^ $1 }
    }

    // MARK: - Random

    /// A random private exponent with the given bit length (top bit forced set so
    /// the exponent is always full-width, matching common MSE implementations).
    static func randomExponent(bits: Int) -> MSEBignum {
        precondition(bits > 0)
        let byteCount = (bits + 7) / 8
        var bytes = [UInt8](repeating: 0, count: byteCount)
        for index in 0..<byteCount { bytes[index] = UInt8.random(in: 0...255) }
        // Force the most-significant bit of the requested width so the exponent
        // has the intended size; clear any spare high bits beyond `bits`.
        let topBitInByte = (bits - 1) % 8
        let topMask: UInt8 = 1 << UInt8(topBitInByte)
        let keepMask: UInt8 = topMask | (topMask - 1)
        bytes[0] = (bytes[0] & keepMask) | topMask
        return MSEBignum(bigEndianBytes: bytes)
    }

    // MARK: - Hex

    /// Decodes a hex string into bytes (used only for the compiled-in prime).
    static func hexToBytes(_ hex: String) -> [UInt8] {
        let scalars = Array(hex.utf8)
        var out = [UInt8]()
        out.reserveCapacity(scalars.count / 2)
        var index = 0
        while index + 1 < scalars.count {
            let hi = nibble(scalars[index])
            let lo = nibble(scalars[index + 1])
            out.append((hi << 4) | lo)
            index += 2
        }
        return out
    }

    private static func nibble(_ ascii: UInt8) -> UInt8 {
        switch ascii {
        case 0x30...0x39: return ascii - 0x30
        case 0x41...0x46: return ascii - 0x41 + 10
        case 0x61...0x66: return ascii - 0x61 + 10
        default: return 0
        }
    }
}
