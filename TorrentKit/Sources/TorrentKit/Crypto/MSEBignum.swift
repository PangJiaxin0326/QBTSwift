//
//  MSEBignum.swift
//  TorrentKit — Crypto
//
//  A minimal fixed-purpose unsigned big-integer for the MSE/PE (BEP-8)
//  Diffie–Hellman key exchange. We need exactly one operation — modular
//  exponentiation `base^exp mod modulus` over the 768-bit MSE prime — plus the
//  ability to decode/encode a fixed 96-byte (768-bit) big-endian value.
//
//  This is deliberately self-contained (no `BigInt` dependency) and total: it
//  must never trap on attacker-controlled input. Every public entry point that
//  parses peer bytes (a 96-byte `Yb`) flows through `modPow`, which is defined
//  for *all* base values in `[0, modulus)` — including 0, 1, and modulus-1 — and
//  never force-unwraps, divides by zero, or indexes out of bounds.
//
//  Representation: little-endian array of `UInt32` limbs (least-significant
//  first), with no guaranteed normalization of trailing zero limbs except where
//  noted. All arithmetic is unsigned. Performance is irrelevant at 768 bits
//  (a handful of square-and-multiply rounds over 24 limbs), so the multiply and
//  reduction use the straightforward schoolbook / long-division algorithms whose
//  correctness is easy to audit.
//

/// A minimal unsigned big-integer used only for MSE Diffie–Hellman.
///
/// Limbs are 32-bit, stored least-significant-first. The type is a value type;
/// operations return fresh values and never mutate peer-supplied input in place.
struct MSEBignum: Equatable, Sendable {
    /// Little-endian 32-bit limbs (index 0 is least significant).
    private(set) var limbs: [UInt32]

    /// Zero.
    static let zero = MSEBignum(limbs: [])

    /// Creates a value from raw little-endian limbs, trimming leading (high) zeros.
    init(limbs: [UInt32]) {
        self.limbs = limbs
        normalize()
    }

    /// Creates a value from a single small word.
    init(_ value: UInt32) {
        self.limbs = value == 0 ? [] : [value]
    }

    /// Creates a value from a big-endian byte sequence (any length).
    ///
    /// This is the peer-input entry point for decoding a 96-byte `Yb`; it accepts
    /// any length and never traps. Leading zero bytes are fine.
    init(bigEndianBytes bytes: [UInt8]) {
        // Pack 4 bytes per limb, least-significant limb first.
        var out: [UInt32] = []
        out.reserveCapacity((bytes.count + 3) / 4)
        var i = bytes.count
        while i > 0 {
            let lo = i - 1
            let hi = max(0, i - 4)
            var limb: UInt32 = 0
            var shift: UInt32 = 0
            var j = lo
            while j >= hi {
                limb |= UInt32(bytes[j]) << shift
                shift += 8
                if j == 0 { break }
                j -= 1
            }
            out.append(limb)
            i = hi
        }
        self.limbs = out
        normalize()
    }

    /// Whether this value is zero.
    var isZero: Bool { limbs.isEmpty }

    /// The number of significant bits (0 for zero).
    var bitWidth: Int {
        guard let top = limbs.last else { return 0 }
        return (limbs.count - 1) * 32 + (32 - top.leadingZeroBitCount)
    }

    /// Drops high-order zero limbs so the representation is canonical.
    private mutating func normalize() {
        while let last = limbs.last, last == 0 { limbs.removeLast() }
    }

    /// Returns the value as a fixed-width big-endian byte array, zero-padded (or
    /// truncated from the most-significant end) to exactly `count` bytes.
    ///
    /// For MSE we always request `count == 96`: the canonical libtorrent encoding
    /// of `Ya`/`Yb`/`S` is the 768-bit big-endian representation, left-zero-padded
    /// to 96 bytes. (This is the classic interop pitfall — a trimmed/short `S`
    /// would derive different keys than the peer. We always pad.)
    func bigEndianBytes(count: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: count)
        // Fill from the least-significant end of `out` (rightmost byte) upward.
        var byteIndex = count - 1
        for limb in limbs {
            var l = limb
            for _ in 0..<4 {
                if byteIndex < 0 { break }
                out[byteIndex] = UInt8(l & 0xFF)
                l >>= 8
                byteIndex -= 1
            }
            if byteIndex < 0 { break }
        }
        return out
    }

    // MARK: - Comparison

    /// Unsigned compare: -1 if `self < other`, 0 if equal, 1 if greater.
    static func compare(_ a: MSEBignum, _ b: MSEBignum) -> Int {
        if a.limbs.count != b.limbs.count {
            return a.limbs.count < b.limbs.count ? -1 : 1
        }
        var i = a.limbs.count - 1
        while i >= 0 {
            if a.limbs[i] != b.limbs[i] {
                return a.limbs[i] < b.limbs[i] ? -1 : 1
            }
            i -= 1
        }
        return 0
    }

    // MARK: - Arithmetic primitives

    /// Unsigned subtraction `a - b`, requiring `a >= b` (the caller guarantees it).
    private static func subtract(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        var result = [UInt32](repeating: 0, count: a.count)
        var borrow: UInt64 = 0
        for i in 0..<a.count {
            let bi = i < b.count ? UInt64(b[i]) : 0
            let cur = UInt64(a[i]) &- bi &- borrow
            // If we underflowed, `cur` wrapped above 2^64-2^32; add back 2^32.
            if UInt64(a[i]) < bi &+ borrow {
                result[i] = UInt32((cur &+ (UInt64(1) << 32)) & 0xFFFF_FFFF)
                borrow = 1
            } else {
                result[i] = UInt32(cur & 0xFFFF_FFFF)
                borrow = 0
            }
        }
        return result
    }

    /// Schoolbook multiply `a * b`.
    private static func multiply(_ a: [UInt32], _ b: [UInt32]) -> [UInt32] {
        if a.isEmpty || b.isEmpty { return [] }
        var result = [UInt32](repeating: 0, count: a.count + b.count)
        for i in 0..<a.count {
            var carry: UInt64 = 0
            let ai = UInt64(a[i])
            for j in 0..<b.count {
                let idx = i + j
                let product = ai &* UInt64(b[j]) &+ UInt64(result[idx]) &+ carry
                result[idx] = UInt32(product & 0xFFFF_FFFF)
                carry = product >> 32
            }
            // Propagate the final carry into higher limbs.
            var k = i + b.count
            while carry != 0 {
                let sum = UInt64(result[k]) &+ carry
                result[k] = UInt32(sum & 0xFFFF_FFFF)
                carry = sum >> 32
                k += 1
            }
        }
        return result
    }

    /// Computes `value mod modulus` by long division (binary, bit-at-a-time).
    ///
    /// `modulus` must be non-zero (the MSE prime always is). Bit-at-a-time keeps
    /// the algorithm trivially auditable; at 768-bit operands the round count is
    /// tiny relative to the rest of the connection setup.
    private static func mod(_ value: [UInt32], _ modulus: MSEBignum) -> [UInt32] {
        let m = modulus.limbs
        precondition(!m.isEmpty, "modulus must be non-zero")
        // Remainder accumulator (little-endian limbs), kept < modulus.
        var remainder: [UInt32] = []
        // Iterate value bits from most- to least-significant.
        let totalBits = value.count * 32
        var bit = totalBits - 1
        while bit >= 0 {
            // remainder <<= 1
            shiftLeftOne(&remainder)
            // Bring in the current bit of `value`.
            let word = bit >> 5
            let off = UInt32(bit & 31)
            let bitValue = (value[word] >> off) & 1
            if bitValue == 1 {
                if remainder.isEmpty { remainder = [1] }
                else { remainder[0] |= 1 }
            }
            // If remainder >= modulus, subtract.
            if compareRaw(remainder, m) >= 0 {
                remainder = subtract(remainder, m)
                trimRaw(&remainder)
            }
            bit -= 1
        }
        trimRaw(&remainder)
        return remainder
    }

    /// In-place `<<= 1` on raw little-endian limbs.
    private static func shiftLeftOne(_ x: inout [UInt32]) {
        var carry: UInt32 = 0
        for i in 0..<x.count {
            let newCarry = x[i] >> 31
            x[i] = (x[i] << 1) | carry
            carry = newCarry
        }
        if carry != 0 { x.append(carry) }
    }

    /// Raw unsigned compare of (already-trimmed-ish) little-endian limbs.
    private static func compareRaw(_ a: [UInt32], _ b: [UInt32]) -> Int {
        // Compare by significant length first.
        let la = significantCount(a)
        let lb = significantCount(b)
        if la != lb { return la < lb ? -1 : 1 }
        var i = la - 1
        while i >= 0 {
            if a[i] != b[i] { return a[i] < b[i] ? -1 : 1 }
            i -= 1
        }
        return 0
    }

    private static func significantCount(_ x: [UInt32]) -> Int {
        var n = x.count
        while n > 0, x[n - 1] == 0 { n -= 1 }
        return n
    }

    private static func trimRaw(_ x: inout [UInt32]) {
        while let last = x.last, last == 0 { x.removeLast() }
    }

    // MARK: - Modular exponentiation

    /// Computes `self^exponent mod modulus` (square-and-multiply, left-to-right).
    ///
    /// Total for all inputs: a zero base yields zero (unless exponent is 0, which
    /// yields 1 mod modulus); base values ≥ modulus are reduced first. Never
    /// traps for any `self`/`exponent`/`modulus` with a non-zero `modulus`.
    func modPow(exponent: MSEBignum, modulus: MSEBignum) -> MSEBignum {
        precondition(!modulus.isZero, "modulus must be non-zero")
        // Result starts at 1 mod modulus.
        let oneModM = MSEBignum(limbs: Self.mod([1], modulus))
        if exponent.isZero { return oneModM }

        // Reduce the base into [0, modulus).
        let base = MSEBignum(limbs: Self.mod(self.limbs.isEmpty ? [0] : self.limbs, modulus))
        var result = oneModM

        // Scan exponent bits MSB→LSB.
        let bits = exponent.bitWidth
        var i = bits - 1
        while i >= 0 {
            // result = result^2 mod modulus
            result = MSEBignum(limbs: Self.mod(Self.multiply(result.limbs, result.limbs), modulus))
            // If this exponent bit is set: result = result * base mod modulus
            let word = i >> 5
            let off = UInt32(i & 31)
            if (exponent.limbs[word] >> off) & 1 == 1 {
                result = MSEBignum(limbs: Self.mod(Self.multiply(result.limbs, base.limbs), modulus))
            }
            i -= 1
        }
        return result
    }
}
