//
//  StorageTests.swift
//  TorrentKitTests
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("Storage / PieceStore")
struct StorageTests {
    /// Deterministic byte generator (documented LCG, matches the fixture script).
    static func deterministic(_ n: Int, seed: UInt32) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: n)
        var x = seed
        for i in 0..<n {
            x = 1103515245 &* x &+ 12345
            out[i] = UInt8((x >> 16) & 0xFF)
        }
        return out
    }

    /// Builds a multi-file torrent in a temp source tree, returns its metainfo and
    /// the per-file source bytes (in torrent order).
    static func makeMultiFileSource() async throws -> (metainfo: TorrentMetainfo, source: URL, content: [Data]) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-storage-\(UUID().uuidString)")
        let contentDir = root.appendingPathComponent("payload")
        let sub = contentDir.appendingPathComponent("sub")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        // Three files; sizes chosen so pieces (16 KiB) cross file boundaries.
        let a = Data(deterministic(20000, seed: 1))
        let b = Data(deterministic(30000, seed: 2))
        let c = Data(deterministic(5000, seed: 3))
        try a.write(to: contentDir.appendingPathComponent("a.bin"))
        try b.write(to: sub.appendingPathComponent("b.bin"))
        try c.write(to: sub.appendingPathComponent("c.bin"))

        let creator = TorrentCreator(contentURL: contentDir, pieceLength: 16 * 1024)
        let created = try await creator.create()
        // Map content to torrent file order.
        let bytesByName: [String: Data] = [
            "a.bin": a, "b.bin": b, "c.bin": c,
        ]
        let ordered = created.metainfo.files.map { bytesByName[$0.path.last!]! }
        return (created.metainfo, root, ordered)
    }

    @Test("write all pieces, verify each, recheck reproduces the bitfield")
    func writeVerifyRecheck() async throws {
        let (metainfo, sourceRoot, content) = try await Self.makeMultiFileSource()
        defer { try? FileManager.default.removeItem(at: sourceRoot) }

        let downloadDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: downloadDir) }

        let store = try PieceStore(metainfo: metainfo, saveDirectory: downloadDir)
        try await store.prepare()

        // Concatenate the source in torrent order, then write block-by-block.
        var stream = Data()
        for data in content { stream.append(data) }
        let block = BlockRequest.standardBlockLength
        for piece in 0..<metainfo.pieceCount {
            let pieceSize = metainfo.pieceSize(at: piece)
            var offset = 0
            while offset < pieceSize {
                let len = min(block, pieceSize - offset)
                let global = piece * metainfo.pieceLength + offset
                let bytes = Array(stream[global..<(global + len)])
                try await store.writeBlock(piece: piece, offset: offset, bytes: bytes)
                offset += len
            }
        }

        // Every piece verifies.
        for piece in 0..<metainfo.pieceCount {
            #expect(try await store.verifyPiece(piece))
        }

        // recheckAll reports a fully-complete bitfield.
        let bitfield = try await store.recheckAll()
        #expect(bitfield.isComplete)
        #expect(bitfield.setBitCount == metainfo.pieceCount)

        // overall progress and per-file progress are complete.
        #expect(await store.overallProgress() == 1.0)
        let fileProgress = await store.fileProgress()
        #expect(fileProgress.count == metainfo.files.count)
        for (i, file) in metainfo.files.enumerated() {
            #expect(fileProgress[i] == file.length)
        }

        // Read back a block that spans a file boundary and compare to source.
        let probe = try await store.readBlock(piece: 0, offset: 0, length: 8192)
        #expect(probe == Array(stream[0..<8192]))
    }

    @Test("corrupting a byte makes the piece fail verification")
    func corruptionDetected() async throws {
        let (metainfo, sourceRoot, content) = try await Self.makeMultiFileSource()
        defer { try? FileManager.default.removeItem(at: sourceRoot) }

        let downloadDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: downloadDir) }

        let store = try PieceStore(metainfo: metainfo, saveDirectory: downloadDir)
        try await store.prepare()
        var stream = Data()
        for data in content { stream.append(data) }

        // Write the whole first piece correctly.
        let p0 = metainfo.pieceSize(at: 0)
        try await store.writeBlock(piece: 0, offset: 0, bytes: Array(stream[0..<p0]))
        #expect(try await store.verifyPiece(0))

        // Flip one byte in the middle of piece 0 and re-verify.
        var corrupt = Array(stream[0..<p0])
        corrupt[100] ^= 0xFF
        try await store.writeBlock(piece: 0, offset: 0, bytes: corrupt)
        #expect(try await store.verifyPiece(0) == false)
    }

    @Test("PieceFileMap splits a boundary-crossing range correctly")
    func sliceMath() async throws {
        let (metainfo, sourceRoot, _) = try await Self.makeMultiFileSource()
        defer { try? FileManager.default.removeItem(at: sourceRoot) }
        let map = PieceFileMap(metainfo: metainfo)
        // Order is libtorrent-style sorted; find offsets dynamically.
        // Read a 10000-byte span starting at global offset (totalLength - 10000)
        // which lands wholly in the final file.
        let total = metainfo.totalLength
        let slices = map.slices(globalOffset: total - 4000, length: 4000)
        let summed = slices.reduce(0) { $0 + $1.length }
        #expect(summed == 4000)
        // Buffer offsets are contiguous and start at zero.
        #expect(slices.first?.bufferOffset == 0)
        var running = 0
        for slice in slices {
            #expect(slice.bufferOffset == running)
            running += slice.length
        }
    }

    @Test("recheck from disk reproduces a partial bitfield")
    func partialRecheck() async throws {
        let (metainfo, sourceRoot, content) = try await Self.makeMultiFileSource()
        defer { try? FileManager.default.removeItem(at: sourceRoot) }
        let downloadDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: downloadDir) }

        let store = try PieceStore(metainfo: metainfo, saveDirectory: downloadDir)
        try await store.prepare()
        var stream = Data()
        for data in content { stream.append(data) }

        // Write only even pieces.
        for piece in stride(from: 0, to: metainfo.pieceCount, by: 2) {
            let size = metainfo.pieceSize(at: piece)
            let global = piece * metainfo.pieceLength
            try await store.writeBlock(piece: piece, offset: 0, bytes: Array(stream[global..<(global + size)]))
        }
        let bitfield = try await store.recheckAll()
        for piece in 0..<metainfo.pieceCount {
            #expect(bitfield[piece] == (piece % 2 == 0))
        }
    }

    // MARK: - B-3 (round 1): hostile piece index must not trap

    /// A synthetic single-file metainfo with a chosen (possibly huge) piece length.
    /// Used to exercise the offset arithmetic in isolation, without writing files.
    static func syntheticMetainfo(pieceCount: Int, pieceLength: Int) -> TorrentMetainfo {
        let totalLength = Int64(pieceCount) * Int64(pieceLength)
        let pieces = (0..<pieceCount).map { _ in PieceHash(bytes: [UInt8](repeating: 0, count: 20))! }
        return TorrentMetainfo(
            infoHash: InfoHash(bytes: [UInt8](repeating: 1, count: 20))!,
            name: "synthetic",
            pieceLength: pieceLength,
            pieces: pieces,
            totalLength: totalLength,
            files: [MetainfoFile(path: ["synthetic"], length: totalLength, offset: 0)],
            announce: nil,
            announceList: [],
            creationDate: nil,
            comment: nil,
            createdBy: nil,
            isPrivate: false,
            rawInfoBytes: [],
            isSingleFile: true
        )
    }

    @Test("safePieceGlobalOffset rejects out-of-range and overflowing indices")
    func safeOffsetRejectsHostileIndex() {
        // A legal-but-large piece length: `0xFFFFFFFF * 2 GiB` overflows Int64.
        let map = PieceFileMap(metainfo: Self.syntheticMetainfo(pieceCount: 4, pieceLength: 1 << 30))
        // In-range indices compute normally.
        #expect(map.safePieceGlobalOffset(0) == 0)
        #expect(map.safePieceGlobalOffset(3) == Int64(3) << 30)
        // Out-of-range (incl. a max wire value) and negative indices are rejected,
        // not multiplied (which would have overflowed and trapped).
        #expect(map.safePieceGlobalOffset(4) == nil)
        #expect(map.safePieceGlobalOffset(0xFFFFFFFF) == nil)
        #expect(map.safePieceGlobalOffset(Int.max) == nil)
        #expect(map.safePieceGlobalOffset(-1) == nil)
    }

    @Test("PieceStore.writeBlock rejects an out-of-range piece index without trapping")
    func writeBlockRejectsHostilePiece() async throws {
        let (metainfo, sourceRoot, _) = try await Self.makeMultiFileSource()
        defer { try? FileManager.default.removeItem(at: sourceRoot) }
        let downloadDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: downloadDir) }

        let store = try PieceStore(metainfo: metainfo, saveDirectory: downloadDir)
        try await store.prepare()

        let block = [UInt8](repeating: 0, count: 16)
        // A max-wire piece index (0xFFFFFFFF) and a just-past-the-end index are
        // rejected with a thrown error rather than overflowing the offset multiply.
        await #expect(throws: TorrentKitError.self) {
            try await store.writeBlock(piece: 0xFFFFFFFF, offset: 0, bytes: block)
        }
        await #expect(throws: TorrentKitError.self) {
            try await store.writeBlock(piece: metainfo.pieceCount, offset: 0, bytes: block)
        }
        await #expect(throws: TorrentKitError.self) {
            try await store.writeBlock(piece: -1, offset: 0, bytes: block)
        }
        // A hostile in-range piece but absurd offset is rejected too.
        await #expect(throws: TorrentKitError.self) {
            try await store.writeBlock(piece: 0, offset: Int.max, bytes: block)
        }
    }

    @Test("PieceStore.readBlock rejects an out-of-range piece index without trapping")
    func readBlockRejectsHostilePiece() async throws {
        let (metainfo, sourceRoot, _) = try await Self.makeMultiFileSource()
        defer { try? FileManager.default.removeItem(at: sourceRoot) }
        let downloadDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-dl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: downloadDir) }

        let store = try PieceStore(metainfo: metainfo, saveDirectory: downloadDir)
        try await store.prepare()

        await #expect(throws: TorrentKitError.self) {
            _ = try await store.readBlock(piece: 0xFFFFFFFF, offset: 0, length: 16)
        }
        await #expect(throws: TorrentKitError.self) {
            _ = try await store.readBlock(piece: -1, offset: 0, length: 16)
        }
    }
}
