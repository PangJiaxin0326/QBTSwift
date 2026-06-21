//
//  CreationTests.swift
//  TorrentKitTests
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("Creation")
struct CreationTests {
    private func deterministic(_ n: Int, seed: UInt32) -> [UInt8] {
        StorageTests.deterministic(n, seed: seed)
    }

    @Test("create → reparse → info-hash matches (single file)")
    func createSingleFile() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-create-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // 262144 bytes (mirrors the bridge self-test size) at 16 KiB pieces → 16 pieces.
        let payload = Data(deterministic(262144, seed: 42))
        let file = dir.appendingPathComponent("payload.bin")
        try payload.write(to: file)

        let creator = TorrentCreator(
            contentURL: file,
            pieceLength: 16 * 1024,
            trackers: ["udp://t.example:1337/announce"]
        )
        let created = try await creator.create()

        #expect(created.metainfo.name == "payload.bin")
        #expect(created.metainfo.totalLength == 262144)
        #expect(created.metainfo.pieceCount == 16)
        #expect(created.metainfo.isSingleFile)

        // Reparse the emitted bytes; info-hash is stable.
        let reparsed = try TorrentMetainfo(decoding: created.bencoded)
        #expect(reparsed.infoHash == created.metainfo.infoHash)
        #expect(reparsed.pieces == created.metainfo.pieces)

        // The magnet carries the same info-hash.
        #expect(created.magnet.infoHash == created.metainfo.infoHash)
        #expect(created.metainfo.announce == "udp://t.example:1337/announce")
    }

    @Test("create → PieceStore recheck of the source equals all-complete")
    func createThenRecheck() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-create-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let payload = Data(deterministic(70000, seed: 7))   // not a piece multiple
        let file = dir.appendingPathComponent("data.bin")
        try payload.write(to: file)

        let created = try await TorrentCreator(contentURL: file, pieceLength: 16 * 1024).create()

        // Point a PieceStore at the *source* directory and recheck — the bytes
        // produced the hashes, so every piece must verify.
        let store = try PieceStore(metainfo: created.metainfo, saveDirectory: dir)
        let bitfield = try await store.recheckAll()
        #expect(bitfield.isComplete)
        #expect(bitfield.setBitCount == created.metainfo.pieceCount)
    }

    @Test("create multi-file → reparse round-trips and recheck is complete")
    func createMultiFile() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-create-\(UUID().uuidString)")
        let content = root.appendingPathComponent("bundle")
        let sub = content.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        try Data(deterministic(12000, seed: 11)).write(to: content.appendingPathComponent("one.bin"))
        try Data(deterministic(40000, seed: 22)).write(to: sub.appendingPathComponent("two.bin"))
        try Data(deterministic(3000, seed: 33)).write(to: sub.appendingPathComponent("three.bin"))

        let created = try await TorrentCreator(contentURL: content, pieceLength: 16 * 1024).create()
        #expect(!created.metainfo.isSingleFile)
        #expect(created.metainfo.name == "bundle")
        #expect(created.metainfo.totalLength == 12000 + 40000 + 3000)

        let reparsed = try TorrentMetainfo(decoding: created.bencoded)
        #expect(reparsed.infoHash == created.metainfo.infoHash)
        #expect(reparsed.files.map(\.path) == created.metainfo.files.map(\.path))

        // Recheck the source: all complete. The content root for a multi-file
        // torrent named "bundle" under `saveDirectory` is `saveDirectory/bundle`,
        // which already exists at `root/bundle`, so save into `root`.
        let store = try PieceStore(metainfo: created.metainfo, saveDirectory: root)
        let bitfield = try await store.recheckAll()
        #expect(bitfield.isComplete)
    }

    @Test("created torrent is byte-stable for fixed input and date")
    func deterministicOutput() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-create-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("fixed.bin")
        try Data(deterministic(40000, seed: 99)).write(to: file)

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let a = try await TorrentCreator(contentURL: file, pieceLength: 16 * 1024, creationDate: fixedDate).create()
        let b = try await TorrentCreator(contentURL: file, pieceLength: 16 * 1024, creationDate: fixedDate).create()
        #expect(a.bencoded == b.bencoded)
        #expect(a.metainfo.infoHash == b.metainfo.infoHash)
    }
}
