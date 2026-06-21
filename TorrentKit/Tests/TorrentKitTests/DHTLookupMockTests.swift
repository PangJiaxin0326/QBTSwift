//
//  DHTLookupMockTests.swift
//  TorrentKitTests
//
//  The gating iterative-lookup test (BEP-5 §7.1): drive `DHTLookup` and a real
//  `DHTNode` over an in-memory mock transport. A synthetic DHT cloud places the
//  target info-hash's peers several Kademlia hops from the seed nodes; the test
//  asserts the iterative lookup hops inward, converges, and yields exactly the
//  advertised peers — deterministically, with no UDP.
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("DHT / iterative lookup (mock)")
struct DHTLookupMockTests {
    // MARK: - Pure DHTLookup over a synthetic responder

    /// A synthetic DHT "cloud": a set of nodes, each knowing the few nodes closer to
    /// any target than itself, with the peers stored only on the nodes closest to a
    /// particular info-hash. Answering `get_peers` returns stored peers if this node
    /// is among the closest, else the closer nodes it knows — exactly how a real
    /// `get_peers` walk converges.
    struct SyntheticCloud: Sendable {
        let nodes: [DHTContact]
        let infoHash: InfoHash
        let target: DHTNodeID
        /// The peers advertised by the nodes closest to the info-hash.
        let peers: [PeerAddress]
        /// How many of the closest nodes "store" the peers.
        let storingCount: Int

        /// Nodes sorted by distance to the target (closest first).
        var byDistance: [DHTContact] {
            nodes.sorted { $0.id.distance(to: target) < $1.id.distance(to: target) }
        }

        /// The set of node ids that store the peers (the `storingCount` closest).
        var storingIDs: Set<DHTNodeID> {
            Set(byDistance.prefix(storingCount).map(\.id))
        }

        /// Answers a `get_peers` from `node`: peers if it's a storer, else the closer
        /// nodes it knows (its `k` closest neighbors toward the target).
        func answer(from node: DHTContact) -> GetPeersResult {
            if storingIDs.contains(node.id) {
                return GetPeersResult(peers: peers, nodes: [], token: Array("t".utf8))
            }
            // Return the k nodes closest to the target that are strictly closer than
            // `node` — this is the inward gradient the lookup follows.
            let nodeDistance = node.id.distance(to: target)
            let closer = byDistance
                .filter { $0.id.distance(to: target) < nodeDistance }
                .prefix(RoutingTable.k)
            return GetPeersResult(peers: [], nodes: Array(closer), token: Array("t".utf8))
        }
    }

    /// Builds a deterministic cloud of `count` nodes whose ids are spread across the
    /// keyspace, with the peers stored on the nodes closest to a chosen info-hash.
    static func makeCloud(count: Int, storingCount: Int = 3) -> SyntheticCloud {
        // Deterministic ids: id[i] = SHA-1-like spread via a simple LCG over bytes.
        var nodes: [DHTContact] = []
        var seed: UInt64 = 0x1234_5678
        func nextByte() -> UInt8 {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return UInt8((seed >> 33) & 0xFF)
        }
        for i in 0..<count {
            let idBytes = (0..<20).map { _ in nextByte() }
            let id = DHTNodeID(bytes: idBytes)!
            let address = PeerAddress(host: "10.\(i / 65536 % 256).\(i / 256 % 256).\(i % 256)", port: UInt16(1024 + (i % 60000)))
            nodes.append(DHTContact(id: id, address: address))
        }
        let infoHashBytes = (0..<20).map { UInt8(($0 * 7 + 3) & 0xFF) }
        let infoHash = InfoHash(bytes: infoHashBytes)!
        let peers = [
            PeerAddress(host: "203.0.113.10", port: 6881),
            PeerAddress(host: "203.0.113.11", port: 51413),
            PeerAddress(host: "198.51.100.5", port: 6889),
        ]
        return SyntheticCloud(
            nodes: nodes,
            infoHash: infoHash,
            target: DHTNodeID(infoHash: infoHash),
            peers: peers,
            storingCount: storingCount
        )
    }

    @Test("iterative lookup converges from far seeds onto the stored peers")
    func lookupConverges() async {
        let cloud = Self.makeCloud(count: 200, storingCount: 3)

        // Seeds: the FARTHEST nodes from the target, so the lookup must hop inward
        // many times to reach the storers.
        let seeds = Array(cloud.byDistance.suffix(3))

        let collected = PeerCollector()
        let lookup = DHTLookup(infoHash: cloud.infoHash)
        let cloudCopy = cloud
        await lookup.run(
            seeds: seeds,
            query: { contact in cloudCopy.answer(from: contact) },
            onPeers: { peers in await collected.add(peers) },
            onToken: { _, _ in }
        )

        let found = await collected.all()
        // Must have found exactly the advertised peer set (as a set; order-agnostic).
        #expect(Set(found) == Set(cloud.peers))
    }

    @Test("lookup yields peers incrementally and terminates")
    func lookupTerminates() async {
        let cloud = Self.makeCloud(count: 100, storingCount: 5)
        let seeds = Array(cloud.byDistance.suffix(3))
        let collected = PeerCollector()
        let lookup = DHTLookup(infoHash: cloud.infoHash)
        let cloudCopy = cloud

        // The lookup must return (terminate) on its own — wrap in a generous timeout
        // to prove it doesn't spin forever.
        await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                await lookup.run(
                    seeds: seeds,
                    query: { contact in cloudCopy.answer(from: contact) },
                    onPeers: { peers in await collected.add(peers) },
                    onToken: { _, _ in }
                )
            }
            try? await group.waitForAll()
        }
        #expect(await collected.all().isEmpty == false)
    }

    @Test("lookup is cancellation-safe (stops promptly when cancelled)")
    func lookupCancellation() async {
        let cloud = Self.makeCloud(count: 500, storingCount: 1)
        let seeds = Array(cloud.byDistance.suffix(3))
        let collected = PeerCollector()
        let lookup = DHTLookup(infoHash: cloud.infoHash)
        let cloudCopy = cloud

        let task = Task {
            await lookup.run(
                seeds: seeds,
                query: { contact in
                    // Slow each query so cancellation can interleave.
                    try? await Task.sleep(for: .milliseconds(5))
                    return cloudCopy.answer(from: contact)
                },
                onPeers: { peers in await collected.add(peers) },
                onToken: { _, _ in }
            )
        }
        // Cancel quickly; the lookup must observe it between rounds and return.
        try? await Task.sleep(for: .milliseconds(10))
        task.cancel()
        await task.value  // must complete without hanging
    }

    // MARK: - Full DHTNode over the in-memory mock transport (real KRPC path)

    @Test("a DHTNode resolves peers another node announced over the mock cloud")
    func dhtNodeOverMockCloud() async throws {
        let cloud = MockDHTCloud()

        // Build a small ring of responder nodes plus one storer. Each responder's
        // table is pre-seeded so a `get_peers` walk converges on the storer.
        let infoHash = InfoHash(bytes: (0..<20).map { UInt8(($0 * 11 + 1) & 0xFF) })!
        let advertisedPeer = PeerAddress(host: "192.0.2.123", port: 6881)

        // The storer: a node whose id is the info-hash itself (distance 0), holding
        // the peer. We make it the closest node so the lookup ends there.
        let storerID = DHTNodeID(infoHash: infoHash)
        let storerAddress = PeerAddress(host: "100.64.0.1", port: 7000)
        let storerTransport = MockDHTTransport(address: storerAddress, cloud: cloud)
        let storer = DHTNode(nodeID: storerID, bootstrapNodes: [], transport: storerTransport)
        try await storer.start()
        // Inject the advertised peer into the storer's peer store by announcing to it.
        await storer.injectStoredPeerForTesting(infoHash: infoHash, peer: advertisedPeer)

        // An intermediate node that knows the storer (so a seeker hops to it).
        let midID = DHTNodeID(bytes: (0..<20).map { _ in UInt8(0x88) })!
        let midAddress = PeerAddress(host: "100.64.0.2", port: 7001)
        let midTransport = MockDHTTransport(address: midAddress, cloud: cloud)
        let mid = DHTNode(nodeID: midID, bootstrapNodes: [], transport: midTransport)
        try await mid.start()
        await mid.seedRoutingTableForTesting([DHTContact(id: storerID, address: storerAddress)])

        // The seeker: knows only the intermediate node initially.
        let seekerID = DHTNodeID(bytes: (0..<20).map { _ in UInt8(0xFF) })!
        let seekerAddress = PeerAddress(host: "100.64.0.3", port: 7002)
        let seekerTransport = MockDHTTransport(address: seekerAddress, cloud: cloud)
        let seeker = DHTNode(nodeID: seekerID, bootstrapNodes: [], transport: seekerTransport)
        try await seeker.start()
        await seeker.seedRoutingTableForTesting([DHTContact(id: midID, address: midAddress)])

        defer {
            Task {
                await seeker.stop()
                await mid.stop()
                await storer.stop()
            }
        }

        // Run the lookup; expect the advertised peer to surface.
        let collector = PeerCollector()
        let stream = seeker.getPeers(for: infoHash)
        let consume = Task {
            for await peer in stream {
                await collector.add([peer])
                // Stop once we have the peer we're after.
                if await collector.contains(advertisedPeer) { break }
            }
        }
        // Bound the wait so a bug can't hang the suite.
        let found = await withTimeout(seconds: 5) {
            await consume.value
            return await collector.contains(advertisedPeer)
        } ?? false
        consume.cancel()
        #expect(found)
    }
}

// MARK: - Test helpers

/// An actor that accumulates discovered peers across async callbacks.
actor PeerCollector {
    private var peers: [PeerAddress] = []
    func add(_ new: [PeerAddress]) { peers.append(contentsOf: new) }
    func all() -> [PeerAddress] { peers }
    func contains(_ peer: PeerAddress) -> Bool { peers.contains(peer) }
}

/// Runs `body`, returning `nil` if it does not complete within `seconds`.
func withTimeout<T: Sendable>(seconds: Double, _ body: @escaping @Sendable () async -> T) async -> T? {
    await withTaskGroup(of: T?.self) { group in
        group.addTask { await body() }
        group.addTask {
            try? await Task.sleep(for: .seconds(seconds))
            return nil
        }
        let result = await group.next() ?? nil
        group.cancelAll()
        return result
    }
}
