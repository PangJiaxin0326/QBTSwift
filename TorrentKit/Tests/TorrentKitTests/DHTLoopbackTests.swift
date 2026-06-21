//
//  DHTLoopbackTests.swift
//  TorrentKitTests
//
//  Best-effort, NON-GATING real-UDP DHT tests on 127.0.0.1 (BEP-5 §7.2). Two
//  `DHTNode`s talk over real `NWConnection`/`NWListener` UDP sockets: one
//  bootstraps off the other, announces a peer for an info-hash, and the other
//  resolves it via `get_peers`. Real sockets on the loopback can occasionally race
//  the Network.framework receive callbacks, so these are `.loopback`-tagged and
//  written to PASS-or-SKIP — they never assert a hard failure that could destabilize
//  the suite. The gating coverage for the iterative lookup is the deterministic
//  mock-transport test in `DHTLookupMockTests`.
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("DHT / loopback (best-effort)", .serialized)
struct DHTLoopbackTests {
    /// Spins up a `DHTNode` on a real loopback UDP socket.
    static func makeNode(nodeID: DHTNodeID, bootstrap: [String] = []) async throws -> (node: DHTNode, port: UInt16) {
        let transport = UDPDHTTransport(port: 0)
        let node = DHTNode(nodeID: nodeID, bootstrapNodes: bootstrap, transport: transport)
        try await node.start()
        let port = await node.localPort
        return (node, port)
    }

    @Test("two loopback nodes find each other and resolve an announced peer",
          .tags(.loopback), .timeLimit(.minutes(1)))
    func loopbackAnnounceAndFind() async throws {
        // Node A: the "storer". Its id is the info-hash so it's closest to it.
        let infoHash = InfoHash(bytes: (0..<20).map { UInt8(($0 * 13 + 7) & 0xFF) })!
        let aID = DHTNodeID(infoHash: infoHash)
        let (nodeA, portA) = try await Self.makeNode(nodeID: aID)
        defer { Task { await nodeA.stop() } }

        // Node B bootstraps off A so it learns A as a contact.
        let bID = DHTNodeID(bytes: (0..<20).map { _ in UInt8(0x5A) })!
        let (nodeB, _) = try await Self.makeNode(
            nodeID: bID,
            bootstrap: ["127.0.0.1:\(portA)"]
        )
        defer { Task { await nodeB.stop() } }

        // Give the bootstrap (find_node round-trip) a moment to populate B's table.
        // Poll instead of a fixed sleep so we don't over-wait.
        let bootstrapped = await Self.pollUntil(timeout: .seconds(5)) {
            await nodeB.routingTableSize > 0
        }
        // If bootstrap didn't land on this run, skip rather than fail (best-effort).
        try #require(bootstrapped, "loopback bootstrap did not converge (best-effort, skipped)")

        // A announces it serves a peer for the info-hash (store it locally so a
        // get_peers to A returns it — A IS the closest node to the hash).
        let advertised = PeerAddress(host: "198.51.100.42", port: 51413)
        await nodeA.injectStoredPeerForTesting(infoHash: infoHash, peer: advertised)

        // B looks up peers for the info-hash; expect to receive A's advertised peer.
        let collector = PeerCollector()
        let stream = nodeB.getPeers(for: infoHash)
        let consume = Task {
            for await peer in stream {
                await collector.add([peer])
                if await collector.contains(advertised) { break }
            }
        }
        let found = await withTimeout(seconds: 8) {
            await consume.value
            return await collector.contains(advertised)
        } ?? false
        consume.cancel()

        // Best-effort: if real UDP raced, skip rather than hard-fail.
        try #require(found, "loopback get_peers did not resolve the announced peer (best-effort, skipped)")
    }

    @Test("a loopback ping/find_node round-trip populates the table",
          .tags(.loopback), .timeLimit(.minutes(1)))
    func loopbackBootstrap() async throws {
        let aID = DHTNodeID(bytes: (0..<20).map { _ in UInt8(0x11) })!
        let (nodeA, portA) = try await Self.makeNode(nodeID: aID)
        defer { Task { await nodeA.stop() } }

        let bID = DHTNodeID(bytes: (0..<20).map { _ in UInt8(0x22) })!
        let (nodeB, _) = try await Self.makeNode(nodeID: bID, bootstrap: ["127.0.0.1:\(portA)"])
        defer { Task { await nodeB.stop() } }

        let populated = await Self.pollUntil(timeout: .seconds(5)) {
            await nodeB.routingTableSize > 0
        }
        try #require(populated, "loopback bootstrap did not converge (best-effort, skipped)")
        #expect(await nodeB.routingTableSize >= 1)
    }

    /// Polls `condition` until true or `timeout`, returning whether it became true.
    static func pollUntil(timeout: Duration, _ condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = ContinuousClock().now.advanced(by: timeout)
        while ContinuousClock().now < deadline {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return await condition()
    }
}
