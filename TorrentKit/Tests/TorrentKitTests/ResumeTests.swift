//
//  ResumeTests.swift
//  TorrentKitTests
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("Resume")
struct ResumeTests {
    private func sampleBitfield() -> Bitfield {
        var field = Bitfield(count: 13)
        for i in [0, 3, 7, 12] { field.setBit(i) }
        return field
    }

    @Test("round-trips every field")
    func roundTrip() throws {
        let hash = InfoHash(hex: Fixtures.RepoMagnet.infoHashHex)!
        let original = ResumeData(
            infoHash: hash,
            savePath: "/Users/test/Downloads",
            bitfield: sampleBitfield(),
            totalUploaded: 123456,
            totalDownloaded: 654321,
            isPaused: true,
            isAutoManaged: false,
            isForcedStart: true,
            queuePosition: 4,
            downloadLimit: 1024,
            uploadLimit: 2048,
            maxConnections: 50,
            addedTrackers: ["udp://a.example:6969/announce", "http://b.example/announce"],
            name: "My Torrent",
            metainfoBytes: Array("d4:infod6:lengthi3e4:name1:a12:piece lengthi16384e6:pieces0:ee".utf8)
        )
        let decoded = try ResumeData(decoding: original.encoded())
        #expect(decoded == original)
    }

    @Test("round-trips with optional metainfo absent")
    func roundTripNoMetainfo() throws {
        let hash = InfoHash(bytes: [UInt8](repeating: 0xAB, count: 20))!
        let original = ResumeData(
            infoHash: hash,
            savePath: "/tmp/x",
            bitfield: Bitfield(count: 0)
        )
        let decoded = try ResumeData(decoding: original.encoded())
        #expect(decoded == original)
        #expect(decoded.metainfoBytes == nil)
    }

    @Test("rejects a version mismatch")
    func versionMismatch() throws {
        let hash = InfoHash(bytes: [UInt8](repeating: 0x01, count: 20))!
        let resume = ResumeData(infoHash: hash, savePath: "/tmp", bitfield: Bitfield(count: 8))
        // Decode, bump the version key, re-encode, expect rejection.
        var root = try Bencode.decode(Array(resume.encoded()))
        guard case var .dictionary(entries) = root else {
            Issue.record("expected dictionary")
            return
        }
        entries = entries.map { entry in
            entry.key == Array("tk-version".utf8)
                ? BencodeDictEntry(key: entry.key, value: .integer(999))
                : entry
        }
        root = .dictionary(entries)
        let mutated = Data(Bencode.encode(root))
        #expect(throws: TorrentKitError.self) {
            _ = try ResumeData(decoding: mutated)
        }
    }

    // N-2 (round 1): an absurd `piece-count` must be rejected *before* it sizes a
    // `Bitfield` (whose `(count + 7) / 8` would overflow/trap). A corrupt resume
    // blob must throw so `Session.makeResume` (which uses `try?`) falls back to a
    // full recheck rather than crashing.
    @Test("rejects an absurd resume piece-count without trapping", arguments: [
        Int64.max,
        100_000_000_000_000,
        65,   // 1 bitfield byte holds at most 8 bits; 65 cannot fit
    ])
    func rejectsAbsurdPieceCount(_ pieceCount: Int64) {
        let hash = InfoHash(bytes: [UInt8](repeating: 0x03, count: 20))!
        let blob = BencodeValue.dictionary([
            BencodeDictEntry(key: Array("tk-version".utf8), value: .integer(1)),
            BencodeDictEntry(key: Array("info-hash".utf8), value: .bytes(hash.bytes)),
            BencodeDictEntry(key: Array("piece-count".utf8), value: .integer(pieceCount)),
            BencodeDictEntry(key: Array("bitfield".utf8), value: .bytes([0x00])),
        ])
        #expect(throws: TorrentKitError.self) {
            _ = try ResumeData(decoding: Data(Bencode.encode(blob)))
        }
        // And the `try?` consumption path swallows it to `nil` (→ recheck).
        #expect((try? ResumeData(decoding: Data(Bencode.encode(blob)))) == nil)
    }

    @Test("tolerates missing optional keys")
    func tolerantDecode() throws {
        let hash = InfoHash(bytes: [UInt8](repeating: 0x02, count: 20))!
        // A minimal resume: only required keys present.
        let minimal = BencodeValue.dictionary([
            BencodeDictEntry(key: Array("tk-version".utf8), value: .integer(1)),
            BencodeDictEntry(key: Array("info-hash".utf8), value: .bytes(hash.bytes)),
            BencodeDictEntry(key: Array("piece-count".utf8), value: .integer(8)),
            BencodeDictEntry(key: Array("bitfield".utf8), value: .bytes([0x00])),
        ])
        let decoded = try ResumeData(decoding: Data(Bencode.encode(minimal)))
        #expect(decoded.infoHash == hash)
        #expect(decoded.bitfield.count == 8)
        #expect(decoded.savePath == "")
        #expect(decoded.isAutoManaged) // default true when absent
    }
}
