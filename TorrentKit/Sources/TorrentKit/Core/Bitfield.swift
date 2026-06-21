//
//  Bitfield.swift
//  TorrentKit — Core
//
//  A fixed-length bit set over a torrent's pieces, with BEP-3 wire encoding
//  (MSB-first, spare high bits of the final byte zero).
//

/// A fixed-length set of bits, one per piece.
///
/// The wire form (BEP-3 `bitfield` message) packs bits most-significant-first:
/// piece 0 is the high bit of byte 0. Any spare bits in the final byte (when the
/// piece count is not a multiple of 8) must be zero.
public struct Bitfield: Sendable, Equatable, Hashable {
    /// The number of pieces (bits) this field represents.
    public let count: Int
    private var storage: [UInt8]

    /// The number of bytes in the wire representation.
    public var byteCount: Int { storage.count }

    /// Creates an all-zero bitfield for `count` pieces.
    public init(count: Int) {
        precondition(count >= 0, "bitfield count must be non-negative")
        self.count = count
        self.storage = [UInt8](repeating: 0, count: (count + 7) / 8)
    }

    /// Decodes a bitfield from its BEP-3 wire bytes.
    ///
    /// - Parameters:
    ///   - bytes: The packed bits, MSB-first.
    ///   - count: The expected number of pieces.
    /// - Throws: `BencodeError.invalidLength` if `bytes` is the wrong size, or if
    ///   any spare high bit in the final byte is set (BEP-3 requires them zero).
    public init(bytes: [UInt8], count: Int) throws(BencodeError) {
        precondition(count >= 0, "bitfield count must be non-negative")
        let expected = (count + 7) / 8
        guard bytes.count == expected else { throw .invalidLength }
        // Validate spare bits in the last byte are zero.
        let spare = expected * 8 - count
        if spare > 0, let last = bytes.last {
            let mask: UInt8 = spare == 8 ? 0xFF : ((1 << UInt8(spare)) - 1)
            if last & mask != 0 { throw .invalidLength }
        }
        self.count = count
        self.storage = bytes
    }

    /// Reads or sets the bit for `piece`.
    public subscript(piece: Int) -> Bool {
        get {
            precondition(piece >= 0 && piece < count, "piece index out of range")
            return storage[piece >> 3] & mask(for: piece) != 0
        }
        set {
            precondition(piece >= 0 && piece < count, "piece index out of range")
            if newValue {
                storage[piece >> 3] |= mask(for: piece)
            } else {
                storage[piece >> 3] &= ~mask(for: piece)
            }
        }
    }

    /// Sets the bit for `piece` to `value`.
    public mutating func setBit(_ piece: Int, _ value: Bool = true) {
        self[piece] = value
    }

    /// The number of set bits.
    public var setBitCount: Int {
        storage.reduce(0) { $0 + $1.nonzeroBitCount }
    }

    /// Whether every piece bit is set.
    public var isComplete: Bool {
        guard count > 0 else { return true }
        return setBitCount == count
    }

    /// The BEP-3 wire bytes (MSB-first, spare high bits zero).
    public var bytes: [UInt8] { storage }

    private func mask(for piece: Int) -> UInt8 {
        // Piece 0 → high bit (0x80) of its byte.
        1 << UInt8(7 - (piece & 7))
    }
}
