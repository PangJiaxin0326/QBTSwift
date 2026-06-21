//
//  PeerDialer.swift
//  TorrentKit — Session
//
//  Consumes discovered peer addresses and dials outbound connections, respecting
//  the per-torrent connection cap and `connectionSpeed`. This is the injection
//  seam: trackers (Slice B) and DHT (Slice C) both feed peers here via `offer`.
//

import Foundation

/// An async queue of peer addresses to dial, deduplicated by endpoint.
///
/// `ManagedTorrent` owns a dialer and pushes peers via ``offer(_:)`` (from the
/// tracker coordinator, the injected self-test peer, and—in Slice C—DHT). The
/// dialer task pulls addresses and asks the torrent to connect, bounded by the
/// connection cap which the torrent enforces.
actor PeerDialer {
    private var pending: [PeerAddress] = []
    private var seen: Set<PeerAddress> = []
    private var waiter: CheckedContinuation<Void, Never>?
    private var finished = false

    /// Offers new peer addresses; ignores duplicates already seen.
    func offer(_ addresses: [PeerAddress]) {
        var added = false
        for address in addresses where !seen.contains(address) {
            seen.insert(address)
            pending.append(address)
            added = true
        }
        if added { signal() }
    }

    /// Pulls the next batch of up to `max` addresses, suspending until some are
    /// available or the dialer is finished (returns empty when finished).
    func next(max: Int) async -> [PeerAddress] {
        while pending.isEmpty && !finished {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                waiter = continuation
            }
        }
        guard !pending.isEmpty else { return [] }
        let count = Swift.min(max, pending.count)
        let batch = Array(pending.prefix(count))
        pending.removeFirst(count)
        return batch
    }

    /// Marks the dialer finished; any waiting `next` returns empty.
    func finish() {
        finished = true
        signal()
    }

    /// Forgets a peer so it can be re-offered later (e.g. after a failed dial).
    func forget(_ address: PeerAddress) {
        seen.remove(address)
    }

    private func signal() {
        if let waiter {
            self.waiter = nil
            waiter.resume()
        }
    }
}
