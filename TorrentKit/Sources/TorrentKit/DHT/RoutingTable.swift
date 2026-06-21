//
//  RoutingTable.swift
//  TorrentKit — DHT
//
//  A Kademlia routing table (BEP-5): the keyspace is partitioned into k-buckets
//  (k=8). The bucket spanning our own id may split as it fills, so the table keeps
//  fine resolution near us and coarse resolution far away — the classic structure
//  that makes `find_node`/`get_peers` converge in O(log n) hops.
//
//  Node liveness follows BEP-5's good/questionable/bad model: a node is *good* if
//  it has answered a query recently; *questionable* after 15 minutes of silence;
//  *bad* once it fails to answer repeatedly. When a full bucket sees a new node we
//  evict a bad node if one exists; otherwise we keep the bucket bounded by
//  dropping the new node (the on-eviction ping refinement is a later enhancement —
//  buckets never grow past k either way).
//

import Foundation

/// One node's entry in the routing table.
struct DHTNodeEntry: Sendable {
    let contact: DHTContact
    /// When we last heard a valid response from this node.
    var lastSeen: ContinuousClock.Instant
    /// Consecutive unanswered queries (a node becomes `bad` past the threshold).
    var failedQueries: Int

    enum Status: Sendable { case good, questionable, bad }

    /// Liveness per BEP-5 timing (15-minute questionable window).
    func status(now: ContinuousClock.Instant) -> Status {
        if failedQueries >= RoutingTable.maxFailuresBeforeBad { return .bad }
        if now - lastSeen > .seconds(15 * 60) { return .questionable }
        return .good
    }
}

/// A single k-bucket: up to `k` nodes covering a contiguous slice of the keyspace.
struct DHTBucket: Sendable {
    /// Inclusive low / exclusive-ish high bound of the slice, as bit prefixes. We
    /// represent the range by the depth (number of shared leading bits with our id
    /// that this bucket covers); see `RoutingTable` for how splitting works.
    var prefixLength: Int
    var entries: [DHTNodeEntry] = []
    /// True if this bucket contains our own id's slice and may therefore split.
    var coversSelf: Bool

    var isFull: Bool { entries.count >= RoutingTable.k }
}

/// The Kademlia routing table. A value type owned by the `DHTNode` actor; never
/// shared across actors, so it needs no internal synchronization.
struct RoutingTable: Sendable {
    /// Nodes per bucket (BEP-5 `k`).
    static let k = 8
    /// Failed queries before a node is considered bad and evictable.
    static let maxFailuresBeforeBad = 3

    private let selfID: DHTNodeID
    private let clock = ContinuousClock()
    /// Buckets ordered from the slice farthest from us (index 0) toward the slice
    /// containing our id (last). Only the self-covering bucket splits.
    private var buckets: [DHTBucket]

    init(selfID: DHTNodeID) {
        self.selfID = selfID
        // Start with one bucket covering the whole keyspace, which contains us.
        self.buckets = [DHTBucket(prefixLength: 0, coversSelf: true)]
    }

    /// Total nodes currently stored.
    var count: Int { buckets.reduce(0) { $0 + $1.entries.count } }

    /// Every stored contact (used by maintenance / status).
    var allContacts: [DHTContact] { buckets.flatMap { $0.entries.map(\.contact) } }

    // MARK: - Insertion

    /// Records a (possibly new) live node. Refreshes liveness if already present;
    /// otherwise inserts, splitting the self-covering bucket if it is full.
    mutating func insert(_ contact: DHTContact) {
        guard contact.id != selfID else { return }  // never store ourselves
        let now = clock.now
        let bucketIndex = bucketIndexForID(contact.id)

        // Already known? Refresh.
        if let entryIndex = buckets[bucketIndex].entries.firstIndex(where: { $0.contact.id == contact.id }) {
            buckets[bucketIndex].entries[entryIndex].lastSeen = now
            buckets[bucketIndex].entries[entryIndex].failedQueries = 0
            return
        }

        if !buckets[bucketIndex].isFull {
            buckets[bucketIndex].entries.append(DHTNodeEntry(contact: contact, lastSeen: now, failedQueries: 0))
            return
        }

        // Full bucket: replace a bad node if any.
        if let badIndex = buckets[bucketIndex].entries.firstIndex(where: { $0.status(now: now) == .bad }) {
            buckets[bucketIndex].entries[badIndex] = DHTNodeEntry(contact: contact, lastSeen: now, failedQueries: 0)
            return
        }

        // Full of good/questionable nodes. Split if this is the self-covering
        // bucket and we have not hit the resolution ceiling; otherwise drop the
        // newcomer (the bucket stays bounded at k).
        if buckets[bucketIndex].coversSelf, buckets[bucketIndex].prefixLength < DHTNodeID.bitCount - 1 {
            splitBucket(at: bucketIndex)
            insert(contact)  // retry into the now-finer buckets
        }
        // else: drop — bucket bounded at k.
    }

    /// Marks a node as having failed to answer (drives it toward `bad`).
    mutating func recordFailure(_ id: DHTNodeID) {
        let bucketIndex = bucketIndexForID(id)
        if let entryIndex = buckets[bucketIndex].entries.firstIndex(where: { $0.contact.id == id }) {
            buckets[bucketIndex].entries[entryIndex].failedQueries += 1
        }
    }

    /// Marks a node as freshly responsive (resets failure count, bumps lastSeen).
    mutating func recordSuccess(_ id: DHTNodeID) {
        let bucketIndex = bucketIndexForID(id)
        if let entryIndex = buckets[bucketIndex].entries.firstIndex(where: { $0.contact.id == id }) {
            buckets[bucketIndex].entries[entryIndex].lastSeen = clock.now
            buckets[bucketIndex].entries[entryIndex].failedQueries = 0
        }
    }

    // MARK: - Queries

    /// The `count` contacts closest (smallest XOR distance) to `target`.
    func closest(to target: DHTNodeID, count: Int = RoutingTable.k) -> [DHTContact] {
        let all = allContacts
        let sorted = all.sorted { lhs, rhs in
            lhs.id.distance(to: target) < rhs.id.distance(to: target)
        }
        return Array(sorted.prefix(count))
    }

    /// The `count` contacts closest to an info-hash (same keyspace).
    func closest(to infoHash: InfoHash, count: Int = RoutingTable.k) -> [DHTContact] {
        closest(to: DHTNodeID(infoHash: infoHash), count: count)
    }

    // MARK: - Splitting

    /// The index of the bucket whose keyspace slice contains `id`.
    ///
    /// Buckets are ordered by increasing shared-prefix depth with our id. A node
    /// that shares the first `prefixLength` bits with us but differs at the next
    /// bit lands in the bucket at that depth; the deepest bucket (the self-covering
    /// one) holds nodes sharing all `prefixLength` leading bits.
    private func bucketIndexForID(_ id: DHTNodeID) -> Int {
        // The number of leading bits shared with our id.
        let shared = sharedPrefixLength(id, selfID)
        // Find the bucket whose prefixLength <= shared and that is either the last
        // (self-covering) bucket or the one whose successor demands more shared bits.
        for index in 0..<buckets.count {
            let bucket = buckets[index]
            if bucket.coversSelf {
                // The self-covering bucket catches everything at or beyond its depth.
                return index
            }
            if shared == bucket.prefixLength {
                return index
            }
        }
        // Fallback: last bucket (shouldn't happen — the self bucket always matches).
        return buckets.count - 1
    }

    /// Splits the self-covering bucket at `index` into two: a sibling bucket for
    /// nodes that diverge from us at the next bit, and a deeper self-covering
    /// bucket for nodes that still match us there.
    private mutating func splitBucket(at index: Int) {
        let old = buckets[index]
        let depth = old.prefixLength  // bits already shared by everything in this bucket

        // Sibling: nodes sharing `depth` bits but differing at bit `depth` from us.
        var sibling = DHTBucket(prefixLength: depth, coversSelf: false)
        // Deeper self bucket: nodes sharing `depth + 1` bits with us.
        var deeper = DHTBucket(prefixLength: depth + 1, coversSelf: true)

        for entry in old.entries {
            if sharedPrefixLength(entry.contact.id, selfID) > depth {
                deeper.entries.append(entry)
            } else {
                sibling.entries.append(entry)
            }
        }

        // Replace the old bucket with [sibling, deeper] preserving the "self last"
        // ordering invariant.
        buckets.replaceSubrange(index...index, with: [sibling, deeper])
    }

    /// Number of leading bits two ids share (0...160).
    private func sharedPrefixLength(_ a: DHTNodeID, _ b: DHTNodeID) -> Int {
        for i in 0..<DHTNodeID.byteCount {
            let diff = a.bytes[i] ^ b.bytes[i]
            if diff != 0 {
                return i * 8 + diff.leadingZeroBitCount
            }
        }
        return DHTNodeID.bitCount
    }
}
