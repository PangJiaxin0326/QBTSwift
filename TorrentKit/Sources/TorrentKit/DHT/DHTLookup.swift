//
//  DHTLookup.swift
//  TorrentKit — DHT
//
//  The iterative Kademlia `get_peers` lookup (BEP-5). Starting from the closest
//  nodes we already know, we query α≈3 of them in parallel for the target
//  info-hash, fold their returned `nodes` back into the candidate set, and recurse
//  toward ever-closer nodes — yielding any `values` (peers) the moment they arrive.
//  The lookup terminates when the closest-known set stops improving (convergence),
//  when every reachable candidate has been queried, or on cancellation/timeout.
//
//  The lookup is transport-agnostic: it is handed a `query` closure that performs
//  one `get_peers` round-trip to a contact. `DHTNode` supplies the real one (over
//  KRPC/UDP) and tests supply a mock over the in-memory cloud.
//

import Foundation

/// The outcome of one `get_peers` query to a single node.
struct GetPeersResult: Sendable {
    /// Peers the node had stored for the info-hash (compact `values`).
    let peers: [PeerAddress]
    /// Closer nodes the node returned (compact `nodes`).
    let nodes: [DHTContact]
    /// The write token, for a follow-up `announce_peer`.
    let token: [UInt8]?
}

/// Runs one iterative `get_peers` lookup for `infoHash`.
///
/// - Parameters:
///   - infoHash: the target.
///   - seeds: the closest contacts we already know (from the routing table).
///   - alpha: parallelism (BEP-5 suggests 3).
///   - resultCap: stop once at least this many *closest* nodes have been queried
///     and the frontier has converged (k is the natural value).
///   - query: performs one `get_peers` round-trip; returns `nil` on timeout/error.
///   - onPeers: called with newly-discovered peers as they arrive (incremental).
///   - onToken: called with `(contact, token)` for nodes that returned a token, so
///     the caller can `announce_peer` to them.
struct DHTLookup {
    let infoHash: InfoHash
    let target: DHTNodeID
    let alpha: Int
    let resultCap: Int

    init(infoHash: InfoHash, alpha: Int = 3, resultCap: Int = RoutingTable.k) {
        self.infoHash = infoHash
        self.target = DHTNodeID(infoHash: infoHash)
        self.alpha = alpha
        self.resultCap = resultCap
    }

    /// Drives the lookup to convergence. Cancellation-safe: respects
    /// `Task.isCancelled` between rounds and never leaks child tasks (each round's
    /// task group is fully awaited before the next begins).
    func run(
        seeds: [DHTContact],
        query: @escaping @Sendable (DHTContact) async -> GetPeersResult?,
        onPeers: @escaping @Sendable ([PeerAddress]) async -> Void,
        onToken: @escaping @Sendable (DHTContact, [UInt8]) async -> Void
    ) async {
        // Candidate frontier, deduplicated by node id, ordered by distance to target.
        var candidates: [DHTNodeID: DHTContact] = [:]
        var queried: Set<DHTNodeID> = []
        var seenPeers: Set<PeerAddress> = []

        for seed in seeds { candidates[seed.id] = seed }

        // Track the best (closest) distance seen, to detect convergence: if a full
        // round of the α-closest unqueried nodes fails to improve the closest set,
        // we have converged.
        while !Task.isCancelled {
            // Pick the α closest unqueried candidates.
            let unqueried = candidates.values
                .filter { !queried.contains($0.id) }
                .sorted { $0.id.distance(to: target) < $1.id.distance(to: target) }

            if unqueried.isEmpty { break }

            let batch = Array(unqueried.prefix(alpha))
            for contact in batch { queried.insert(contact.id) }

            // Query the batch in parallel; collect results.
            var roundResults: [GetPeersResult] = []
            await withTaskGroup(of: (DHTContact, GetPeersResult?).self) { group in
                for contact in batch {
                    group.addTask { (contact, await query(contact)) }
                }
                for await (contact, result) in group {
                    guard let result else { continue }
                    roundResults.append(result)
                    if let token = result.token, !token.isEmpty {
                        await onToken(contact, token)
                    }
                }
            }

            if Task.isCancelled { break }

            // Fold results: yield new peers, absorb new candidate nodes.
            var freshPeers: [PeerAddress] = []
            for result in roundResults {
                for peer in result.peers where !seenPeers.contains(peer) {
                    seenPeers.insert(peer)
                    freshPeers.append(peer)
                }
                for node in result.nodes where candidates[node.id] == nil {
                    candidates[node.id] = node
                }
            }
            if !freshPeers.isEmpty {
                await onPeers(freshPeers)
            }

            // Convergence: if we've already queried at least `resultCap` of the
            // closest nodes and no unqueried candidate is closer than the farthest
            // already-queried node among the closest set, stop.
            if converged(candidates: candidates, queried: queried) {
                break
            }
        }
    }

    /// True once the `resultCap` closest known nodes have all been queried — i.e.
    /// the frontier can no longer move closer.
    private func converged(candidates: [DHTNodeID: DHTContact], queried: Set<DHTNodeID>) -> Bool {
        let closest = candidates.values
            .sorted { $0.id.distance(to: target) < $1.id.distance(to: target) }
            .prefix(resultCap)
        guard closest.count >= 1 else { return true }
        return closest.allSatisfy { queried.contains($0.id) }
    }
}
