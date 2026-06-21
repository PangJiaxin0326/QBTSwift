//
//  DHTNodeID.swift
//  TorrentKit — DHT
//
//  The 160-bit Kademlia node identifier and the XOR distance metric the mainline
//  DHT (BEP-5) routes on. A node id, an info-hash, and a routing target all live
//  in the same 160-bit keyspace, so this type is the common currency of every
//  `find_node`/`get_peers` lookup.
//

/// A 160-bit Kademlia identifier (node id / routing target).
///
/// Distance between two ids is their bitwise XOR, interpreted as a 160-bit
/// big-endian unsigned integer (BEP-5). The "closest" node to a target is the one
/// whose id XORed with the target is numerically smallest. Comparisons here are
/// big-endian over the 20 raw bytes, which is exactly that ordering.
struct DHTNodeID: Hashable, Sendable, Comparable, CustomStringConvertible {
    /// The fixed length of a node id in bytes.
    static let byteCount = 20
    /// The number of bits in the keyspace.
    static let bitCount = 160

    /// The 20 raw bytes, most-significant byte first.
    let bytes: [UInt8]

    /// Wraps exactly 20 bytes; returns `nil` for any other length.
    init?(bytes: [UInt8]) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    /// Wraps 20 bytes without validation (callers guarantee the length).
    init(unchecked bytes: [UInt8]) {
        self.bytes = bytes
    }

    /// The node id derived from a torrent's info-hash (same keyspace).
    init(infoHash: InfoHash) {
        self.bytes = infoHash.bytes
    }

    /// A cryptographically-uniform random id, used for our own identity and for
    /// `find_node` targets that probe a region of the keyspace.
    static func random() -> DHTNodeID {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        for i in 0..<byteCount {
            bytes[i] = UInt8.random(in: .min ... .max)
        }
        return DHTNodeID(unchecked: bytes)
    }

    // MARK: - Distance

    /// The XOR distance to `other`, as a 160-bit big-endian value.
    func distance(to other: DHTNodeID) -> DHTDistance {
        var out = [UInt8](repeating: 0, count: Self.byteCount)
        for i in 0..<Self.byteCount {
            out[i] = bytes[i] ^ other.bytes[i]
        }
        return DHTDistance(bytes: out)
    }

    /// The index of the highest set bit of the XOR distance to `other`, i.e. the
    /// most-significant bit at which the two ids differ.
    ///
    /// Returns `bitCount - 1 - leadingZeroBits` so that identical ids map to `-1`
    /// and the largest distance maps to `bitCount - 1`. This is the natural bucket
    /// index in a 160-bucket Kademlia table: a node sharing more leading bits with
    /// us has a smaller index.
    func bucketIndex(comparedTo other: DHTNodeID) -> Int {
        for i in 0..<Self.byteCount {
            let diff = bytes[i] ^ other.bytes[i]
            if diff != 0 {
                let leadingZerosInByte = diff.leadingZeroBitCount  // 0...7 for a nonzero byte
                let bitFromTop = i * 8 + leadingZerosInByte
                return (Self.bitCount - 1) - bitFromTop
            }
        }
        return -1  // identical ids
    }

    // MARK: - Comparable

    /// Big-endian unsigned comparison over the 20 bytes (matches numeric ordering).
    static func < (lhs: DHTNodeID, rhs: DHTNodeID) -> Bool {
        for i in 0..<byteCount {
            if lhs.bytes[i] != rhs.bytes[i] { return lhs.bytes[i] < rhs.bytes[i] }
        }
        return false
    }

    var description: String {
        var out = String()
        out.reserveCapacity(Self.byteCount * 2)
        let digits: [Character] = Array("0123456789abcdef")
        for byte in bytes {
            out.append(digits[Int(byte >> 4)])
            out.append(digits[Int(byte & 0x0F)])
        }
        return out
    }
}

/// A 160-bit XOR distance, ordered numerically (big-endian). Used as the sort key
/// when picking the closest nodes to a target.
struct DHTDistance: Comparable, Hashable, Sendable {
    let bytes: [UInt8]

    static func < (lhs: DHTDistance, rhs: DHTDistance) -> Bool {
        for i in 0..<DHTNodeID.byteCount {
            if lhs.bytes[i] != rhs.bytes[i] { return lhs.bytes[i] < rhs.bytes[i] }
        }
        return false
    }
}
