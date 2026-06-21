//
//  TorrentMetainfo.swift
//  TorrentKit — Metainfo
//
//  A typed, validated `.torrent` model plus the v1 info-hash computed from the
//  *raw* `info` bytes. Knows single-file vs multi-file layout, piece length, the
//  concatenated 20-byte piece-hash table, trackers, name, and the private flag.
//

import Foundation

/// A parsed, validated `.torrent` (or `info` dict reconstructed via ut_metadata).
public struct TorrentMetainfo: Sendable, Hashable {
    /// The v1 info-hash (SHA-1 over the raw `info` bytes).
    public let infoHash: InfoHash
    /// The torrent name (single-file: the file name; multi-file: the directory).
    public let name: String
    /// The piece length in bytes (every piece but possibly the last is this size).
    public let pieceLength: Int
    /// The ordered table of 20-byte piece hashes.
    public let pieces: [PieceHash]
    /// The total content length in bytes (sum of all files).
    public let totalLength: Int64
    /// The files, in torrent order, with precomputed offsets.
    public let files: [MetainfoFile]
    /// The primary announce URL, if present.
    public let announce: String?
    /// The tiered announce list (BEP-12), if present.
    public let announceList: [[String]]
    /// The creation timestamp, if present.
    public let creationDate: Date?
    /// The free-text comment, if present.
    public let comment: String?
    /// The creating client string, if present.
    public let createdBy: String?
    /// Whether the torrent is marked private (no DHT/PeX).
    public let isPrivate: Bool
    /// The exact raw bytes of the `info` dictionary (for resume, seeding, and
    /// re-serving metadata via ut_metadata).
    public let rawInfoBytes: [UInt8]
    /// Whether the torrent uses the single-file layout (`info.length`) rather than
    /// the multi-file layout (`info.files`).
    public let isSingleFile: Bool

    init(
        infoHash: InfoHash,
        name: String,
        pieceLength: Int,
        pieces: [PieceHash],
        totalLength: Int64,
        files: [MetainfoFile],
        announce: String?,
        announceList: [[String]],
        creationDate: Date?,
        comment: String?,
        createdBy: String?,
        isPrivate: Bool,
        rawInfoBytes: [UInt8],
        isSingleFile: Bool
    ) {
        self.infoHash = infoHash
        self.name = name
        self.pieceLength = pieceLength
        self.pieces = pieces
        self.totalLength = totalLength
        self.files = files
        self.announce = announce
        self.announceList = announceList
        self.creationDate = creationDate
        self.comment = comment
        self.createdBy = createdBy
        self.isPrivate = isPrivate
        self.rawInfoBytes = rawInfoBytes
        self.isSingleFile = isSingleFile
    }

    /// Parses and validates a complete `.torrent` blob.
    public init(decoding bytes: [UInt8]) throws(TorrentKitError) {
        self = try MetainfoParser.parse(torrentBytes: bytes)
    }

    /// Builds from just the raw `info` dictionary bytes (the ut_metadata path),
    /// verifying the SHA-1 matches `expectedInfoHash` when provided.
    public init(infoDictionaryBytes: [UInt8], expectedInfoHash: InfoHash? = nil) throws(TorrentKitError) {
        self = try MetainfoParser.parse(
            infoBytes: infoDictionaryBytes,
            announce: nil,
            announceList: [],
            creationDate: nil,
            comment: nil,
            createdBy: nil,
            expectedInfoHash: expectedInfoHash
        )
    }

    // MARK: - Geometry

    /// The number of pieces.
    public var pieceCount: Int { pieces.count }

    /// The size of the piece at `index` (the last piece may be short).
    public func pieceSize(at index: Int) -> Int {
        precondition(index >= 0 && index < pieces.count, "piece index out of range")
        let start = Int64(index) * Int64(pieceLength)
        let remaining = totalLength - start
        return Int(Swift.min(Int64(pieceLength), remaining))
    }

    /// The file slices a given piece spans, as `(fileIndex, byteRangeWithinFile)`.
    ///
    /// Each returned range is in *file-local* coordinates. A piece that crosses
    /// file boundaries yields multiple slices in file order.
    public func fileRanges(forPiece index: Int) -> [(file: Int, range: Range<Int64>)] {
        precondition(index >= 0 && index < pieces.count, "piece index out of range")
        let pieceStart = Int64(index) * Int64(pieceLength)
        let pieceEnd = pieceStart + Int64(pieceSize(at: index))
        var result: [(file: Int, range: Range<Int64>)] = []
        for (i, file) in files.enumerated() {
            let fileStart = file.offset
            let fileEnd = file.offset + file.length
            // Intersect [pieceStart, pieceEnd) with [fileStart, fileEnd).
            let lo = Swift.max(pieceStart, fileStart)
            let hi = Swift.min(pieceEnd, fileEnd)
            if lo < hi {
                result.append((file: i, range: (lo - fileStart)..<(hi - fileStart)))
            } else if fileStart >= pieceEnd {
                break
            }
        }
        return result
    }
}
