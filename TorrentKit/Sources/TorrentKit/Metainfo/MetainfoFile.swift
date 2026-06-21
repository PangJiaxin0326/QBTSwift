//
//  MetainfoFile.swift
//  TorrentKit — Metainfo
//

/// A 20-byte SHA-1 piece hash from a torrent's `pieces` table.
public struct PieceHash: Sendable, Hashable {
    /// The 20 raw bytes.
    public let bytes: [UInt8]

    /// The fixed length, in bytes, of a piece hash.
    public static let byteCount = 20

    /// Creates a piece hash from exactly 20 bytes; `nil` otherwise.
    public init?(bytes: [UInt8]) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    /// Creates a piece hash from any 20-byte sequence.
    public init?(bytes: some Sequence<UInt8>) {
        let collected = Array(bytes)
        guard collected.count == Self.byteCount else { return nil }
        self.bytes = collected
    }
}

/// A single file within a torrent's content, with its absolute byte offset into
/// the concatenated torrent byte-stream (precomputed for piece↔file mapping).
public struct MetainfoFile: Sendable, Hashable {
    /// The file's path components, torrent-relative (the leading torrent name
    /// directory is *not* included for multi-file torrents).
    public let path: [String]
    /// The file's length in bytes.
    public let length: Int64
    /// The file's absolute start offset within the torrent's logical byte stream.
    public let offset: Int64

    public init(path: [String], length: Int64, offset: Int64) {
        self.path = path
        self.length = length
        self.offset = offset
    }
}
