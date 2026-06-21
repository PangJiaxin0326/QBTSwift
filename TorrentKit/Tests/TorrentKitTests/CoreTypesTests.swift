//
//  CoreTypesTests.swift
//  TorrentKitTests
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("Core types")
struct CoreTypesTests {
    // MARK: - Bitfield

    @Test("bitfield sets and reads bits MSB-first")
    func bitfieldBits() {
        var field = Bitfield(count: 12)
        #expect(field.byteCount == 2)
        #expect(!field.isComplete)
        field.setBit(0)
        field.setBit(11)
        #expect(field[0])
        #expect(field[11])
        #expect(!field[1])
        #expect(field.setBitCount == 2)
        // Piece 0 is the high bit of byte 0.
        #expect(field.bytes[0] == 0x80)
        // Piece 11 is bit (7 - 3) of byte 1 = 0x10.
        #expect(field.bytes[1] == 0x10)
    }

    @Test("bitfield completeness")
    func bitfieldComplete() {
        var field = Bitfield(count: 3)
        field.setBit(0); field.setBit(1); field.setBit(2)
        #expect(field.isComplete)
        #expect(field.setBitCount == 3)
        // Spare bits remain zero.
        #expect(field.bytes[0] & 0x1F == 0)
        // Empty bitfield is trivially complete.
        #expect(Bitfield(count: 0).isComplete)
    }

    @Test("bitfield wire round-trip")
    func bitfieldWire() throws {
        var field = Bitfield(count: 20)
        for i in [0, 7, 8, 19] { field.setBit(i) }
        let bytes = field.bytes
        let restored = try Bitfield(bytes: bytes, count: 20)
        #expect(restored == field)
        #expect(restored.bytes == bytes)
    }

    @Test("bitfield init rejects wrong length and nonzero spare bits")
    func bitfieldRejects() {
        // Wrong byte count.
        #expect(throws: BencodeError.invalidLength) {
            _ = try Bitfield(bytes: [0x00], count: 20)
        }
        // 12 pieces => 2 bytes; spare 4 bits of byte 1 must be zero.
        #expect(throws: BencodeError.invalidLength) {
            _ = try Bitfield(bytes: [0x00, 0x01], count: 12)
        }
        // Valid: spare bits zero.
        #expect(throws: Never.self) {
            _ = try Bitfield(bytes: [0xFF, 0xF0], count: 12)
        }
    }

    // MARK: - InfoHash / PeerID / PeerAddress

    @Test("PeerID makeLocal has the TK prefix and 20 bytes")
    func peerID() {
        let id = PeerID.makeLocal()
        #expect(id.bytes.count == 20)
        let prefix = Array(PeerID.localPrefix.utf8)
        #expect(Array(id.bytes.prefix(prefix.count)) == prefix)
        // Two ids differ (random suffix).
        #expect(PeerID.makeLocal() != PeerID.makeLocal())
    }

    @Test("PeerAddress displayString brackets IPv6")
    func peerAddress() {
        #expect(PeerAddress(host: "1.2.3.4", port: 6881).displayString == "1.2.3.4:6881")
        #expect(PeerAddress(host: "::1", port: 6881).displayString == "[::1]:6881")
    }

    @Test("TorrentHandle identity is the info-hash")
    func handle() {
        let hash = InfoHash(hex: Fixtures.RepoMagnet.infoHashHex)!
        let a = TorrentHandle(infoHash: hash)
        let b = TorrentHandle(infoHash: hash)
        #expect(a == b)
        #expect(a.description == hash.hex)
    }

    @Test("SessionConfiguration defaults mirror the bridge")
    func sessionDefaults() {
        let config = SessionConfiguration.default
        #expect(config.listenPort == 49889)
        #expect(config.maximumConnections == 500)
        #expect(config.maximumConnectionsPerTorrent == 100)
        #expect(config.dhtBootstrapNodes == SessionConfiguration.defaultBootstrapNodes)
        #expect(config.dhtBootstrapNodes.count == 3)
    }
}
