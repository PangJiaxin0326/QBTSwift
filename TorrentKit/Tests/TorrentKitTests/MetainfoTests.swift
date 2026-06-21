//
//  MetainfoTests.swift
//  TorrentKitTests
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("Metainfo")
struct MetainfoTests {
    @Test("parses single-file fixture")
    func singleFile() throws {
        let metainfo = try TorrentMetainfo(decoding: Fixtures.bytes(Fixtures.SingleFile.fileName))
        #expect(metainfo.name == Fixtures.SingleFile.name)
        #expect(metainfo.pieceLength == Fixtures.SingleFile.pieceLength)
        #expect(metainfo.pieceCount == Fixtures.SingleFile.pieceCount)
        #expect(metainfo.totalLength == Fixtures.SingleFile.totalLength)
        #expect(metainfo.isSingleFile)
        #expect(metainfo.files.count == 1)
        #expect(metainfo.files[0].path == [Fixtures.SingleFile.name])
        #expect(metainfo.files[0].offset == 0)
        #expect(metainfo.files[0].length == Fixtures.SingleFile.totalLength)
        #expect(metainfo.announce == "http://tracker.example.com:8080/announce")
        // The last piece is short: 50000 - 3*16384 = 848.
        #expect(metainfo.pieceSize(at: 0) == 16384)
        #expect(metainfo.pieceSize(at: 3) == 50000 - 3 * 16384)
    }

    @Test("parses multi-file fixture with correct offsets")
    func multiFile() throws {
        let metainfo = try TorrentMetainfo(decoding: Fixtures.bytes(Fixtures.Multi.fileName))
        #expect(metainfo.name == Fixtures.Multi.name)
        #expect(metainfo.pieceCount == Fixtures.Multi.pieceCount)
        #expect(metainfo.totalLength == Fixtures.Multi.totalLength)
        #expect(!metainfo.isSingleFile)
        #expect(metainfo.files.count == Fixtures.Multi.files.count)
        for (i, expected) in Fixtures.Multi.files.enumerated() {
            #expect(metainfo.files[i].path == expected.0)
            #expect(metainfo.files[i].length == expected.1)
            #expect(metainfo.files[i].offset == expected.2)
        }
    }

    @Test("announce-list is tiered")
    func announceList() throws {
        let metainfo = try TorrentMetainfo(decoding: Fixtures.bytes(Fixtures.SingleFile.fileName))
        #expect(metainfo.announceList.count == 2)
        #expect(metainfo.announceList[0] == ["http://tracker.example.com:8080/announce"])
        #expect(metainfo.announceList[1] == ["udp://tracker2.example.com:6969/announce"])
    }

    @Test("piece↔file mapping handles boundary-crossing pieces")
    func fileRanges() throws {
        let metainfo = try TorrentMetainfo(decoding: Fixtures.bytes(Fixtures.Multi.fileName))
        // Layout: c.bin [0,5000), b.bin [5000,35000), a.bin [35000,55000).
        // Piece 0 = [0, 16384): spans c.bin (0..5000) then b.bin (0..11384).
        let p0 = metainfo.fileRanges(forPiece: 0)
        #expect(p0.count == 2)
        #expect(p0[0].file == 0)
        #expect(p0[0].range == 0..<5000)
        #expect(p0[1].file == 1)
        #expect(p0[1].range == 0..<11384)
        // Piece 2 = [32768, 49152): spans b.bin (27768..30000) then a.bin (0..14152).
        let p2 = metainfo.fileRanges(forPiece: 2)
        #expect(p2.count == 2)
        #expect(p2[0].file == 1)
        #expect(p2[0].range == 27768..<30000)
        #expect(p2[1].file == 2)
        #expect(p2[1].range == 0..<14152)
    }

    @Test("rejects pieces length not a multiple of 20")
    func rejectsBadPieces() {
        // name=a, piece length=16384, length=3, pieces of 19 bytes.
        let pieces19 = String(repeating: "x", count: 19)
        let info = "d6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces19:\(pieces19)e"
        let torrent = "d4:info\(info)e"
        #expect(throws: TorrentKitError.self) {
            _ = try TorrentMetainfo(decoding: Array(torrent.utf8))
        }
    }

    @Test("rejects missing required keys")
    func rejectsMissingKeys() {
        // Missing `pieces`.
        let info = "d6:lengthi3e4:name1:a12:piece lengthi16384ee"
        let torrent = "d4:info\(info)e"
        #expect(throws: TorrentKitError.self) {
            _ = try TorrentMetainfo(decoding: Array(torrent.utf8))
        }
    }

    @Test("rejects piece count inconsistent with total length")
    func rejectsInconsistentPieceCount() {
        // length=50000 with 16384 piece length needs 4 pieces; supply only 1.
        let oneHash = String(repeating: "y", count: 20)
        let info = "d6:lengthi50000e4:name1:a12:piece lengthi16384e6:pieces20:\(oneHash)e"
        let torrent = "d4:info\(info)e"
        #expect(throws: TorrentKitError.self) {
            _ = try TorrentMetainfo(decoding: Array(torrent.utf8))
        }
    }

    @Test("rejects path components that escape the save directory")
    func rejectsPathTraversal() {
        let twentyHashes = String(repeating: "z", count: 20)
        // Multi-file with a ".." path component.
        let info = "d5:filesld6:lengthi3e4:pathl2:..3:badeee4:name1:m12:piece lengthi16384e6:pieces20:\(twentyHashes)e"
        let torrent = "d4:info\(info)e"
        #expect(throws: TorrentKitError.self) {
            _ = try TorrentMetainfo(decoding: Array(torrent.utf8))
        }
    }

    // MARK: - B/N-7 (round 2): hostile integer arithmetic must throw, not trap

    /// A 20-byte piece-hash string for embedding in raw bencode.
    private static let oneHash = String(repeating: "y", count: 20)

    @Test("multi-file lengths summing past Int64 throw instead of trapping (offset += length)")
    func multiFileLengthSumOverflowThrows() throws {
        // Two files each `length = Int64.max`; `offset += length` overflows Int64.
        // Pre-fix this trapped (SIGTRAP) inside `MetainfoParser`. Drive the parser
        // directly so the crash would manifest here.
        let maxInt = String(Int64.max)
        // files = [ {length: Int64.max, path: ["a"]}, {length: Int64.max, path: ["b"]} ]
        let fileA = "d6:lengthi\(maxInt)e4:pathl1:aee"
        let fileB = "d6:lengthi\(maxInt)e4:pathl1:bee"
        let info = "d5:filesl\(fileA)\(fileB)e4:name1:m12:piece lengthi16384e6:pieces20:\(Self.oneHash)e"
        #expect(throws: TorrentKitError.self) {
            _ = try MetainfoParser.parse(
                infoBytes: Array(info.utf8),
                announce: nil, announceList: [], creationDate: nil,
                comment: nil, createdBy: nil, expectedInfoHash: nil
            )
        }
    }

    @Test("single-file Int64.max length + Int64.max piece length throw instead of trapping")
    func singleFileMaxLengthMaxPieceLengthThrows() throws {
        // Both `length` and `piece length` are Int64.max. Pre-fix, the piece-count
        // cross-validation `(totalLength + pieceLength - 1)` overflowed → trap.
        // Now: piece length is bounded (>1 GiB rejected) so this throws early.
        let maxInt = String(Int64.max)
        let info = "d6:lengthi\(maxInt)e4:name1:a12:piece lengthi\(maxInt)e6:pieces20:\(Self.oneHash)e"
        #expect(throws: TorrentKitError.self) {
            _ = try MetainfoParser.parse(
                infoBytes: Array(info.utf8),
                announce: nil, announceList: [], creationDate: nil,
                comment: nil, createdBy: nil, expectedInfoHash: nil
            )
        }
    }

    @Test("single-file Int64.max length with a sane piece length throws on inconsistent count, not trap")
    func singleFileMaxLengthSanePieceLengthThrows() throws {
        // `length = Int64.max`, valid 16 KiB piece length. The ceiling-division for
        // the expected piece count must NOT overflow (modulo form), and the supplied
        // single hash won't match the (astronomical) expected count → throw cleanly.
        let maxInt = String(Int64.max)
        let info = "d6:lengthi\(maxInt)e4:name1:a12:piece lengthi16384e6:pieces20:\(Self.oneHash)e"
        #expect(throws: TorrentKitError.self) {
            _ = try MetainfoParser.parse(
                infoBytes: Array(info.utf8),
                announce: nil, announceList: [], creationDate: nil,
                comment: nil, createdBy: nil, expectedInfoHash: nil
            )
        }
    }

    @Test("negative file length and negative piece length are rejected")
    func negativeLengthsRejected() throws {
        // Negative single-file length.
        let negLen = "d6:lengthi-1e4:name1:a12:piece lengthi16384e6:pieces20:\(Self.oneHash)e"
        #expect(throws: TorrentKitError.self) {
            _ = try MetainfoParser.parse(
                infoBytes: Array(negLen.utf8),
                announce: nil, announceList: [], creationDate: nil,
                comment: nil, createdBy: nil, expectedInfoHash: nil
            )
        }
        // Negative piece length.
        let negPiece = "d6:lengthi3e4:name1:a12:piece lengthi-16384e6:pieces20:\(Self.oneHash)e"
        #expect(throws: TorrentKitError.self) {
            _ = try MetainfoParser.parse(
                infoBytes: Array(negPiece.utf8),
                announce: nil, announceList: [], creationDate: nil,
                comment: nil, createdBy: nil, expectedInfoHash: nil
            )
        }
        // Zero piece length (division-by-zero guard).
        let zeroPiece = "d6:lengthi3e4:name1:a12:piece lengthi0e6:pieces20:\(Self.oneHash)e"
        #expect(throws: TorrentKitError.self) {
            _ = try MetainfoParser.parse(
                infoBytes: Array(zeroPiece.utf8),
                announce: nil, announceList: [], creationDate: nil,
                comment: nil, createdBy: nil, expectedInfoHash: nil
            )
        }
        // Negative multi-file entry length.
        let negEntry = "d5:filesld6:lengthi-5e4:pathl1:aeee4:name1:m12:piece lengthi16384e6:pieces20:\(Self.oneHash)e"
        #expect(throws: TorrentKitError.self) {
            _ = try MetainfoParser.parse(
                infoBytes: Array(negEntry.utf8),
                announce: nil, announceList: [], creationDate: nil,
                comment: nil, createdBy: nil, expectedInfoHash: nil
            )
        }
    }

    @Test("an oversized-but-finite piece length above the sane bound is rejected")
    func oversizedPieceLengthRejected() throws {
        // 2 GiB piece length (> 1 GiB bound). Throws even though it fits Int64.
        let info = "d6:lengthi3e4:name1:a12:piece lengthi2147483648e6:pieces20:\(Self.oneHash)e"
        #expect(throws: TorrentKitError.self) {
            _ = try MetainfoParser.parse(
                infoBytes: Array(info.utf8),
                announce: nil, announceList: [], creationDate: nil,
                comment: nil, createdBy: nil, expectedInfoHash: nil
            )
        }
    }

    @Test("round-trips through info-dictionary-bytes path")
    func infoBytesPath() throws {
        let full = try TorrentMetainfo(decoding: Fixtures.bytes(Fixtures.SingleFile.fileName))
        let rebuilt = try TorrentMetainfo(
            infoDictionaryBytes: full.rawInfoBytes,
            expectedInfoHash: full.infoHash
        )
        #expect(rebuilt.infoHash == full.infoHash)
        #expect(rebuilt.name == full.name)
        #expect(rebuilt.pieceCount == full.pieceCount)
    }

    @Test("info-dictionary path rejects a wrong expected hash")
    func infoBytesWrongHash() throws {
        let full = try TorrentMetainfo(decoding: Fixtures.bytes(Fixtures.SingleFile.fileName))
        let wrong = InfoHash(bytes: [UInt8](repeating: 0, count: 20))!
        #expect(throws: TorrentKitError.verificationFailed) {
            _ = try TorrentMetainfo(infoDictionaryBytes: full.rawInfoBytes, expectedInfoHash: wrong)
        }
    }
}
