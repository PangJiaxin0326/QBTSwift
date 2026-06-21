//
//  BlockRequest.swift
//  TorrentKit — Core
//

/// The canonical block coordinate `(piece, offset, length)`.
///
/// Blocks are the unit of peer transfer (typically 16 KiB). Reused by PeerWire,
/// PiecePicker, and Storage.
public struct BlockRequest: Sendable, Hashable {
    /// The piece index this block belongs to.
    public let piece: Int
    /// The byte offset of the block within its piece.
    public let offset: Int
    /// The block length in bytes.
    public let length: Int

    public init(piece: Int, offset: Int, length: Int) {
        self.piece = piece
        self.offset = offset
        self.length = length
    }

    /// The standard block length used for requests and seeding: 16 KiB.
    public static let standardBlockLength = 16 * 1024
}
