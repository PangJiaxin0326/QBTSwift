//
//  DHTRoutingTableTests.swift
//  TorrentKitTests
//
//  Offline routing-table + distance tests (BEP-5): XOR distance ordering, bucket
//  index helpers, insert/closest-k correctness, bucket splitting around our id, and
//  the k-bound (buckets never grow past k). Deterministic, no sockets.
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("DHT / routing table")
struct DHTRoutingTableTests {
    /// Builds a node id from a single trailing-byte pattern for predictable distances.
    static func id(_ bytes: [UInt8]) -> DHTNodeID {
        var full = [UInt8](repeating: 0, count: 20)
        for (i, b) in bytes.enumerated() where i < 20 { full[i] = b }
        return DHTNodeID(bytes: full)!
    }

    // MARK: - Distance

    @Test("XOR distance to self is zero and is symmetric")
    func distanceBasics() {
        let a = Self.id([0x12, 0x34])
        let b = Self.id([0xAB, 0xCD])
        #expect(a.distance(to: a) == DHTDistance(bytes: [UInt8](repeating: 0, count: 20)))
        #expect(a.distance(to: b) == b.distance(to: a))
    }

    @Test("distance ordering matches numeric XOR magnitude")
    func distanceOrdering() {
        let target = Self.id([0x00])
        let near = Self.id([0x00, 0x01])    // XOR distance 1
        let mid = Self.id([0x00, 0xFF])     // XOR distance 255
        let far = Self.id([0x01, 0x00])     // XOR distance 256
        #expect(near.distance(to: target) < mid.distance(to: target))
        #expect(mid.distance(to: target) < far.distance(to: target))
    }

    @Test("bucketIndex reflects the most-significant differing bit")
    func bucketIndex() {
        let me = Self.id([0x00])
        // Differ only in the lowest bit of byte 0 -> MSB difference is bit 7 from top
        // -> index = 159 - 7 = 152.
        let other = Self.id([0x01])
        #expect(me.bucketIndex(comparedTo: other) == 152)
        // Differ in the top bit of byte 0 -> bit 0 from top -> index 159.
        let topBit = Self.id([0x80])
        #expect(me.bucketIndex(comparedTo: topBit) == 159)
        // Identical -> -1.
        #expect(me.bucketIndex(comparedTo: me) == -1)
    }

    // MARK: - Insert + closest

    @Test("inserting nodes stores them and excludes ourselves")
    func insertExcludesSelf() {
        let selfID = Self.id([0xAA])
        var table = RoutingTable(selfID: selfID)
        table.insert(DHTContact(id: selfID, address: PeerAddress(host: "1.1.1.1", port: 1)))  // ignored
        table.insert(DHTContact(id: Self.id([0xBB]), address: PeerAddress(host: "2.2.2.2", port: 2)))
        #expect(table.count == 1)
    }

    @Test("closest returns the k nearest contacts in distance order")
    func closestOrdering() {
        let selfID = Self.id([0x00])
        var table = RoutingTable(selfID: selfID)
        // Insert nodes at varied distances from a target.
        let target = Self.id([0x40])
        let ids: [[UInt8]] = [[0x40, 0x01], [0x41], [0x50], [0x7F], [0xC0], [0x40, 0xFF], [0x42]]
        for (i, raw) in ids.enumerated() {
            table.insert(DHTContact(id: Self.id(raw), address: PeerAddress(host: "10.0.0.\(i)", port: UInt16(i))))
        }
        let closest = table.closest(to: target, count: 3)
        #expect(closest.count == 3)
        // Verify strictly increasing distance.
        let distances = closest.map { $0.id.distance(to: target) }
        #expect(distances[0] < distances[1])
        #expect(distances[1] < distances[2])
        // The very closest should be 0x4001 (distance 1 from 0x40).
        #expect(closest[0].id == Self.id([0x40, 0x01]))
    }

    @Test("closest(to: infoHash) uses the same keyspace")
    func closestInfoHash() {
        let selfID = Self.id([0x00])
        var table = RoutingTable(selfID: selfID)
        let hashBytes = (0..<20).map { UInt8($0) }
        let infoHash = InfoHash(bytes: hashBytes)!
        // A node whose id equals the info-hash is distance 0 — the closest possible.
        table.insert(DHTContact(id: DHTNodeID(bytes: hashBytes)!, address: PeerAddress(host: "5.5.5.5", port: 5)))
        table.insert(DHTContact(id: Self.id([0xFF, 0xFF]), address: PeerAddress(host: "6.6.6.6", port: 6)))
        let closest = table.closest(to: infoHash, count: 1)
        #expect(closest.count == 1)
        #expect(closest[0].address == PeerAddress(host: "5.5.5.5", port: 5))
    }

    // MARK: - Bucket bound + split

    @Test("a bucket never grows past k even with many distant nodes")
    func bucketBoundedAtK() {
        let selfID = Self.id([0x00])
        var table = RoutingTable(selfID: selfID)
        // Insert 50 nodes that all share zero leading bits with us (top bit set):
        // they all land in the same far bucket and cannot trigger a self-split.
        for i in 0..<50 {
            let id = Self.id([0x80, UInt8(i), UInt8(i)])
            table.insert(DHTContact(id: id, address: PeerAddress(host: "10.1.\(i / 256).\(i % 256)", port: UInt16(1000 + i))))
        }
        // The far bucket is capped at k=8; the table may hold a few more across
        // other buckets but the single far bucket can't exceed k.
        #expect(table.count <= RoutingTable.k)
    }

    @Test("the self-covering bucket splits to admit close nodes")
    func selfBucketSplits() {
        let selfID = Self.id([0x00])
        var table = RoutingTable(selfID: selfID)
        // Insert > k nodes very close to us (sharing many leading bits), forcing the
        // self-covering bucket to split so they're all retained.
        for i in 1...20 {
            // Vary only the second byte -> all share the top byte (0x00). i starts at
            // 1 because [0x00, 0x00] is our own id (never stored).
            let id = Self.id([0x00, UInt8(i)])
            table.insert(DHTContact(id: id, address: PeerAddress(host: "127.0.0.\(i)", port: UInt16(i))))
        }
        // After splitting, we should retain well more than a single bucket's worth.
        #expect(table.count > RoutingTable.k)
        // And the closest query to ourselves should surface the nearest of them: the
        // node with the smallest second byte (0x01, since 0x00 is us).
        let closest = table.closest(to: selfID, count: RoutingTable.k)
        #expect(closest.count == RoutingTable.k)
        #expect(closest[0].id == Self.id([0x00, 0x01]))
    }

    @Test("re-inserting a known node refreshes rather than duplicates")
    func reinsertRefreshes() {
        let selfID = Self.id([0x00])
        var table = RoutingTable(selfID: selfID)
        let id = Self.id([0x10])
        table.insert(DHTContact(id: id, address: PeerAddress(host: "1.2.3.4", port: 80)))
        table.insert(DHTContact(id: id, address: PeerAddress(host: "1.2.3.4", port: 80)))
        #expect(table.count == 1)
    }
}
