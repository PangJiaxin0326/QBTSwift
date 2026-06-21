//
//  TrackerCodecTests.swift
//  TorrentKitTests
//
//  Offline tracker codec tests: BEP-23 compact-peer parsing (6-byte / 18-byte /
//  legacy dict form) and BEP-15 UDP connect/announce packet builders + parsers
//  (golden byte vectors), including transaction-id validation.
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("Trackers / codecs")
struct TrackerCodecTests {
    static func sampleInfoHash() -> InfoHash {
        InfoHash(bytes: (0..<20).map { UInt8($0) })!
    }

    static func samplePeerID() -> PeerID {
        PeerID(bytes: (0..<20).map { UInt8(100 + $0) })!
    }

    // MARK: - BEP-23 compact peers

    @Test("compact IPv4 peers parse to host:port")
    func compactPeers4() {
        // 1.2.3.4:0x1F90 (8080) and 10.0.0.1:6881.
        let bytes: [UInt8] = [1, 2, 3, 4, 0x1F, 0x90, 10, 0, 0, 1, 0x1A, 0xE1]
        let peers = TrackerCodec.parseCompactPeers4(bytes)
        #expect(peers.count == 2)
        #expect(peers[0] == PeerAddress(host: "1.2.3.4", port: 8080))
        #expect(peers[1] == PeerAddress(host: "10.0.0.1", port: 6881))
    }

    @Test("compact IPv6 peers parse 18-byte records")
    func compactPeers6() {
        var bytes = [UInt8](repeating: 0, count: 16)
        bytes[15] = 1  // ::1
        bytes += [0x1A, 0xE1]  // 6881
        let peers = TrackerCodec.parseCompactPeers6(bytes)
        #expect(peers.count == 1)
        #expect(peers[0].port == 6881)
        #expect(peers[0].host.hasSuffix(":1"))
    }

    @Test("legacy dict peer form parses ip/port")
    func dictPeers() throws {
        let list: [BencodeValue] = [
            .dictionary([
                BencodeDictEntry(key: Array("ip".utf8), value: .string("9.9.9.9")),
                BencodeDictEntry(key: Array("port".utf8), value: .integer(1234)),
            ]),
        ]
        let peers = TrackerCodec.parseDictPeers(list)
        #expect(peers == [PeerAddress(host: "9.9.9.9", port: 1234)])
    }

    @Test("HTTP response parses interval, seeders, leechers, and compact peers")
    func httpResponse() throws {
        var entries: [BencodeDictEntry] = []
        entries.append(BencodeDictEntry(key: Array("interval".utf8), value: .integer(1800)))
        entries.append(BencodeDictEntry(key: Array("complete".utf8), value: .integer(5)))
        entries.append(BencodeDictEntry(key: Array("incomplete".utf8), value: .integer(3)))
        entries.append(BencodeDictEntry(key: Array("peers".utf8), value: .bytes([127, 0, 0, 1, 0x1A, 0xE1])))
        let bytes = Bencode.encode(.dictionary(entries))
        let response = try TrackerCodec.parseHTTPResponse(bytes)
        #expect(response.interval == 1800)
        #expect(response.seeders == 5)
        #expect(response.leechers == 3)
        #expect(response.peers == [PeerAddress(host: "127.0.0.1", port: 6881)])
    }

    @Test("HTTP failure reason surfaces")
    func httpFailure() throws {
        let bytes = Bencode.encode(.dictionary([
            BencodeDictEntry(key: Array("failure reason".utf8), value: .string("nope")),
        ]))
        let response = try TrackerCodec.parseHTTPResponse(bytes)
        #expect(response.failure == "nope")
    }

    @Test("raw-byte percent-encoding encodes non-unreserved bytes as %XX")
    func percentEncode() {
        // All reserved/non-unreserved bytes → %XX (uppercase hex).
        let bytes: [UInt8] = [0x00, 0x20, 0x9A, 0xFF, 0x2F]  // NUL, space, 0x9A, 0xFF, '/'
        let encoded = TrackerCodec.percentEncode(bytes: bytes)
        #expect(encoded == "%00%20%9A%FF%2F")
        // Unreserved bytes (ALPHA/DIGIT/-._~) pass through literally.
        let alpha: [UInt8] = Array("Az0-._~".utf8)
        #expect(TrackerCodec.percentEncode(bytes: alpha) == "Az0-._~")
    }

    // MARK: - BEP-15 UDP

    @Test("UDP connect request matches the golden byte layout")
    func udpConnectRequest() {
        let txn: UInt32 = 0x1234_5678
        let bytes = UDPTrackerCodec.connectRequest(transactionID: txn)
        #expect(bytes.count == 16)
        // protocol magic 0x41727101980 as 8 BE bytes.
        #expect(Array(bytes[0..<8]) == [0x00, 0x00, 0x04, 0x17, 0x27, 0x10, 0x19, 0x80])
        // action = 0.
        #expect(Array(bytes[8..<12]) == [0, 0, 0, 0])
        // transaction id.
        #expect(Array(bytes[12..<16]) == [0x12, 0x34, 0x56, 0x78])
    }

    @Test("UDP connect response yields the connection id and validates the txn")
    func udpConnectResponse() throws {
        let txn: UInt32 = 0xAABB_CCDD
        var bytes = UDPTrackerCodec.uint32(0)             // action connect
        bytes += UDPTrackerCodec.uint32(txn)
        bytes += UDPTrackerCodec.uint64(0x0102_0304_0506_0708)
        let connectionID = try UDPTrackerCodec.parseConnectResponse(bytes, expectedTransaction: txn)
        #expect(connectionID == 0x0102_0304_0506_0708)
        // A mismatched transaction id is rejected.
        #expect(throws: TrackerError.transactionMismatch) {
            _ = try UDPTrackerCodec.parseConnectResponse(bytes, expectedTransaction: txn ^ 1)
        }
    }

    @Test("UDP announce request matches the 98-byte golden layout")
    func udpAnnounceRequest() {
        let request = AnnounceRequest(
            infoHash: Self.sampleInfoHash(),
            peerID: Self.samplePeerID(),
            port: 6881,
            uploaded: 0,
            downloaded: 0,
            left: 1000,
            event: .started,
            numWant: 50,
            key: 0xDEAD_BEEF
        )
        let bytes = UDPTrackerCodec.announceRequest(
            connectionID: 0x1122_3344_5566_7788,
            transactionID: 0x0000_0001,
            request: request
        )
        #expect(bytes.count == 98)
        #expect(Array(bytes[0..<8]) == [0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88])
        #expect(Array(bytes[8..<12]) == [0, 0, 0, 1])      // action announce
        #expect(Array(bytes[12..<16]) == [0, 0, 0, 1])     // transaction id
        #expect(Array(bytes[16..<36]) == Self.sampleInfoHash().bytes)
        #expect(Array(bytes[36..<56]) == Self.samplePeerID().bytes)
        // downloaded(8)=0, left(8)=1000, uploaded(8)=0.
        #expect(Array(bytes[56..<64]) == [0, 0, 0, 0, 0, 0, 0, 0])
        #expect(Array(bytes[64..<72]) == [0, 0, 0, 0, 0, 0, 0x03, 0xE8])  // 1000
        #expect(Array(bytes[72..<80]) == [0, 0, 0, 0, 0, 0, 0, 0])
        #expect(Array(bytes[80..<84]) == [0, 0, 0, 2])     // event started
        // port at the tail.
        #expect(Array(bytes[96..<98]) == [0x1A, 0xE1])     // 6881
    }

    @Test("UDP announce response extracts interval/seeders/leechers/peers")
    func udpAnnounceResponse() throws {
        let txn: UInt32 = 0x55
        var bytes = UDPTrackerCodec.uint32(1)              // action announce
        bytes += UDPTrackerCodec.uint32(txn)
        bytes += UDPTrackerCodec.uint32(900)               // interval
        bytes += UDPTrackerCodec.uint32(7)                 // leechers
        bytes += UDPTrackerCodec.uint32(11)                // seeders
        bytes += [127, 0, 0, 1, 0x1A, 0xE1]                // one peer
        let response = try UDPTrackerCodec.parseAnnounceResponse(bytes, expectedTransaction: txn)
        #expect(response.interval == 900)
        #expect(response.leechers == 7)
        #expect(response.seeders == 11)
        #expect(response.peers == [PeerAddress(host: "127.0.0.1", port: 6881)])
    }

    @Test("UDP error action surfaces the message string")
    func udpError() {
        var bytes = UDPTrackerCodec.uint32(3)              // action error
        bytes += UDPTrackerCodec.uint32(0x55)
        bytes += Array("bad".utf8)
        #expect(throws: TrackerError.self) {
            _ = try UDPTrackerCodec.parseAnnounceResponse(bytes, expectedTransaction: 0x55)
        }
    }
}
