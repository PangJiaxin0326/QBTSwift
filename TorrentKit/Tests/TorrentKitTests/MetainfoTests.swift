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
