//
//  HashingTests.swift
//  TorrentKitTests
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("Hashing & InfoHash")
struct HashingTests {
    @Test("SHA-1 known-answer vectors", arguments: [
        ("", "da39a3ee5e6b4b0d3255bfef95601890afd80709"),
        ("abc", "a9993e364706816aba3e25717850c26c9cd0d89d"),
        ("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
         "84983e441c3bd26ebaae4aa1f95129e5e54670f1"),
    ])
    func sha1KAT(_ input: String, _ expected: String) {
        let digest = SHA1.digest(Array(input.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        #expect(hex == expected)
        #expect(digest.count == 20)
    }

    @Test("InfoHash hex round-trips and validates length")
    func infoHashHex() {
        let hex = "5f342628f28f63fbf2f962e17ff6e8aff035d8ba"
        let hash = InfoHash(hex: hex)
        #expect(hash != nil)
        #expect(hash?.hex == hex)
        #expect(hash?.bytes.count == 20)
        // Case-insensitive input, lowercase output.
        #expect(InfoHash(hex: hex.uppercased())?.hex == hex)
        // Wrong length / bad chars rejected.
        #expect(InfoHash(hex: "abcd") == nil)
        #expect(InfoHash(hex: String(repeating: "z", count: 40)) == nil)
        #expect(InfoHash(bytes: [UInt8](repeating: 0, count: 19)) == nil)
        #expect(InfoHash(bytes: [UInt8](repeating: 0, count: 20)) != nil)
    }

    @Test("real info-hash matches independent libtorrent vector (single-file)")
    func realInfoHashSingle() throws {
        let bytes = try Fixtures.bytes(Fixtures.SingleFile.fileName)
        let metainfo = try TorrentMetainfo(decoding: bytes)
        #expect(metainfo.infoHash.hex == Fixtures.SingleFile.infoHashHex)
        // And recomputing from the captured raw info bytes agrees.
        #expect(SHA1.hash(metainfo.rawInfoBytes).hex == Fixtures.SingleFile.infoHashHex)
    }

    @Test("real info-hash matches independent libtorrent vector (multi-file)")
    func realInfoHashMulti() throws {
        let bytes = try Fixtures.bytes(Fixtures.Multi.fileName)
        let metainfo = try TorrentMetainfo(decoding: bytes)
        #expect(metainfo.infoHash.hex == Fixtures.Multi.infoHashHex)
    }

    @Test("repo test magnet pins the published info-hash")
    func repoMagnetPinned() throws {
        let magnet = try MagnetLink(uri: Fixtures.RepoMagnet.uri)
        #expect(magnet.infoHash.hex == Fixtures.RepoMagnet.infoHashHex)
    }
}
