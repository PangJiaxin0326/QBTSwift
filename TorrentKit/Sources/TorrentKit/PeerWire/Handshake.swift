//
//  Handshake.swift
//  TorrentKit — PeerWire
//
//  The 68-byte BEP-3 peer handshake: pstrlen, pstr, reserved, info_hash, peer_id.
//  The BEP-10 extension bit is set in `reserved[5] |= 0x10`.
//

/// The fixed-length BEP-3 peer handshake.
///
/// Wire layout (68 bytes total):
/// ```
/// 1   byte   pstrlen = 19
/// 19  bytes  pstr    = "BitTorrent protocol"
/// 8   bytes  reserved (reserved[5] |= 0x10 advertises BEP-10 extensions)
/// 20  bytes  info_hash
/// 20  bytes  peer_id
/// ```
struct Handshake: Sendable, Equatable {
    /// The BEP-3 protocol identifier string.
    static let protocolString = "BitTorrent protocol"
    /// The protocol-string bytes (`"BitTorrent protocol"`).
    static let protocolBytes = Array(protocolString.utf8)
    /// The total handshake length in bytes.
    static let byteCount = 1 + 19 + 8 + 20 + 20  // 68
    /// The reserved-byte index whose `0x10` bit advertises BEP-10 extensions.
    static let extensionByteIndex = 5
    /// The reserved-bit mask advertising BEP-10 extensions.
    static let extensionBitMask: UInt8 = 0x10

    /// The eight reserved bytes (extension bits live here).
    let reserved: [UInt8]
    /// The 20-byte info-hash.
    let infoHash: InfoHash
    /// The 20-byte peer id.
    let peerID: PeerID

    /// Creates a handshake, defaulting the reserved bytes to advertise BEP-10.
    init(infoHash: InfoHash, peerID: PeerID, reserved: [UInt8]? = nil) {
        if let reserved, reserved.count == 8 {
            self.reserved = reserved
        } else {
            var bytes = [UInt8](repeating: 0, count: 8)
            bytes[Self.extensionByteIndex] |= Self.extensionBitMask
            self.reserved = bytes
        }
        self.infoHash = infoHash
        self.peerID = peerID
    }

    /// Whether the remote advertised BEP-10 extension support.
    var supportsExtensions: Bool {
        reserved.count > Self.extensionByteIndex
            && reserved[Self.extensionByteIndex] & Self.extensionBitMask != 0
    }

    /// Whether the remote advertised DHT support (reserved[7] & 0x01).
    var supportsDHT: Bool {
        reserved.count == 8 && reserved[7] & 0x01 != 0
    }

    /// The 68 wire bytes.
    func encode() -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(Self.byteCount)
        out.append(UInt8(Self.protocolBytes.count))  // 19
        out.append(contentsOf: Self.protocolBytes)
        out.append(contentsOf: reserved)
        out.append(contentsOf: infoHash.bytes)
        out.append(contentsOf: peerID.bytes)
        return out
    }

    /// Decodes a 68-byte handshake, validating the protocol string and lengths.
    ///
    /// - Throws: ``PeerWireError`` on a wrong length, bad `pstrlen`, or a protocol
    ///   string that is not `"BitTorrent protocol"`.
    static func decode(_ bytes: [UInt8]) throws(PeerWireError) -> Handshake {
        guard bytes.count == byteCount else { throw .malformedHandshake("length \(bytes.count)") }
        let pstrlen = Int(bytes[0])
        guard pstrlen == protocolBytes.count else { throw .malformedHandshake("pstrlen \(pstrlen)") }
        let pstr = Array(bytes[1..<(1 + pstrlen)])
        guard pstr == protocolBytes else { throw .malformedHandshake("protocol string") }
        var cursor = 1 + pstrlen
        let reserved = Array(bytes[cursor..<(cursor + 8)])
        cursor += 8
        let infoHashBytes = Array(bytes[cursor..<(cursor + 20)])
        cursor += 20
        let peerIDBytes = Array(bytes[cursor..<(cursor + 20)])
        guard let infoHash = InfoHash(bytes: infoHashBytes) else {
            throw .malformedHandshake("info-hash")
        }
        guard let peerID = PeerID(bytes: peerIDBytes) else {
            throw .malformedHandshake("peer-id")
        }
        return Handshake(infoHash: infoHash, peerID: peerID, reserved: reserved)
    }
}
