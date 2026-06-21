//
//  MetainfoParser.swift
//  TorrentKit — Metainfo
//
//  Parses and validates `.torrent` / `info` bencode into `TorrentMetainfo`,
//  computing the v1 info-hash from the *raw* `info` bytes (via span capture).
//

import Foundation

enum MetainfoParser {
    /// Upper bound on `piece length`, mirroring libtorrent's sanity limit. A piece
    /// length above this is rejected outright (it can only come from a corrupt or
    /// hostile `.torrent`) and also keeps the piece-count cross-validation arithmetic
    /// far from `Int64` overflow.
    static let maxPieceLength: Int64 = 1 << 30 // 1 GiB

    /// Parses a full `.torrent` blob.
    static func parse(torrentBytes bytes: [UInt8]) throws(TorrentKitError) -> TorrentMetainfo {
        let decoded: (value: BencodeValue, infoRange: Range<Int>?)
        do {
            decoded = try Bencode.decodeWithSpans(bytes)
        } catch {
            throw TorrentKitError.bencode(error)
        }

        guard case .dictionary = decoded.value else {
            throw TorrentKitError.invalidMetainfo("top-level value is not a dictionary")
        }
        guard let infoRange = decoded.infoRange else {
            throw TorrentKitError.invalidMetainfo("missing `info` dictionary")
        }
        let rawInfo = Array(bytes[infoRange])

        // Extract top-level metadata fields.
        let root = decoded.value
        let announce = root["announce"]?.stringValue
        let announceList = parseAnnounceList(root["announce-list"])
        let creationDate = root["creation date"]?.integerValue.map {
            Date(timeIntervalSince1970: TimeInterval($0))
        }
        let comment = root["comment"]?.stringValue
        let createdBy = root["created by"]?.stringValue

        return try parse(
            infoBytes: rawInfo,
            announce: announce,
            announceList: announceList,
            creationDate: creationDate,
            comment: comment,
            createdBy: createdBy,
            expectedInfoHash: nil
        )
    }

    /// Parses an `info` dictionary (raw bytes) into the model, attaching the given
    /// top-level fields and verifying the info-hash if `expectedInfoHash` is set.
    static func parse(
        infoBytes: [UInt8],
        announce: String?,
        announceList: [[String]],
        creationDate: Date?,
        comment: String?,
        createdBy: String?,
        expectedInfoHash: InfoHash?
    ) throws(TorrentKitError) -> TorrentMetainfo {
        let infoValue: BencodeValue
        do {
            infoValue = try Bencode.decode(infoBytes)
        } catch {
            throw TorrentKitError.bencode(error)
        }
        guard case .dictionary = infoValue else {
            throw TorrentKitError.invalidMetainfo("`info` is not a dictionary")
        }

        let infoHash = SHA1.hash(infoBytes)
        if let expected = expectedInfoHash, expected != infoHash {
            throw TorrentKitError.verificationFailed
        }

        // name
        guard let nameBytes = infoValue["name"]?.bytesValue else {
            throw TorrentKitError.invalidMetainfo("missing `name`")
        }
        let name = String(decoding: nameBytes, as: UTF8.self)
        guard !name.isEmpty else {
            throw TorrentKitError.invalidMetainfo("empty `name`")
        }
        // Reject a name that would escape the save directory.
        guard isSafePathComponent(name) else {
            throw TorrentKitError.invalidMetainfo("unsafe `name`: \(name)")
        }

        // piece length. Bound it to a sane maximum (libtorrent-style) so the later
        // total-length / piece-count arithmetic cannot overflow `Int64`.
        guard let pieceLengthValue = infoValue["piece length"]?.integerValue,
              pieceLengthValue > 0, pieceLengthValue <= maxPieceLength else {
            throw TorrentKitError.invalidMetainfo("invalid `piece length`")
        }
        let pieceLength = Int(pieceLengthValue)

        // pieces (concatenated 20-byte hashes)
        guard let piecesBytes = infoValue["pieces"]?.bytesValue else {
            throw TorrentKitError.invalidMetainfo("missing `pieces`")
        }
        guard piecesBytes.count % PieceHash.byteCount == 0 else {
            throw TorrentKitError.invalidMetainfo("`pieces` length \(piecesBytes.count) is not a multiple of 20")
        }
        var pieces: [PieceHash] = []
        pieces.reserveCapacity(piecesBytes.count / PieceHash.byteCount)
        var cursor = 0
        while cursor < piecesBytes.count {
            let slice = Array(piecesBytes[cursor..<(cursor + PieceHash.byteCount)])
            // Force-unwrap safe: slice is exactly 20 bytes.
            pieces.append(PieceHash(bytes: slice)!)
            cursor += PieceHash.byteCount
        }

        // private flag
        let isPrivate = (infoValue["private"]?.integerValue ?? 0) == 1

        // files / length
        let files: [MetainfoFile]
        let totalLength: Int64
        let isSingleFile: Bool
        if let length = infoValue["length"]?.integerValue {
            // Single-file mode.
            guard infoValue["files"] == nil else {
                throw TorrentKitError.invalidMetainfo("both `length` and `files` present")
            }
            guard length >= 0 else {
                throw TorrentKitError.invalidMetainfo("negative file length")
            }
            files = [MetainfoFile(path: [name], length: length, offset: 0)]
            totalLength = length
            isSingleFile = true
        } else if let fileList = infoValue["files"]?.listValue {
            // Multi-file mode.
            guard !fileList.isEmpty else {
                throw TorrentKitError.invalidMetainfo("empty `files` list")
            }
            var parsed: [MetainfoFile] = []
            parsed.reserveCapacity(fileList.count)
            var offset: Int64 = 0
            for entry in fileList {
                guard let length = entry["length"]?.integerValue, length >= 0 else {
                    throw TorrentKitError.invalidMetainfo("file entry missing valid `length`")
                }
                guard let pathList = entry["path"]?.listValue, !pathList.isEmpty else {
                    throw TorrentKitError.invalidMetainfo("file entry missing `path`")
                }
                var components: [String] = []
                components.reserveCapacity(pathList.count)
                for component in pathList {
                    guard let compBytes = component.bytesValue else {
                        throw TorrentKitError.invalidMetainfo("non-string path component")
                    }
                    let comp = String(decoding: compBytes, as: UTF8.self)
                    guard isSafePathComponent(comp) else {
                        throw TorrentKitError.invalidMetainfo("unsafe path component: \(comp)")
                    }
                    components.append(comp)
                }
                parsed.append(MetainfoFile(path: components, length: length, offset: offset))
                // Guard the running total against `Int64` overflow: attacker-controlled
                // file lengths (e.g. two files each `Int64.max`) must throw, not trap.
                let (nextOffset, overflow) = offset.addingReportingOverflow(length)
                guard !overflow else {
                    throw TorrentKitError.invalidMetainfo("total file length overflows Int64")
                }
                offset = nextOffset
            }
            files = parsed
            totalLength = offset
            isSingleFile = false
        } else {
            throw TorrentKitError.invalidMetainfo("missing both `length` and `files`")
        }

        // Cross-validate the piece table against the total length. Compute the
        // expected piece count with the modulo form (`q + (r > 0 ? 1 : 0)`) so the
        // ceiling-division never overflows `Int64` even when `totalLength` is near
        // `Int64.max` (a hostile multi-file blob can reach that without tripping the
        // per-step accumulation guard above).
        let pieceLength64 = Int64(pieceLength)
        let expectedPieces64 = totalLength == 0
            ? 0
            : totalLength / pieceLength64 + (totalLength % pieceLength64 == 0 ? 0 : 1)
        guard expectedPieces64 <= Int64(Int.max) else {
            throw TorrentKitError.invalidMetainfo("piece count overflows Int")
        }
        let expectedPieces = Int(expectedPieces64)
        guard pieces.count == expectedPieces else {
            throw TorrentKitError.invalidMetainfo(
                "piece count \(pieces.count) does not match total length \(totalLength) at piece length \(pieceLength) (expected \(expectedPieces))"
            )
        }

        return TorrentMetainfo(
            infoHash: infoHash,
            name: name,
            pieceLength: pieceLength,
            pieces: pieces,
            totalLength: totalLength,
            files: files,
            announce: announce,
            announceList: announceList,
            creationDate: creationDate,
            comment: comment,
            createdBy: createdBy,
            isPrivate: isPrivate,
            rawInfoBytes: infoBytes,
            isSingleFile: isSingleFile
        )
    }

    // MARK: - Helpers

    private static func parseAnnounceList(_ value: BencodeValue?) -> [[String]] {
        guard let tiers = value?.listValue else { return [] }
        var result: [[String]] = []
        for tier in tiers {
            guard let urls = tier.listValue else { continue }
            let strings = urls.compactMap(\.stringValue)
            if !strings.isEmpty {
                result.append(strings)
            }
        }
        return result
    }

    /// Rejects path components that could escape the save directory.
    private static func isSafePathComponent(_ component: String) -> Bool {
        if component.isEmpty || component == "." || component == ".." {
            return false
        }
        if component.contains("/") || component.contains("\u{0}") {
            return false
        }
        // Reject absolute-looking components.
        if component.hasPrefix("/") {
            return false
        }
        return true
    }
}
