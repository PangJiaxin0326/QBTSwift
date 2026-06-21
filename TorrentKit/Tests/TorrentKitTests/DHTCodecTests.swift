//
//  DHTCodecTests.swift
//  TorrentKitTests
//
//  Offline KRPC codec tests (BEP-5): encode/decode round-trips for ping,
//  find_node, get_peers, and announce_peer; compact node-info (26-byte) and
//  compact-peer (6-byte) parse/encode; and the error message form. All pure,
//  deterministic, no sockets.
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("DHT / KRPC codec")
struct DHTCodecTests {
    static func nodeID(_ seed: UInt8) -> DHTNodeID {
        DHTNodeID(bytes: (0..<20).map { _ in seed })!
    }

    static func infoHash(_ seed: UInt8) -> InfoHash {
        InfoHash(bytes: (0..<20).map { UInt8((Int(seed) + $0) & 0xFF) })!
    }

    // MARK: - Query round-trips

    @Test("ping query round-trips")
    func pingQuery() throws {
        let id = Self.nodeID(0xAA)
        let message = KRPCMessage.query(transactionID: Array("aa".utf8), query: .ping(id: id))
        let bytes = message.encoded()
        let decoded = try KRPCMessage.decode(bytes)
        guard case let .query(txn, query) = decoded else { Issue.record("not a query"); return }
        #expect(txn == Array("aa".utf8))
        guard case let .ping(decodedID) = query else { Issue.record("not ping"); return }
        #expect(decodedID == id)
    }

    @Test("find_node query round-trips id + target")
    func findNodeQuery() throws {
        let id = Self.nodeID(0x01)
        let target = Self.nodeID(0x02)
        let message = KRPCMessage.query(transactionID: [0, 1], query: .findNode(id: id, target: target))
        let decoded = try KRPCMessage.decode(message.encoded())
        guard case let .query(_, query) = decoded, case let .findNode(dID, dTarget) = query else {
            Issue.record("not find_node"); return
        }
        #expect(dID == id)
        #expect(dTarget == target)
    }

    @Test("get_peers query round-trips id + info_hash")
    func getPeersQuery() throws {
        let id = Self.nodeID(0x03)
        let hash = Self.infoHash(0x10)
        let message = KRPCMessage.query(transactionID: [9, 9], query: .getPeers(id: id, infoHash: hash))
        let decoded = try KRPCMessage.decode(message.encoded())
        guard case let .query(_, query) = decoded, case let .getPeers(dID, dHash) = query else {
            Issue.record("not get_peers"); return
        }
        #expect(dID == id)
        #expect(dHash == hash)
    }

    @Test("announce_peer query round-trips all args")
    func announcePeerQuery() throws {
        let id = Self.nodeID(0x04)
        let hash = Self.infoHash(0x20)
        let token = Array("aoeu".utf8)
        let message = KRPCMessage.query(
            transactionID: [1, 2],
            query: .announcePeer(id: id, infoHash: hash, port: 6881, token: token, impliedPort: true)
        )
        let decoded = try KRPCMessage.decode(message.encoded())
        guard case let .query(_, query) = decoded,
              case let .announcePeer(dID, dHash, dPort, dToken, dImplied) = query else {
            Issue.record("not announce_peer"); return
        }
        #expect(dID == id)
        #expect(dHash == hash)
        #expect(dPort == 6881)
        #expect(dToken == token)
        #expect(dImplied == true)
    }

    // MARK: - Response round-trips

    @Test("find_node response round-trips compact nodes")
    func findNodeResponse() throws {
        let responderID = Self.nodeID(0x05)
        let contacts = [
            DHTContact(id: Self.nodeID(0x11), address: PeerAddress(host: "1.2.3.4", port: 6881)),
            DHTContact(id: Self.nodeID(0x22), address: PeerAddress(host: "10.0.0.1", port: 51413)),
        ]
        let response = KRPCResponse(id: responderID, nodes: contacts)
        let message = KRPCMessage.response(transactionID: [0xAB, 0xCD], response: response)
        let decoded = try KRPCMessage.decode(message.encoded())
        guard case let .response(txn, dResponse) = decoded else { Issue.record("not response"); return }
        #expect(txn == [0xAB, 0xCD])
        #expect(dResponse.id == responderID)
        #expect(dResponse.nodes.count == 2)
        #expect(dResponse.nodes[0].id == Self.nodeID(0x11))
        #expect(dResponse.nodes[0].address == PeerAddress(host: "1.2.3.4", port: 6881))
        #expect(dResponse.nodes[1].address == PeerAddress(host: "10.0.0.1", port: 51413))
    }

    @Test("get_peers response round-trips values + token")
    func getPeersResponseValues() throws {
        let responderID = Self.nodeID(0x06)
        let peers = [
            PeerAddress(host: "8.8.8.8", port: 1234),
            PeerAddress(host: "127.0.0.1", port: 6881),
        ]
        let token = Array("tok!".utf8)
        let response = KRPCResponse(id: responderID, values: peers, token: token)
        let message = KRPCMessage.response(transactionID: [7, 7], response: response)
        let decoded = try KRPCMessage.decode(message.encoded())
        guard case let .response(_, dResponse) = decoded else { Issue.record("not response"); return }
        #expect(dResponse.id == responderID)
        #expect(dResponse.values == peers)
        #expect(dResponse.token == token)
        #expect(dResponse.nodes.isEmpty)
    }

    // MARK: - Error

    @Test("error message round-trips code + text")
    func errorMessage() throws {
        let message = KRPCMessage.error(transactionID: [0, 0], code: 201, message: "A Generic Error Ocurred")
        let decoded = try KRPCMessage.decode(message.encoded())
        guard case let .error(_, code, text) = decoded else { Issue.record("not error"); return }
        #expect(code == 201)
        #expect(text == "A Generic Error Ocurred")
    }

    // MARK: - Golden bencode shapes

    @Test("ping query encodes to the canonical KRPC bencode")
    func pingGolden() {
        // The classic BEP-5 example: ping query with id "abcdefghij0123456789", txn "aa".
        let id = DHTNodeID(bytes: Array("abcdefghij0123456789".utf8))!
        let message = KRPCMessage.query(transactionID: Array("aa".utf8), query: .ping(id: id))
        let bytes = message.encoded()
        let expected = Array("d1:ad2:id20:abcdefghij0123456789e1:q4:ping1:t2:aa1:y1:qe".utf8)
        #expect(bytes == expected)
    }

    @Test("get_peers query encodes to the canonical KRPC bencode")
    func getPeersGolden() {
        let id = DHTNodeID(bytes: Array("abcdefghij0123456789".utf8))!
        let hash = InfoHash(bytes: Array("mnopqrstuvwxyz123456".utf8))!
        let message = KRPCMessage.query(transactionID: Array("aa".utf8), query: .getPeers(id: id, infoHash: hash))
        let bytes = message.encoded()
        let expected = Array(
            "d1:ad2:id20:abcdefghij01234567899:info_hash20:mnopqrstuvwxyz123456e1:q9:get_peers1:t2:aa1:y1:qe".utf8
        )
        #expect(bytes == expected)
    }

    // MARK: - Compact codec

    @Test("compact node info is exactly 26 bytes and round-trips")
    func compactNodeRoundTrip() {
        let contact = DHTContact(id: Self.nodeID(0x33), address: PeerAddress(host: "192.168.1.50", port: 49152))
        let encoded = KRPCCodec.encodeCompactNode(contact)
        #expect(encoded?.count == 26)
        let parsed = KRPCCodec.parseCompactNodes(encoded!)
        #expect(parsed.count == 1)
        #expect(parsed[0].id == contact.id)
        #expect(parsed[0].address == contact.address)
    }

    @Test("compact peer is exactly 6 bytes and round-trips")
    func compactPeerRoundTrip() {
        let peer = PeerAddress(host: "203.0.113.7", port: 6881)
        let encoded = KRPCCodec.encodeCompactPeer(peer)
        #expect(encoded.count == 6)
        #expect(encoded == [203, 0, 113, 7, 0x1A, 0xE1])
        let parsed = KRPCCodec.parseCompactPeer(encoded)
        #expect(parsed == peer)
    }

    @Test("multiple compact nodes parse from a concatenated blob")
    func multipleCompactNodes() {
        let contacts = (0..<5).map { i in
            DHTContact(id: Self.nodeID(UInt8(i)), address: PeerAddress(host: "10.0.0.\(i)", port: UInt16(1000 + i)))
        }
        let blob = KRPCCodec.encodeCompactNodes(contacts)
        #expect(blob.count == 26 * 5)
        let parsed = KRPCCodec.parseCompactNodes(blob)
        #expect(parsed.count == 5)
        for (original, roundTripped) in zip(contacts, parsed) {
            #expect(original.id == roundTripped.id)
            #expect(original.address == roundTripped.address)
        }
    }

    @Test("a partial trailing compact record is ignored")
    func partialRecordIgnored() {
        var blob = KRPCCodec.encodeCompactNode(
            DHTContact(id: Self.nodeID(0x44), address: PeerAddress(host: "1.1.1.1", port: 53))
        )!
        blob.append(contentsOf: [0xFF, 0xFF, 0xFF])  // 3 trailing junk bytes (< 26)
        let parsed = KRPCCodec.parseCompactNodes(blob)
        #expect(parsed.count == 1)
    }

    // MARK: - Decode rejection

    @Test("a non-dictionary datagram is rejected")
    func rejectNonDict() {
        #expect(throws: KRPCDecodeError.self) {
            try KRPCMessage.decode(Array("i42e".utf8))
        }
    }

    @Test("a query with an unknown name is rejected")
    func rejectUnknownQuery() {
        let bytes = Array("d1:ad2:id20:abcdefghij0123456789e1:q7:unknown1:t2:aa1:y1:qe".utf8)
        #expect(throws: KRPCDecodeError.self) {
            try KRPCMessage.decode(bytes)
        }
    }
}
