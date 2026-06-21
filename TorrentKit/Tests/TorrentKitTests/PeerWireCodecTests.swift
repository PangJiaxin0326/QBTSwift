//
//  PeerWireCodecTests.swift
//  TorrentKitTests
//
//  Offline codec tests for the peer wire: handshake bytes, every message id,
//  the streaming framer (fuzzed split points), the BEP-10 extension handshake,
//  and BEP-9 ut_metadata control codecs + the SHA-1 assembly gate.
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("PeerWire / codecs")
struct PeerWireCodecTests {
    static func sampleInfoHash() -> InfoHash {
        InfoHash(bytes: (0..<20).map { UInt8($0) })!
    }

    // MARK: - Handshake

    @Test("handshake round-trips and sets the BEP-10 extension bit")
    func handshakeRoundTrip() throws {
        let infoHash = Self.sampleInfoHash()
        let peerID = PeerID.makeLocal()
        let handshake = Handshake(infoHash: infoHash, peerID: peerID)
        let bytes = handshake.encode()
        #expect(bytes.count == 68)
        #expect(bytes[0] == 19)
        #expect(Array(bytes[1..<20]) == Array("BitTorrent protocol".utf8))
        // reserved[5] has 0x10 set.
        #expect(bytes[1 + 19 + 5] & 0x10 == 0x10)

        let decoded = try Handshake.decode(bytes)
        #expect(decoded.infoHash == infoHash)
        #expect(decoded.peerID == peerID)
        #expect(decoded.supportsExtensions)
    }

    @Test("handshake decode rejects a wrong protocol string and bad length")
    func handshakeRejects() {
        var bytes = Handshake(infoHash: Self.sampleInfoHash(), peerID: .makeLocal()).encode()
        bytes[1] = UInt8(ascii: "X")  // corrupt pstr
        #expect(throws: PeerWireError.self) { _ = try Handshake.decode(bytes) }
        #expect(throws: PeerWireError.self) { _ = try Handshake.decode([1, 2, 3]) }
    }

    // MARK: - Messages

    @Test("every message id round-trips through encode/decode")
    func messageRoundTrip() throws {
        let block = BlockRequest(piece: 7, offset: 16384, length: 16384)
        let cases: [PeerMessage] = [
            .keepAlive,
            .choke, .unchoke, .interested, .notInterested,
            .have(42),
            .bitfield([0xFF, 0x80]),
            .request(block),
            .piece(index: 3, begin: 32768, block: [1, 2, 3, 4, 5]),
            .cancel(block),
            .port(6881),
            .extended(id: 1, payload: [0x64, 0x65]),  // "de" (empty dict bencode)
        ]
        for message in cases {
            let encoded = message.encode()
            // Strip the 4-byte length prefix to decode the frame.
            let length = Int(PeerMessage.readUInt32(encoded, at: 0))
            #expect(encoded.count == 4 + length)
            let frame = Array(encoded[4..<(4 + length)])
            let decoded = try PeerMessage.decode(frame: frame)
            #expect(decoded == message)
        }
    }

    @Test("keep-alive encodes to a zero length prefix")
    func keepAlive() {
        #expect(PeerMessage.keepAlive.encode() == [0, 0, 0, 0])
    }

    @Test("request payload is three big-endian 4-byte ints")
    func requestBytes() {
        let message = PeerMessage.request(BlockRequest(piece: 1, offset: 2, length: 3))
        let encoded = message.encode()
        // len=13, id=6, then 1,2,3 each as 4-byte BE.
        #expect(Array(encoded[0..<4]) == [0, 0, 0, 13])
        #expect(encoded[4] == 6)
        #expect(Array(encoded[5..<9]) == [0, 0, 0, 1])
        #expect(Array(encoded[9..<13]) == [0, 0, 0, 2])
        #expect(Array(encoded[13..<17]) == [0, 0, 0, 3])
    }

    // MARK: - Streaming decoder

    @Test("decoder reassembles messages across arbitrary chunk splits")
    func decoderFuzzSplits() throws {
        // Build a stream of several messages.
        let messages: [PeerMessage] = [
            .bitfield([0xAB, 0xCD]),
            .have(1), .have(2),
            .interested,
            .piece(index: 0, begin: 0, block: Array(repeating: 0x5A, count: 100)),
            .keepAlive,
            .request(BlockRequest(piece: 9, offset: 0, length: 16384)),
        ]
        var stream: [UInt8] = []
        for message in messages { stream += message.encode() }

        // Try many split granularities, including 1-byte-at-a-time.
        for chunkSize in [1, 2, 3, 5, 7, 13, 64, 1000] {
            var decoder = PeerMessageDecoder()
            var decoded: [PeerMessage] = []
            var index = 0
            while index < stream.count {
                let end = min(index + chunkSize, stream.count)
                decoded += try decoder.push(Array(stream[index..<end]))
                index = end
            }
            #expect(decoded == messages, "chunk size \(chunkSize)")
            #expect(decoder.bufferedByteCount == 0)
        }
    }

    @Test("decoder rejects an oversize length prefix")
    func decoderRejectsOversize() {
        var decoder = PeerMessageDecoder()
        let huge = PeerMessage.uint32(UInt32(PeerMessage.maxFrameLength + 1))
        #expect(throws: PeerWireError.self) { _ = try decoder.push(huge) }
    }

    // MARK: - Extension handshake (BEP-10)

    @Test("extension handshake round-trips m-map, metadata_size, and v")
    func extensionHandshakeRoundTrip() throws {
        let handshake = ExtensionHandshake(
            messageIDs: ["ut_metadata": 2],
            metadataSize: 1234,
            clientVersion: "TorrentKit/0.1",
            listenPort: 6881,
            requestQueueSize: 250
        )
        let payload = handshake.encodePayload()
        let decoded = try ExtensionHandshake.decodePayload(payload)
        #expect(decoded.utMetadataID == 2)
        #expect(decoded.metadataSize == 1234)
        #expect(decoded.clientVersion == "TorrentKit/0.1")
        #expect(decoded.listenPort == 6881)
        #expect(decoded.requestQueueSize == 250)
    }

    // B-1 (round 1): a peer fully controls `metadata_size` in its BEP-10
    // handshake. An unbounded value either overflowed the metadata-piece
    // arithmetic (`SIGABRT`) or drove a multi-GB allocation (OOM). The decode
    // boundary must reject anything outside `(0, 16 MiB]`, treating it as
    // "not advertised" so no exchange is ever started for a hostile size.
    @Test("extension handshake rejects an out-of-range metadata_size at decode", arguments: [
        Int64.max,                       // overflows (size + pieceSize - 1)
        100_000_000_000_000,             // 10^14 → ~49 GB allocation if honored
        Int64(MetadataExchange.maxMetadataSize) + 1,  // one past the 16 MiB ceiling
        0,                               // non-positive: nothing to fetch
        -1,
    ])
    func handshakeRejectsHostileMetadataSize(_ size: Int64) throws {
        let payload = Bencode.encode(.dictionary([
            BencodeDictEntry(key: Array("m".utf8), value: .dictionary([
                BencodeDictEntry(key: Array("ut_metadata".utf8), value: .integer(2)),
            ])),
            BencodeDictEntry(key: Array("metadata_size".utf8), value: .integer(size)),
        ]))
        let decoded = try ExtensionHandshake.decodePayload(payload)
        // The hostile size is dropped; no fetch can be sized from it.
        #expect(decoded.metadataSize == nil)
    }

    @Test("extension handshake accepts a sane metadata_size up to the ceiling")
    func handshakeAcceptsSaneMetadataSize() throws {
        for size in [1, 1234, MetadataExchange.maxMetadataSize] {
            let payload = ExtensionHandshake(
                messageIDs: ["ut_metadata": 2], metadataSize: size
            ).encodePayload()
            #expect(try ExtensionHandshake.decodePayload(payload).metadataSize == size)
        }
    }

    @Test("MetadataExchange clamps a hostile size to an empty exchange (no trap, no alloc)", arguments: [
        Int.max,
        100_000_000_000_000,
        MetadataExchange.maxMetadataSize + 1,
        0,
        -1,
    ])
    func metadataExchangeClampsHostileSize(_ size: Int) {
        let infoHash = InfoHash(bytes: [UInt8](repeating: 0xAB, count: 20))!
        // Before the fix this trapped (overflow) or allocated billions of slots.
        let exchange = MetadataExchange(infoHash: infoHash, metadataSize: size)
        #expect(exchange.numberOfPieces == 0)
        #expect(exchange.hasKnownSize == false)
        #expect(exchange.missingPieces.isEmpty)
    }

    // MARK: - ut_metadata (BEP-9)

    @Test("ut_metadata request/data/reject control dicts round-trip")
    func utMetadataRoundTrip() throws {
        let chunk = Array(repeating: UInt8(0x42), count: 16384)
        let cases: [UTMetadataMessage] = [
            .request(piece: 0),
            .reject(piece: 3),
            .data(piece: 1, totalSize: 100000, chunk: chunk),
        ]
        for message in cases {
            let payload = message.encodePayload()
            let decoded = try UTMetadataMessage.decodePayload(payload)
            #expect(decoded == message)
        }
    }

    @Test("ut_metadata data separates the trailing raw chunk from the control dict")
    func utMetadataDataSplit() throws {
        let chunk: [UInt8] = [9, 8, 7, 6, 5]
        let payload = UTMetadataMessage.data(piece: 2, totalSize: 42, chunk: chunk).encodePayload()
        let decoded = try UTMetadataMessage.decodePayload(payload)
        guard case let .data(piece, totalSize, gotChunk) = decoded else {
            Issue.record("expected data")
            return
        }
        #expect(piece == 2)
        #expect(totalSize == 42)
        #expect(gotChunk == chunk)
    }

    // MARK: - Metadata reassembly + SHA-1 gate

    @Test("metadata reassembly verifies SHA-1 and builds the metainfo")
    func metadataAssembly() async throws {
        // Create a real torrent to get valid info bytes + hash.
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tk-meta-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let file = tmp.appendingPathComponent("payload.bin")
        try Data((0..<40000).map { UInt8($0 & 0xFF) }).write(to: file)
        let created = try await TorrentCreator(contentURL: file, pieceLength: 16 * 1024).create()
        let infoBytes = created.metainfo.rawInfoBytes
        let infoHash = created.metainfo.infoHash

        // Feed it through MetadataExchange in 16 KiB metadata pieces.
        let exchange = MetadataExchange(infoHash: infoHash, metadataSize: infoBytes.count)
        for index in exchange.missingPieces {
            let served = MetadataExchange.serveChunk(rawInfoBytes: infoBytes, pieceIndex: index)!
            #expect(exchange.receive(piece: index, chunk: served.chunk))
        }
        #expect(exchange.isComplete)
        let assembled = try exchange.assemble()
        #expect(assembled.infoHash == infoHash)
        #expect(assembled.name == created.metainfo.name)
    }

    @Test("metadata reassembly rejects a corrupted info dict")
    func metadataAssemblyRejectsCorruption() async throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("tk-meta2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let file = tmp.appendingPathComponent("payload.bin")
        try Data((0..<20000).map { UInt8($0 & 0xFF) }).write(to: file)
        let created = try await TorrentCreator(contentURL: file, pieceLength: 16 * 1024).create()
        var infoBytes = created.metainfo.rawInfoBytes
        let infoHash = created.metainfo.infoHash

        // Corrupt one byte before feeding.
        infoBytes[infoBytes.count / 2] ^= 0xFF
        let exchange = MetadataExchange(infoHash: infoHash, metadataSize: infoBytes.count)
        for index in exchange.missingPieces {
            let served = MetadataExchange.serveChunk(rawInfoBytes: infoBytes, pieceIndex: index)!
            exchange.receive(piece: index, chunk: served.chunk)
        }
        #expect(throws: TorrentKitError.self) { _ = try exchange.assemble() }
    }
}
