import Foundation
import Testing
import TorrentKit
@testable import QBTSwift

/// Pure-function tests for `TorrentKitMapping`, mirroring the behaviors the
/// deleted `LibtorrentEventMapper` tests covered: identity, state derivation,
/// forced/paused/stalled distinctions, ETA, ratio, queue (1-based), files, peers,
/// trackers, resume data, and the session-settings mapping.
struct TorrentKitMappingTests {
    // MARK: - Helpers

    private static let exampleHash = InfoHash(hex: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")!

    private func makeStatus(
        name: String = "Example",
        infoHash: InfoHash = TorrentKitMappingTests.exampleHash,
        progress: Double = 0,
        downloadRate: Int64 = 0,
        uploadRate: Int64 = 0,
        totalDone: Int64 = 0,
        totalWanted: Int64 = 0,
        numPeers: Int = 0,
        numSeeds: Int = 0,
        state: TorrentRunState = .downloading,
        isSeed: Bool = false,
        hasMetadata: Bool = true,
        isPaused: Bool = false,
        isAutoManaged: Bool = true,
        isForcedStart: Bool = false,
        queuePosition: Int = 0,
        pieceCount: Int = 0,
        availablePieces: Int = 0,
        distributedCopies: Double = 0,
        savePath: String = "",
        files: [FileEntry] = [],
        peers: [PeerInfo] = [],
        trackers: [TorrentKit.TrackerInfo] = [],
        downloadLimit: Int = 0,
        uploadLimit: Int = 0,
        ratio: Double = 0,
        resumeData: Data? = nil
    ) -> TorrentStatus {
        TorrentStatus(
            name: name,
            infoHash: infoHash,
            progress: progress,
            downloadRate: downloadRate,
            uploadRate: uploadRate,
            totalDone: totalDone,
            totalWanted: totalWanted,
            numPeers: numPeers,
            numSeeds: numSeeds,
            state: state,
            isSeed: isSeed,
            hasMetadata: hasMetadata,
            isPaused: isPaused,
            isAutoManaged: isAutoManaged,
            isForcedStart: isForcedStart,
            queuePosition: queuePosition,
            availablePieces: availablePieces,
            distributedCopies: distributedCopies,
            savePath: savePath,
            pieceCount: pieceCount,
            files: files,
            downloadLimit: downloadLimit,
            uploadLimit: uploadLimit,
            maxConnections: 0,
            trackers: trackers,
            peers: peers,
            ratio: ratio,
            uploadedBytes: 0,
            downloadedBytes: 0,
            resumeData: resumeData
        )
    }

    // MARK: - Identity

    @Test func torrentIDRoundTripsThroughInfoHash() {
        let hash = TorrentKitMappingTests.exampleHash
        let id = TorrentKitMapping.torrentID(from: hash)

        #expect(id.rawValue == "btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        #expect(TorrentKitMapping.infoHash(from: id) == hash)
    }

    @Test func infoHashAcceptsBareHexIdentifier() {
        let id = TorrentID(rawValue: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        #expect(TorrentKitMapping.infoHash(from: id) == TorrentKitMappingTests.exampleHash)
    }

    @Test func infoHashRejectsNonHexIdentifier() {
        let id = TorrentID(rawValue: "file:/tmp/foo.torrent")
        #expect(TorrentKitMapping.infoHash(from: id) == nil)
    }

    // MARK: - State derivation

    @Test func zeroRateDownloadingMapsToStalled() {
        let status = makeStatus(progress: 0.5, totalDone: 500, totalWanted: 1_000, state: .downloading)
        let snapshot = TorrentKitMapping.snapshot(from: status)

        #expect(snapshot.id.rawValue == "btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        #expect(snapshot.state == .stalledDownloading)
        #expect(snapshot.progress == 0.5)
        #expect(snapshot.sizeBytes == 1_000)
        #expect(snapshot.downloadRateBytesPerSecond == 0)
        #expect(snapshot.eta == nil)
    }

    @Test func activeDownloadingMapsToDownloadingWithETA() {
        let status = makeStatus(progress: 0.25, downloadRate: 1_000, totalDone: 250, totalWanted: 1_000, state: .downloading)
        let snapshot = TorrentKitMapping.snapshot(from: status)

        #expect(snapshot.state == .downloading)
        #expect(snapshot.downloadRateBytesPerSecond == 1_000)
        #expect(snapshot.eta == 0.75)
    }

    @Test func completedSeedTrafficMapsToUploadingOrStalledUploading() {
        let uploading = TorrentKitMapping.snapshot(from: makeStatus(
            progress: 1, downloadRate: 128, uploadRate: 512,
            totalDone: 1_000, totalWanted: 1_000, state: .seeding, isSeed: true
        ))
        let stalled = TorrentKitMapping.snapshot(from: makeStatus(
            progress: 1, downloadRate: 0, uploadRate: 0,
            totalDone: 1_000, totalWanted: 1_000, state: .seeding, isSeed: true
        ))

        #expect(uploading.state == .uploading)
        #expect(uploading.downloadRateBytesPerSecond == 0)
        #expect(uploading.uploadRateBytesPerSecond == 512)
        #expect(stalled.state == .stalledUploading)
        #expect(stalled.uploadRateBytesPerSecond == 0)
    }

    @Test func finishedDownloadingTreatedAsUploading() {
        let status = makeStatus(
            progress: 1, totalDone: 1_000, totalWanted: 1_000,
            state: .finished, isSeed: true
        )
        let snapshot = TorrentKitMapping.snapshot(from: status)

        #expect(snapshot.progress == 1)
        #expect(snapshot.state == .stalledUploading)
    }

    @Test func pausedDownloadMapsToStopped() {
        let snapshot = TorrentKitMapping.snapshot(from: makeStatus(
            progress: 0.25, totalDone: 250, totalWanted: 1_000,
            state: .stopped, isPaused: true, isAutoManaged: false, queuePosition: 0
        ))

        #expect(snapshot.state == .stoppedDownloading)
        // A paused torrent keeps its (1-based) queue position; it is not forced.
        #expect(snapshot.queue.position == 1)
        #expect(snapshot.queue.isForcedStart == false)
    }

    @Test func dequeuedTorrentReportsNilPosition() {
        let snapshot = TorrentKitMapping.snapshot(from: makeStatus(
            progress: 0.25, totalDone: 250, totalWanted: 1_000,
            state: .stopped, isPaused: true, isAutoManaged: false, queuePosition: -1
        ))
        #expect(snapshot.queue.position == nil)
    }

    @Test func errorStateMapsToError() {
        let snapshot = TorrentKitMapping.snapshot(from: makeStatus(state: .error("disk full")))
        #expect(snapshot.state == .error)
    }

    @Test func checkingAndMetadataStatesMap() {
        let checking = TorrentKitMapping.snapshot(from: makeStatus(progress: 0.5, totalDone: 500, totalWanted: 1_000, state: .checkingFiles))
        let metadata = TorrentKitMapping.snapshot(from: makeStatus(state: .downloadingMetadata, hasMetadata: false))

        #expect(checking.state == .checkingDownloading)
        #expect(metadata.state == .downloadingMetadata)
    }

    // MARK: - Forced start

    @Test func forcedStartDownloadMapsToForcedDownloading() {
        let status = makeStatus(
            progress: 0.25, downloadRate: 256, totalDone: 250, totalWanted: 1_000,
            state: .downloading, isAutoManaged: false, isForcedStart: true, queuePosition: -1
        )
        let snapshot = TorrentKitMapping.snapshot(from: status)

        #expect(snapshot.state == .forcedDownloading)
        #expect(snapshot.queue.position == nil)
        #expect(snapshot.queue.isForcedStart)
    }

    @Test func forcedStartCompleteMapsToForcedUploading() {
        let status = makeStatus(
            progress: 1, uploadRate: 100, totalDone: 1_000, totalWanted: 1_000,
            state: .seeding, isSeed: true, isAutoManaged: false, isForcedStart: true, queuePosition: -1
        )
        let snapshot = TorrentKitMapping.snapshot(from: status)

        #expect(snapshot.state == .forcedUploading)
        #expect(snapshot.queue.isForcedStart)
    }

    // MARK: - Queue (1-based)

    @Test func queuePositionPresentedOneBased() {
        let snapshot = TorrentKitMapping.snapshot(from: makeStatus(state: .downloading, queuePosition: 1))
        #expect(snapshot.queue.position == 2)
        #expect(snapshot.queue.isForcedStart == false)
    }

    // MARK: - Limits, ratio, resume

    @Test func positiveLimitsMapToSnapshot() {
        let snapshot = TorrentKitMapping.snapshot(from: makeStatus(downloadLimit: 4_096, uploadLimit: 2_048))
        #expect(snapshot.limits.downloadLimitBytesPerSecond == 4_096)
        #expect(snapshot.limits.uploadLimitBytesPerSecond == 2_048)
    }

    @Test func zeroLimitsMapToUnlimited() {
        let snapshot = TorrentKitMapping.snapshot(from: makeStatus(downloadLimit: 0, uploadLimit: 0))
        #expect(snapshot.limits == .unlimited)
    }

    @Test func ratioAndResumeDataPreserved() {
        let resumeData = Data("fast-resume".utf8)
        let snapshot = TorrentKitMapping.snapshot(from: makeStatus(ratio: 1.5, resumeData: resumeData))
        #expect(snapshot.ratio == 1.5)
        #expect(snapshot.resumeData == resumeData)
    }

    // MARK: - Files, peers, trackers

    @Test func filesPeersAndTrackersMapped() {
        let status = makeStatus(
            progress: 0.5, downloadRate: 1_024, uploadRate: 256,
            totalDone: 4_000_000, totalWanted: 8_000_000, numPeers: 1, state: .downloading,
            pieceCount: 4, availablePieces: 2, distributedCopies: 1.5,
            files: [
                FileEntry(path: "Detailed/track01.flac", sizeBytes: 6_000_000, completedBytes: 3_000_000, progress: 0.5, priority: .high),
                FileEntry(path: "Detailed/track02.flac", sizeBytes: 2_000_000, completedBytes: 1_000_000, progress: 0.5, priority: .normal),
            ],
            peers: [
                PeerInfo(
                    address: PeerAddress(host: "198.51.100.10", port: 6881),
                    clientName: "qBittorrent", progress: 0.9,
                    downloadRate: 420_000, uploadRate: 0,
                    flags: [.interesting, .choking], isSeed: false
                )
            ],
            trackers: [
                TorrentKit.TrackerInfo(url: "https://tracker.example/announce", tier: 0, status: .working, seeds: 4, leeches: 1, peers: 12)
            ]
        )
        let snapshot = TorrentKitMapping.snapshot(from: status)

        #expect(snapshot.files.map(\.path) == ["Detailed/track01.flac", "Detailed/track02.flac"])
        #expect(snapshot.files.first?.priority == .high)
        #expect(snapshot.peers.first?.address == "198.51.100.10:6881")
        #expect(snapshot.peers.first?.client == "qBittorrent")
        #expect(snapshot.trackers.first?.status == .working)
        #expect(snapshot.trackers.first?.peers == 12)
        #expect(snapshot.trackers.first?.seeds == 4)
        #expect(snapshot.pieceAvailability?.totalPieces == 4)
        #expect(snapshot.pieceAvailability?.availablePieces == 2)
        #expect(snapshot.pieceAvailability?.distributedCopies == 1.5)
    }

    @Test func negativeRatesAndSizesClampToZero() {
        let status = makeStatus(
            progress: 0.5, downloadRate: -10, uploadRate: -20,
            totalDone: 50, totalWanted: 100, state: .downloading,
            files: [FileEntry(path: "bad.bin", sizeBytes: -1, completedBytes: -1, progress: 0.5, priority: .normal)]
        )
        let snapshot = TorrentKitMapping.snapshot(from: status)

        #expect(snapshot.downloadRateBytesPerSecond == 0)
        #expect(snapshot.uploadRateBytesPerSecond == 0)
        #expect(snapshot.files.first?.sizeBytes == 0)
    }

    // MARK: - Metadata passthrough

    @Test func categoryTagsAndSavePathOverrideApplied() {
        let snapshot = TorrentKitMapping.snapshot(
            from: makeStatus(savePath: "/engine/path"),
            category: "Linux",
            tags: ["iso"],
            savePathOverride: "/override/path"
        )
        #expect(snapshot.category == "Linux")
        #expect(snapshot.tags == ["iso"])
        #expect(snapshot.savePath == "/override/path")
    }

    // MARK: - Priorities & queue moves

    @Test func contentPriorityRoundTrips() {
        for priority in [TorrentContentPriority.doNotDownload, .low, .normal, .high, .maximum] {
            let kit = TorrentKitMapping.filePriority(from: priority)
            #expect(TorrentKitMapping.contentPriority(from: kit) == priority)
        }
    }

    @Test func queueMovesMap() {
        #expect(TorrentKitMapping.queueMove(from: .top) == .top)
        #expect(TorrentKitMapping.queueMove(from: .up) == .up)
        #expect(TorrentKitMapping.queueMove(from: .down) == .down)
        #expect(TorrentKitMapping.queueMove(from: .bottom) == .bottom)
    }

    // MARK: - Share rules

    @Test func shareRulesRoundTrip() {
        let snapshot = TorrentShareRuleSnapshot(ratioLimit: 2, seedingTimeLimit: 3_600, stopCondition: .remove)
        let rules = TorrentKitMapping.shareRules(from: snapshot)
        let back = TorrentKitMapping.shareRuleSnapshot(from: rules)

        #expect(rules.ratioLimit == 2)
        #expect(rules.stopAction == .remove)
        #expect(back.ratioLimit == 2)
        #expect(back.seedingTimeLimit == 3_600)
        #expect(back.stopCondition == .remove)
    }

    // MARK: - Session settings

    @Test func sessionSettingsMapFieldForField() {
        var preferences = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true))
        preferences.network.listenPort = 51_514
        preferences.network.maximumConnectionsPerTorrent = 40
        preferences.network.proxyKind = .socks5
        preferences.network.proxyHost = " proxy.example "
        preferences.network.proxyPort = 10_800
        preferences.network.proxyPeerConnections = true
        preferences.speed.downloadLimitKiBPerSecond = 1_024
        preferences.speed.uploadLimitKiBPerSecond = 256
        preferences.advanced.maximumConnections = 400
        preferences.advanced.enableDHT = false
        preferences.advanced.enablePeX = false
        preferences.advanced.enableLSD = false
        preferences.advanced.connectionSpeed = 45
        preferences.advanced.requestQueueSize = 900
        preferences.advanced.dhtBootstrapNodes = "node.example:6881, other.example:6882"

        let config = TorrentKitMapping.sessionConfiguration(from: TorrentSessionSettings(preferences: preferences))

        #expect(config.listenPort == 51_514)
        #expect(config.maximumConnections == 400)
        #expect(config.maximumConnectionsPerTorrent == 40)
        #expect(config.downloadLimitBytesPerSecond == 1_024 * 1_024)
        #expect(config.uploadLimitBytesPerSecond == 256 * 1_024)
        #expect(config.enableDHT == false)
        #expect(config.proxy.kind == .socks5)
        #expect(config.proxy.host == "proxy.example")
        #expect(config.proxy.port == 10_800)
        #expect(config.proxy.proxyPeerConnections)
        #expect(config.connectionSpeed == 45)
        #expect(config.requestQueueSize == 900)
        #expect(config.dhtBootstrapNodes == ["node.example:6881", "other.example:6882"])
    }

    @Test func emptyBootstrapNodesFallBackToDefaults() {
        let nodes = TorrentKitMapping.bootstrapNodes(from: "   ")
        #expect(nodes == SessionConfiguration.defaultBootstrapNodes)
    }

    // MARK: - Events

    @Test func sessionEventsMapToEngineEvents() {
        let status = makeStatus(state: .downloading)
        let make: (TorrentStatus) -> TorrentSnapshot = { TorrentKitMapping.snapshot(from: $0) }

        let added = TorrentKitMapping.engineEvent(from: .added(status), snapshot: make)
        let updated = TorrentKitMapping.engineEvent(from: .updated(status), snapshot: make)
        let finished = TorrentKitMapping.engineEvent(from: .finished(status), snapshot: make)
        let removed = TorrentKitMapping.engineEvent(
            from: .removed(TorrentKitMappingTests.exampleHash, deletingFiles: true),
            snapshot: make
        )

        if case .added = added {} else { Issue.record("expected .added") }
        if case .updated = updated {} else { Issue.record("expected .updated") }
        if case .updated = finished {} else { Issue.record("expected .updated for finished") }
        if case let .removed(id, deletingFiles) = removed {
            #expect(id == TorrentKitMapping.torrentID(from: TorrentKitMappingTests.exampleHash))
            #expect(deletingFiles)
        } else {
            Issue.record("expected .removed")
        }
    }

    @Test func errorEventMapsToRejectionWhenApplicable() {
        let make: (TorrentStatus) -> TorrentSnapshot = { TorrentKitMapping.snapshot(from: $0) }
        let duplicate = TorrentKitMapping.engineEvent(
            from: .error(TorrentKitMappingTests.exampleHash, .duplicate(TorrentKitMappingTests.exampleHash)),
            snapshot: make
        )

        if case let .rejected(.duplicate(id)) = duplicate {
            #expect(id == TorrentKitMapping.torrentID(from: TorrentKitMappingTests.exampleHash))
        } else {
            Issue.record("expected .rejected(.duplicate)")
        }
    }
}
