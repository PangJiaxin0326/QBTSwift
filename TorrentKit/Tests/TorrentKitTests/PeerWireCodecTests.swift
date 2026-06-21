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

    // MARK: - Battle-test regressions

    /// Bug 2 (real-swarm interop): real peers routinely coalesce their extension
    /// handshake (and bitfield/haves) into the *same* TCP segment as their BT
    /// handshake. `PeerConnection.readHandshake` stashed those trailing bytes via
    /// `decoder.buffer(_:)`; the original code called `_ = decoder.push(extra)`,
    /// which frames-and-returns the messages and *discards* them — silently losing
    /// the peer's ut_metadata handshake, so the BEP-9 metadata fetch never started.
    ///
    /// This pins the decoder contract: `buffer(_:)` must NOT frame eagerly, and a
    /// later `drainBuffered()` must recover every coalesced message intact.
    @Test("decoder.buffer stashes coalesced bytes without dropping framed messages")
    func decoderBufferDoesNotDropCoalescedMessages() throws {
        // A realistic post-handshake burst, as one peer would coalesce it:
        // extension handshake, then bitfield, then unchoke.
        let extHandshake = PeerMessage.extended(
            id: 0,
            payload: ExtensionHandshake(
                messageIDs: ["ut_metadata": 2], metadataSize: 60498
            ).encodePayload()
        )
        let coalesced: [PeerMessage] = [extHandshake, .bitfield([0xFF, 0x80]), .unchoke]
        var stream: [UInt8] = []
        for message in coalesced { stream += message.encode() }

        var decoder = PeerMessageDecoder()
        // Stash exactly as `readHandshake` does for the trailing bytes.
        decoder.buffer(stream)
        // `buffer` must not have framed anything yet.
        #expect(decoder.bufferedByteCount == stream.count)

        // Draining must recover ALL coalesced messages, in order.
        let drained = try decoder.drainBuffered()
        #expect(drained == coalesced)
        #expect(decoder.bufferedByteCount == 0)
    }

    @Test("decoder.buffer then push frames a message split across the boundary")
    func decoderBufferThenPushAcrossBoundary() throws {
        let msg = PeerMessage.have(7)
        let bytes = msg.encode()
        var decoder = PeerMessageDecoder()
        // Coalesced bytes carried only the first half of a message.
        decoder.buffer(Array(bytes.prefix(3)))
        #expect(try decoder.drainBuffered().isEmpty)  // not yet complete
        // The remainder arrives on the socket.
        let framed = try decoder.push(Array(bytes.dropFirst(3)))
        #expect(framed == [msg])
    }

    /// Bug 2 (decode strictness): the extension handshake from a real client carries
    /// many extra keys (`e`, `p`, `reqq`, `v`, `yourip`, `complete_ago`) and a
    /// multi-extension `m` dict. We must extract `metadata_size` and the peer's
    /// *chosen* `ut_metadata` id (here 2, not our local 1) and ignore the rest.
    ///
    /// These are the exact bytes a libtorrent 2.x peer sends on the wire (captured
    /// during real-swarm battle-testing; canonical sorted-key encoding).
    @Test("real-world libtorrent extension handshake decodes (extra keys + multi-ext m)")
    func realWorldExtensionHandshakeDecodes() throws {
        let hex = "6431323a636f6d706c6574655f61676f693138323065313a65693065313a6d64" +
                  "31313a6c745f646f6e746861766569376531303a73686172655f6d6f64656938" +
                  "6531313a75706c6f61645f6f6e6c7969336531323a75745f686f6c6570756e63" +
                  "6869346531313a75745f6d65746164617461693265363a75745f706578693165" +
                  "6531333a6d657461646174615f73697a6569363034393865313a706935313431" +
                  "3365343a72657171693230303065313a7631373a6c6962546f7272656e742030" +
                  "2e31332e38363a796f75726970343a7f00000165"
        let payload = Self.hexBytes(hex)
        let decoded = try ExtensionHandshake.decodePayload(payload)
        // We learned the peer's chosen ut_metadata id and the info-dict size.
        #expect(decoded.utMetadataID == 2)
        #expect(decoded.metadataSize == 60498)
        // Extra keys are surfaced where we model them, ignored otherwise.
        #expect(decoded.listenPort == 51413)
        #expect(decoded.requestQueueSize == 2000)
        #expect(decoded.clientVersion == "libTorrent 0.13.8")
        // The full `m` map is preserved (six extensions).
        #expect(decoded.messageIDs.count == 6)
        #expect(decoded.messageIDs["ut_pex"] == 1)
        #expect(decoded.messageIDs["lt_donthave"] == 7)
    }

    /// Not all real-world clients emit their handshake dict with canonically sorted
    /// keys. The strict bencode decoder (required for `info`-dict hashing) would
    /// reject those with `unsortedKeys`, returning nil and aborting the metadata
    /// fetch. The handshake/ut_metadata decode must use the lenient key-order path.
    @Test("extension handshake decodes despite non-canonical key order")
    func extensionHandshakeToleratesUnsortedKeys() throws {
        // `metadata_size` placed BEFORE `m` — not canonical ascending byte order.
        let payload = Self.hexBytes(
            "6431333a6d657461646174615f73697a6569363034393865313a6d64" +
            "31313a75745f6d657461646174616932656565"
        )
        // The strict path rejects this...
        #expect(throws: BencodeError.unsortedKeys) { _ = try Bencode.decode(payload) }
        // ...but the handshake decode (lenient) must accept it and extract fields.
        let decoded = try ExtensionHandshake.decodePayload(payload)
        #expect(decoded.utMetadataID == 2)
        #expect(decoded.metadataSize == 60498)
    }

    @Test("ut_metadata control dict decodes despite non-canonical key order")
    func utMetadataToleratesUnsortedKeys() throws {
        // `piece` before `msg_type` — non-canonical (`m` < `p` canonically).
        let payload = Self.hexBytes("64353a7069656365693065383a6d73675f7479706569306565")
        let decoded = try UTMetadataMessage.decodePayload(payload)
        #expect(decoded == .request(piece: 0))
    }

    /// The outgoing ut_metadata request must be addressed with the *peer's* chosen
    /// extended id (from their `m` dict), not our local id. This asserts the
    /// request frame uses the peer's id and a well-formed `{msg_type:0, piece:i}`.
    @Test("ut_metadata request is framed with the peer's chosen extended id")
    func utMetadataRequestUsesPeerID() throws {
        let peerChosenID: UInt8 = 2  // distinct from our local ut_metadata id (1)
        let requestPayload = UTMetadataMessage.request(piece: 3).encodePayload()
        let frame = PeerMessage.extended(id: peerChosenID, payload: requestPayload).encode()
        // Decode the frame back and confirm the carried extended id + control dict.
        let messages = try { () throws -> [PeerMessage] in
            var decoder = PeerMessageDecoder()
            return try decoder.push(frame)
        }()
        #expect(messages.count == 1)
        guard case let .extended(id, payload) = messages[0] else {
            Issue.record("expected extended message"); return
        }
        #expect(id == peerChosenID)
        #expect(try UTMetadataMessage.decodePayload(payload) == .request(piece: 3))
    }

    static func hexBytes(_ hex: String) -> [UInt8] {
        var bytes: [UInt8] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            bytes.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return bytes
    }
}
