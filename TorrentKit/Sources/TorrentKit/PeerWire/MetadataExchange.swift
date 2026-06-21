//
//  MetadataExchange.swift
//  TorrentKit — PeerWire
//
//  BEP-9 ut_metadata reassembly. Requests the `info` dict in 16 KiB metadata
//  pieces, collects `data` responses, and—once every piece has arrived—
//  concatenates them, verifies SHA-1 == the expected info-hash, and builds a
//  `TorrentMetainfo`. Pure logic (no sockets); the connection drives it.
//

import Foundation

/// Reassembles a torrent's `info` dictionary from BEP-9 ut_metadata pieces.
final class MetadataExchange: @unchecked Sendable {
    // `@unchecked Sendable` is sound because every access is funneled through the
    // owning `PeerConnection` actor; the type is never shared across actors. It is
    // a reference type so the connection can mutate reassembly state in place.

    /// The size of one metadata piece (BEP-9), independent of torrent pieces.
    static let pieceSize = 16 * 1024

    /// The largest `info` dictionary we will ever fetch (BEP-9 `metadata_size`).
    ///
    /// A real `info` dict is at most a few MiB; 16 MiB is already generous. The
    /// bound is enforced at the *accept* boundary (BEP-10 handshake decode) so a
    /// hostile `metadata_size` can never drive an overflow or multi-GB allocation.
    static let maxMetadataSize = 16 * 1024 * 1024

    /// Whether `size` is a sane, fetchable metadata size (positive and bounded).
    static func isValidMetadataSize(_ size: Int) -> Bool {
        size > 0 && size <= maxMetadataSize
    }

    let infoHash: InfoHash
    private(set) var totalSize: Int
    private let pieceCount: Int
    private var pieces: [[UInt8]?]
    private var received = 0

    /// Creates an exchange expecting `metadataSize` bytes of `info` dict.
    ///
    /// `metadataSize` is clamped to `[0, maxMetadataSize]` defensively so the
    /// piece-count arithmetic can never overflow and the backing array can never
    /// be sized beyond a sane bound, even if a caller skips the accept-boundary
    /// check. An out-of-range size collapses to an empty (never-completing)
    /// exchange rather than trapping or allocating.
    init(infoHash: InfoHash, metadataSize: Int) {
        self.infoHash = infoHash
        let bounded = Self.isValidMetadataSize(metadataSize) ? metadataSize : 0
        self.totalSize = bounded
        self.pieceCount = bounded <= 0 ? 0 : (bounded + Self.pieceSize - 1) / Self.pieceSize
        self.pieces = Array(repeating: nil, count: pieceCount)
    }

    /// The number of metadata pieces to fetch.
    var numberOfPieces: Int { pieceCount }

    /// Whether the metadata size is known and non-zero.
    var hasKnownSize: Bool { totalSize > 0 && pieceCount > 0 }

    /// The indices of pieces not yet received, in order.
    var missingPieces: [Int] {
        (0..<pieceCount).filter { pieces[$0] == nil }
    }

    /// Whether every metadata piece has arrived.
    var isComplete: Bool { hasKnownSize && received == pieceCount }

    /// Records a received `data` chunk. Ignores out-of-range or duplicate pieces.
    ///
    /// - Returns: `true` if this completed an as-yet-missing piece.
    @discardableResult
    func receive(piece index: Int, chunk: [UInt8]) -> Bool {
        guard index >= 0, index < pieceCount, pieces[index] == nil else { return false }
        // Validate the chunk length: all but the last piece are exactly pieceSize.
        let expected = index == pieceCount - 1
            ? totalSize - (pieceCount - 1) * Self.pieceSize
            : Self.pieceSize
        guard chunk.count == expected else { return false }
        pieces[index] = chunk
        received += 1
        return true
    }

    /// Once complete, concatenates the pieces, checks SHA-1 against the expected
    /// info-hash, and builds the metainfo.
    ///
    /// - Throws: ``TorrentKitError/verificationFailed`` on a hash mismatch, or a
    ///   parse error from `TorrentMetainfo`.
    func assemble() throws(TorrentKitError) -> TorrentMetainfo {
        guard isComplete else { throw .verificationFailed }
        var infoBytes = [UInt8]()
        infoBytes.reserveCapacity(totalSize)
        for piece in pieces {
            guard let piece else { throw .verificationFailed }
            infoBytes.append(contentsOf: piece)
        }
        guard SHA1.digest(infoBytes) == infoHash.bytes else {
            throw .verificationFailed
        }
        return try TorrentMetainfo(infoDictionaryBytes: infoBytes, expectedInfoHash: infoHash)
    }

    // MARK: - Serving (seed side)

    /// Slices `rawInfoBytes` into the metadata piece at `index` for a `data` reply.
    ///
    /// - Returns: the chunk and total size, or `nil` if `index` is out of range.
    static func serveChunk(rawInfoBytes: [UInt8], pieceIndex index: Int) -> (chunk: [UInt8], totalSize: Int)? {
        let total = rawInfoBytes.count
        let count = (total + pieceSize - 1) / pieceSize
        guard index >= 0, index < count else { return nil }
        let start = index * pieceSize
        let end = min(start + pieceSize, total)
        return (Array(rawInfoBytes[start..<end]), total)
    }
}
