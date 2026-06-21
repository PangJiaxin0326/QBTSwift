//
//  TrackerCoordinator.swift
//  TorrentKit — Trackers
//
//  Schedules announces across a torrent's tracker tiers, dedupes returned peers,
//  and surfaces `TrackerInfo` updates. Trackers are advisory: any one failing is
//  non-fatal. Discovered peers are delivered to a sink the torrent supervises.
//

import Foundation

/// Coordinates announces for one torrent's trackers and yields discovered peers.
actor TrackerCoordinator {
    /// A peer sink callback (the torrent's `PeerDialer` feed).
    typealias PeerSink = @Sendable ([PeerAddress]) async -> Void

    /// A flat list of announce targets with their tier, built from the metainfo.
    private struct Target {
        let url: String
        let tier: Int
        var status: TrackerStatus = .notContacted
        var message: String?
        var seeds = 0
        var leeches = 0
        var peers = 0
        var nextAnnounce: Date?
    }

    private var targets: [Target]
    private let infoHash: InfoHash
    private let peerID: PeerID
    private let port: UInt16
    private let userAgent: String
    private let key: UInt32
    private let peerSink: PeerSink

    /// A snapshot provider the torrent reads for status.
    private(set) var trackerInfos: [TrackerInfo] = []

    init(
        announceURLs: [(url: String, tier: Int)],
        infoHash: InfoHash,
        peerID: PeerID,
        port: UInt16,
        userAgent: String,
        peerSink: @escaping PeerSink
    ) {
        self.targets = announceURLs.map { Target(url: $0.url, tier: $0.tier) }
        self.infoHash = infoHash
        self.peerID = peerID
        self.port = port
        self.userAgent = userAgent
        self.key = UInt32.random(in: .min ... .max)
        self.peerSink = peerSink
        self.trackerInfos = targets.map { Self.info(from: $0) }
    }

    /// The current tracker status snapshots.
    func currentInfos() -> [TrackerInfo] { trackerInfos }

    /// Runs the announce loop until the surrounding task is cancelled.
    ///
    /// Announces every tracker once with `event=.started`, then re-announces each
    /// on its own returned interval. Errors are recorded as tracker status but
    /// never stop the loop.
    func run(left: @escaping @Sendable () async -> Int64) async {
        // Initial started announce.
        await announceAll(event: .started, left: await left())
        while !Task.isCancelled {
            // Sleep until the earliest scheduled re-announce (bounded).
            let now = Date()
            let soonest = targets.compactMap(\.nextAnnounce).min() ?? now.addingTimeInterval(60)
            let delay = max(1, soonest.timeIntervalSince(now))
            do {
                try await Task.sleep(for: .seconds(min(delay, 1800)))
            } catch {
                break  // cancelled
            }
            if Task.isCancelled { break }
            await announceDue(left: await left())
        }
    }

    /// Announces `event=.stopped` to all trackers (best-effort, fire and forget).
    func announceStopped(left: Int64) async {
        await announceAll(event: .stopped, left: left)
    }

    /// Forces an immediate re-announce of every tracker (`forceReannounce`).
    func forceAnnounce(left: Int64) async {
        await announceAll(event: .none, left: left)
    }

    // MARK: - Announce

    private func announceAll(event: AnnounceEvent, left: Int64) async {
        for index in targets.indices {
            await announce(index: index, event: event, left: left)
        }
    }

    private func announceDue(left: Int64) async {
        let now = Date()
        for index in targets.indices where (targets[index].nextAnnounce ?? now) <= now {
            await announce(index: index, event: .none, left: left)
        }
    }

    private func announce(index: Int, event: AnnounceEvent, left: Int64) async {
        let url = targets[index].url
        guard let client = Self.makeClient(url: url, userAgent: userAgent) else {
            targets[index].status = .error
            targets[index].message = "unsupported scheme"
            refreshInfos()
            return
        }
        targets[index].status = .updating
        refreshInfos()

        let request = AnnounceRequest(
            infoHash: infoHash,
            peerID: peerID,
            port: port,
            left: left,
            event: event,
            numWant: 50,
            key: key
        )
        do {
            let response = try await client.announce(request)
            if let failure = response.failure {
                targets[index].status = .error
                targets[index].message = failure
            } else {
                targets[index].status = response.warning != nil ? .warning : .working
                targets[index].message = response.warning
                targets[index].seeds = response.seeders ?? 0
                targets[index].leeches = response.leechers ?? 0
                targets[index].peers = response.peers.count
                let interval = max(response.minInterval ?? response.interval, 30)
                targets[index].nextAnnounce = Date().addingTimeInterval(TimeInterval(interval))
                if !response.peers.isEmpty {
                    await peerSink(response.peers)
                }
            }
        } catch {
            targets[index].status = .error
            targets[index].message = "\(error)"
            targets[index].nextAnnounce = Date().addingTimeInterval(120)
        }
        refreshInfos()
    }

    private static func makeClient(url: String, userAgent: String) -> TrackerClient? {
        let lower = url.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            return HTTPTrackerClient(announceURL: url, userAgent: userAgent)
        }
        if lower.hasPrefix("udp://") {
            return UDPTrackerClient(announceURL: url)
        }
        return nil
    }

    private func refreshInfos() {
        trackerInfos = targets.map { Self.info(from: $0) }
    }

    private static func info(from target: Target) -> TrackerInfo {
        TrackerInfo(
            url: target.url,
            tier: target.tier,
            status: target.status,
            message: target.message,
            seeds: target.seeds,
            leeches: target.leeches,
            peers: target.peers,
            nextAnnounce: target.nextAnnounce
        )
    }
}
