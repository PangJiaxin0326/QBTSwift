//
//  MagnetTests.swift
//  TorrentKitTests
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("Magnet")
struct MagnetTests {
    @Test("parses the repo test magnet: hash, name, all trackers")
    func repoMagnet() throws {
        let magnet = try MagnetLink(uri: Fixtures.RepoMagnet.uri)
        #expect(magnet.infoHash.hex == Fixtures.RepoMagnet.infoHashHex)
        #expect(magnet.displayName == Fixtures.RepoMagnet.displayName)
        #expect(magnet.trackers.count == 18)
        #expect(magnet.trackers == Fixtures.RepoMagnet.trackers)
    }

    @Test("parses Base32 btih to the same info-hash as hex")
    func base32Form() throws {
        // Build a Base32 of the known 20 bytes and verify both forms agree.
        let hash = InfoHash(hex: Fixtures.RepoMagnet.infoHashHex)!
        let base32 = Self.base32Encode(hash.bytes)
        #expect(base32.count == 32)
        let magnet = try MagnetLink(uri: "magnet:?xt=urn:btih:\(base32)")
        #expect(magnet.infoHash == hash)
        // Lowercase Base32 also works.
        let lower = try MagnetLink(uri: "magnet:?xt=urn:btih:\(base32.lowercased())")
        #expect(lower.infoHash == hash)
    }

    @Test("accepts a 40-char hex btih in either case")
    func hexCase() throws {
        let upper = try MagnetLink(uri: "magnet:?xt=urn:btih:\(Fixtures.RepoMagnet.infoHashHex.uppercased())")
        let lower = try MagnetLink(uri: "magnet:?xt=urn:btih:\(Fixtures.RepoMagnet.infoHashHex)")
        #expect(upper.infoHash == lower.infoHash)
    }

    @Test("decodes percent-encoded display name and plus-as-space")
    func displayNameDecoding() throws {
        let hash = Fixtures.RepoMagnet.infoHashHex
        let m1 = try MagnetLink(uri: "magnet:?xt=urn:btih:\(hash)&dn=My%20Cool%20File")
        #expect(m1.displayName == "My Cool File")
        let m2 = try MagnetLink(uri: "magnet:?xt=urn:btih:\(hash)&dn=My+Cool+File")
        #expect(m2.displayName == "My Cool File")
    }

    @Test("collects x.pe peer addresses")
    func peerAddresses() throws {
        let hash = Fixtures.RepoMagnet.infoHashHex
        let magnet = try MagnetLink(uri: "magnet:?xt=urn:btih:\(hash)&x.pe=127.0.0.1:6881&x.pe=%5B::1%5D:6882")
        #expect(magnet.peers.count == 2)
        #expect(magnet.peers[0] == PeerAddress(host: "127.0.0.1", port: 6881))
        #expect(magnet.peers[1] == PeerAddress(host: "::1", port: 6882))
    }

    @Test("rejects non-magnet and missing xt", arguments: [
        "http://example.com/file.torrent",
        "magnet:?dn=NoHash",
        "magnet:?xt=urn:sha1:abc",
        "magnet:?xt=urn:btih:tooshort",
        "magnet:?xt=urn:btih:" + String(repeating: "z", count: 40),
    ])
    func rejectsInvalid(_ uri: String) {
        #expect(throws: TorrentKitError.self) {
            _ = try MagnetLink(uri: uri)
        }
    }

    @Test("round-trips through the builder initializer")
    func builderRoundTrip() throws {
        let hash = InfoHash(hex: Fixtures.RepoMagnet.infoHashHex)!
        let built = MagnetLink(infoHash: hash, displayName: "Name With Spaces", trackers: ["udp://t.example:1337/announce"])
        let reparsed = try MagnetLink(uri: built.rawURI)
        #expect(reparsed.infoHash == hash)
        #expect(reparsed.displayName == "Name With Spaces")
        #expect(reparsed.trackers == ["udp://t.example:1337/announce"])
    }

    // RFC 4648 Base32 encoder for the test only.
    private static func base32Encode(_ bytes: [UInt8]) -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
        var output = ""
        var buffer: UInt32 = 0
        var bits = 0
        for byte in bytes {
            buffer = (buffer << 8) | UInt32(byte)
            bits += 8
            while bits >= 5 {
                bits -= 5
                output.append(alphabet[Int((buffer >> UInt32(bits)) & 0x1F)])
            }
        }
        if bits > 0 {
            output.append(alphabet[Int((buffer << UInt32(5 - bits)) & 0x1F)])
        }
        return output
    }
}
