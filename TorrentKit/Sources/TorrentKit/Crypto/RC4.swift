//
//  RC4.swift
//  TorrentKit — Crypto
//
//  The stream cipher used by MSE/PE (BEP-8) once RC4 (`0x02`) is negotiated.
//  RC4 is used here purely because the BitTorrent MSE spec mandates it for the
//  obfuscation layer; it is *not* a security primitive we chose and provides only
//  the "hard to fingerprint / hard to throttle" property the spec targets.
//
//  The cipher is stateful and per-direction: the same `RC4` instance must be fed
//  the exact in-order byte stream it encrypts/decrypts (encryption and decryption
//  are the same operation — XOR with the keystream). MSE additionally requires
//  discarding the first 1024 keystream bytes after key setup; `init` does that.
//

/// A stateful RC4 keystream cipher (KSA + PRGA).
///
/// XOR-symmetric: `process` both encrypts and decrypts. One instance encodes one
/// direction of the stream and must see every byte of that direction in order.
final class RC4 {
    private var s: [UInt8]
    private var i: UInt8 = 0
    private var j: UInt8 = 0

    /// Initializes the cipher with `key`, optionally discarding `drop` leading
    /// keystream bytes (MSE uses `drop == 1024`).
    init(key: [UInt8], drop: Int = 0) {
        // Key Scheduling Algorithm (KSA).
        var state = [UInt8](repeating: 0, count: 256)
        for index in 0..<256 { state[index] = UInt8(index) }
        if !key.isEmpty {
            var jj = 0
            for index in 0..<256 {
                jj = (jj + Int(state[index]) + Int(key[index % key.count])) & 0xFF
                state.swapAt(index, jj)
            }
        }
        self.s = state
        if drop > 0 { discard(drop) }
    }

    /// Advances the keystream by `count` bytes without producing output.
    func discard(_ count: Int) {
        guard count > 0 else { return }
        for _ in 0..<count {
            i = i &+ 1
            j = j &+ s[Int(i)]
            s.swapAt(Int(i), Int(j))
        }
    }

    /// XORs `data` with the next `data.count` keystream bytes, returning the
    /// transformed bytes and advancing the cipher state.
    func process(_ data: [UInt8]) -> [UInt8] {
        guard !data.isEmpty else { return [] }
        var out = [UInt8](repeating: 0, count: data.count)
        var li = i
        var lj = j
        for index in 0..<data.count {
            li = li &+ 1
            lj = lj &+ s[Int(li)]
            s.swapAt(Int(li), Int(lj))
            let k = s[Int(s[Int(li)] &+ s[Int(lj)])]
            out[index] = data[index] ^ k
        }
        i = li
        j = lj
        return out
    }

    /// Produces `count` raw keystream bytes (equivalent to XOR-ing zeros). Used to
    /// precompute the expected encrypted VC the initiator searches the wire for.
    func keystream(_ count: Int) -> [UInt8] {
        process([UInt8](repeating: 0, count: count))
    }
}
