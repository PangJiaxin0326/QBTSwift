import Foundation
import TorrentKit

/// Pure, total mappings between TorrentKit's value types and the app's models.
///
/// This mirrors the now-deleted `LibtorrentEventMapper` field-for-field: state
/// derivation (downloading/seeding/finished/checking/metadata/stopped/errored),
/// forced-start + queue (1-based) semantics, ETA, ratio, completed/wanted bytes,
/// files/peers/trackers, and the resume data attached to each snapshot. The
/// adapter (`TorrentKitTorrentEngine`) drives a real `TorrentKit.Session`; this
/// type only translates the resulting `TorrentStatus`/`SessionEvent` values.
enum TorrentKitMapping {
    // MARK: - Identity (TorrentID ⇄ InfoHash)

    /// The app torrent identifier for a TorrentKit info-hash (`btih:<hex>`),
    /// matching the identifier scheme the previous C++ engine used.
    static func torrentID(from infoHash: InfoHash) -> TorrentID {
        TorrentID(rawValue: "btih:\(infoHash.hex)")
    }

    /// The TorrentKit info-hash for an app torrent identifier, accepting both the
    /// `btih:<hex>` form and a bare 40-char hex string. Returns `nil` for
    /// non-info-hash identifiers (e.g. the `file:` fallback ids).
    static func infoHash(from id: TorrentID) -> InfoHash? {
        let raw = id.rawValue
        let hex: String
        let prefix = "btih:"
        if raw.lowercased().hasPrefix(prefix) {
            hex = String(raw.dropFirst(prefix.count))
        } else {
            hex = raw
        }
        return InfoHash(hex: hex)
    }

    // MARK: - Priority (TorrentContentPriority ⇄ FilePriority)

    static func contentPriority(from priority: FilePriority) -> TorrentContentPriority {
        switch priority {
        case .doNotDownload: .doNotDownload
        case .low: .low
        case .normal: .normal
        case .high: .high
        case .maximum: .maximum
        }
    }

    static func filePriority(from priority: TorrentContentPriority) -> FilePriority {
        switch priority {
        case .doNotDownload: .doNotDownload
        case .low: .low
        case .normal: .normal
        case .high: .high
        case .maximum: .maximum
        }
    }

    // MARK: - Queue move (TorrentQueueMove → QueueMove)

    static func queueMove(from move: TorrentQueueMove) -> QueueMove {
        switch move {
        case .top: .top
        case .up: .up
        case .down: .down
        case .bottom: .bottom
        }
    }

    // MARK: - Share rules (TorrentShareRuleSnapshot ⇄ ShareRules)

    static func shareRules(from snapshot: TorrentShareRuleSnapshot) -> ShareRules {
        let seedingTimeLimit = snapshot.seedingTimeLimit.map { Duration.seconds($0) }
        let stopAction: ShareRules.StopAction
        switch snapshot.stopCondition {
        case .none: stopAction = .none
        case .pause: stopAction = .pause
        case .remove: stopAction = .remove
        }
        return ShareRules(
            ratioLimit: snapshot.ratioLimit,
            seedingTimeLimit: seedingTimeLimit,
            stopAction: stopAction
        )
    }

    static func shareRuleSnapshot(from rules: ShareRules) -> TorrentShareRuleSnapshot {
        let seedingTimeLimit = rules.seedingTimeLimit.map(seconds(from:))
        let stopCondition: TorrentStopCondition
        switch rules.stopAction {
        case .none: stopCondition = .none
        case .pause: stopCondition = .pause
        case .remove: stopCondition = .remove
        }
        return TorrentShareRuleSnapshot(
            ratioLimit: rules.ratioLimit,
            seedingTimeLimit: seedingTimeLimit,
            stopCondition: stopCondition
        )
    }

    // MARK: - Session settings (TorrentSessionSettings → SessionConfiguration)

    /// Maps the app's session settings onto a TorrentKit configuration. Out-of-scope
    /// toggles (uTP/LSD/PeX/port mapping) are carried through but ignored by the
    /// engine; proxy `.none` is fully supported, SOCKS5/HTTP is best-effort.
    static func sessionConfiguration(
        from settings: TorrentSessionSettings,
        userAgent: String = SessionConfiguration.default.userAgent
    ) -> SessionConfiguration {
        SessionConfiguration(
            allowIncomingConnections: settings.connection.allowIncomingConnections,
            listenPort: clampedPort(settings.connection.listenPort),
            enablePortMapping: settings.connection.portMappingEnabled,
            maximumConnections: settings.connection.maximumConnections,
            maximumConnectionsPerTorrent: settings.connection.maximumConnectionsPerTorrent,
            downloadLimitBytesPerSecond: max(0, settings.speed.downloadLimitBytesPerSecond),
            uploadLimitBytesPerSecond: max(0, settings.speed.uploadLimitBytesPerSecond),
            limitUTPRate: settings.speed.limitUTPRate,
            includeProtocolOverhead: settings.speed.includeProtocolOverhead,
            limitLocalPeerRates: settings.speed.limitLocalPeerRates,
            enableDHT: settings.bitTorrent.isDHTEnabled,
            enableLSD: settings.bitTorrent.isLSDEnabled,
            enablePeX: settings.bitTorrent.isPeXEnabled,
            proxy: proxyConfiguration(from: settings.proxy),
            connectionSpeed: max(1, settings.advanced.connectionSpeed),
            requestQueueSize: max(1, settings.advanced.requestQueueSize),
            dhtBootstrapNodes: bootstrapNodes(from: settings.advanced.dhtBootstrapNodes),
            userAgent: userAgent,
            // MSE/PE (BEP-8): default to try-encryption-with-plaintext-fallback. The
            // app has no encryption toggle yet (UI intentionally untouched), so this
            // carries the engine default through the adapter explicitly.
            encryptionPolicy: .enabled
        )
    }

    static func proxyConfiguration(from proxy: TorrentProxySettings) -> ProxyConfiguration {
        let kind: ProxyConfiguration.Kind
        switch proxy.kind {
        case .none: kind = .none
        case .http: kind = .http
        case .socks5: kind = .socks5
        }
        return ProxyConfiguration(
            kind: kind,
            host: proxy.host.trimmingCharacters(in: .whitespacesAndNewlines),
            port: clampedPort(proxy.port),
            proxyPeerConnections: proxy.proxyPeerConnections,
            proxyHostnames: proxy.useForGeneralRequests
        )
    }

    /// Splits the app's comma/whitespace/newline-separated bootstrap-node string
    /// into a `host:port` list; falls back to the TorrentKit defaults when empty.
    static func bootstrapNodes(from raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",\n").union(.whitespaces)
        let nodes = raw
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.isEmpty == false }
        return nodes.isEmpty ? SessionConfiguration.defaultBootstrapNodes : nodes
    }

    // MARK: - Status → Snapshot

    /// Maps a TorrentKit status onto the app's `TorrentSnapshot`. The optional
    /// fallback metadata supplies category/tags/save-path (which TorrentKit does
    /// not model) when a request originated the status.
    static func snapshot(
        from status: TorrentStatus,
        category: String = "",
        tags: Set<String> = [],
        savePathOverride: String? = nil
    ) -> TorrentSnapshot {
        let progress = normalizedProgress(status.progress)
        let isComplete = isCompleted(status, progress: progress)
        let downloadRate = isComplete || status.isPaused ? 0 : max(0, status.downloadRate)
        let uploadRate = status.isPaused ? 0 : max(0, status.uploadRate)
        let displayProgress = isComplete ? 1 : progress
        let sizeBytes = max(status.totalWanted, fileSizeSum(status.files))
        let eta = isComplete
            ? nil
            : self.eta(totalDone: status.totalDone, totalWanted: status.totalWanted, downloadRate: downloadRate)

        return TorrentSnapshot(
            id: torrentID(from: status.infoHash),
            name: status.name.isEmpty ? status.infoHash.hex : status.name,
            progress: displayProgress,
            state: torrentState(from: status, progress: progress),
            sizeBytes: sizeBytes,
            downloadRateBytesPerSecond: downloadRate,
            uploadRateBytesPerSecond: uploadRate,
            ratio: max(0, status.ratio),
            eta: eta,
            savePath: savePathOverride ?? (status.savePath.isEmpty ? nil : status.savePath),
            category: category,
            tags: tags,
            trackers: trackerSnapshots(from: status.trackers),
            files: fileSnapshots(from: status.files, fallbackName: status.name, sizeBytes: sizeBytes, progress: displayProgress),
            peers: peerSnapshots(from: status.peers),
            pieceAvailability: pieceAvailability(from: status, progress: displayProgress),
            limits: limits(from: status),
            queue: queue(from: status),
            shareRules: .defaults,
            resumeData: status.resumeData
        )
    }

    // MARK: - State derivation

    /// Derives the app's richer `TorrentState` from a TorrentKit status, mirroring
    /// `LibtorrentEventMapper.torrentState` (forced/paused/stalled/checking/etc.).
    static func torrentState(from status: TorrentStatus, progress: Double) -> TorrentState {
        if case .error = status.state {
            return .error
        }

        if status.isPaused {
            return progress >= 1 || status.isSeed ? .stoppedUploading : .stoppedDownloading
        }

        let downloadRate = max(0, status.downloadRate)
        let uploadRate = max(0, status.uploadRate)
        let isComplete = isCompleted(status, progress: progress)
        let mappedState: TorrentState

        switch status.state {
        case .downloadingMetadata:
            mappedState = .downloadingMetadata
        case .downloading:
            if isComplete {
                mappedState = uploadRate > 0 ? .uploading : .stalledUploading
            } else {
                mappedState = downloadRate > 0 ? .downloading : .stalledDownloading
            }
        case .finished, .seeding:
            mappedState = uploadRate > 0 ? .uploading : .stalledUploading
        case .checkingFiles, .queuedForChecking:
            mappedState = isComplete ? .checkingUploading : .checkingDownloading
        case .checkingResumeData:
            mappedState = .checkingResumeData
        case .allocating:
            mappedState = .moving
        case .stopped:
            mappedState = isComplete ? .stoppedUploading : .stoppedDownloading
        case .error:
            mappedState = .error
        }

        return forcedStateIfNeeded(mappedState, status: status, progress: progress)
    }

    private static func forcedStateIfNeeded(
        _ state: TorrentState,
        status: TorrentStatus,
        progress: Double
    ) -> TorrentState {
        guard isForceStarted(status) else { return state }

        let isComplete = isCompleted(status, progress: progress)
        if isComplete {
            return .forcedUploading
        }
        if state == .downloadingMetadata || state == .forcedDownloadingMetadata || status.hasMetadata == false {
            return .forcedDownloadingMetadata
        }
        return .forcedDownloading
    }

    /// `is_forced_start` semantics: not auto-managed and not paused. TorrentKit
    /// surfaces this directly via `isForcedStart`; fall back to the auto-managed
    /// derivation for robustness.
    static func isForceStarted(_ status: TorrentStatus) -> Bool {
        if status.isForcedStart {
            return status.isPaused == false
        }
        return status.isAutoManaged == false && status.isPaused == false
    }

    private static func isCompleted(_ status: TorrentStatus, progress: Double) -> Bool {
        if status.isSeed || progress >= 1 {
            return true
        }
        switch status.state {
        case .finished, .seeding:
            return true
        default:
            break
        }
        guard status.totalWanted > 0 else { return false }
        return status.totalDone >= status.totalWanted
    }

    // MARK: - Sub-snapshot builders

    private static func trackerSnapshots(from trackers: [TorrentKit.TrackerInfo]) -> [TrackerSnapshot] {
        trackers.map { tracker in
            TrackerSnapshot(
                url: tracker.url,
                tier: tracker.tier,
                status: trackerStatus(from: tracker.status),
                message: tracker.message,
                seeds: max(0, tracker.seeds),
                peers: max(0, tracker.peers),
                leeches: max(0, tracker.leeches)
            )
        }
    }

    static func trackerStatus(from status: TorrentKit.TrackerStatus) -> TrackerStatus {
        switch status {
        case .disabled: .disabled
        case .notContacted: .notContacted
        case .working: .working
        case .updating: .updating
        case .warning: .warning
        case .error: .error
        }
    }

    private static func peerSnapshots(from peers: [PeerInfo]) -> [PeerSnapshot] {
        peers.map { peer in
            PeerSnapshot(
                address: peer.address.displayString,
                client: peer.clientName.isEmpty ? "Peer" : peer.clientName,
                progress: normalizedProgress(peer.progress),
                downloadRateBytesPerSecond: max(0, peer.downloadRate),
                uploadRateBytesPerSecond: max(0, peer.uploadRate),
                flags: peerFlags(from: peer.flags),
                countryCode: nil
            )
        }
    }

    /// Renders the peer flags option set into a short qBittorrent-style string.
    static func peerFlags(from flags: PeerFlags) -> String {
        var rendered = ""
        if flags.contains(.interesting) { rendered += "I" }
        if flags.contains(.choking) { rendered += "C" }
        if flags.contains(.interested) { rendered += "i" }
        if flags.contains(.choked) { rendered += "c" }
        if flags.contains(.incoming) { rendered += "↓" }
        if flags.contains(.seed) { rendered += "S" }
        return rendered.isEmpty ? "—" : rendered
    }

    private static func fileSnapshots(
        from files: [FileEntry],
        fallbackName: String,
        sizeBytes: Int64,
        progress: Double
    ) -> [TorrentFileSnapshot] {
        if files.isEmpty == false {
            return files.map { file in
                TorrentFileSnapshot(
                    path: file.path,
                    sizeBytes: max(0, file.sizeBytes),
                    progress: normalizedProgress(file.progress),
                    priority: contentPriority(from: file.priority)
                )
            }
        }
        guard sizeBytes > 0, fallbackName.isEmpty == false else { return [] }
        return [
            TorrentFileSnapshot(path: fallbackName, sizeBytes: sizeBytes, progress: progress, priority: .normal)
        ]
    }

    private static func pieceAvailability(
        from status: TorrentStatus,
        progress: Double
    ) -> PieceAvailabilitySnapshot? {
        guard status.pieceCount > 0 else { return nil }
        return PieceAvailabilitySnapshot(
            totalPieces: status.pieceCount,
            availablePieces: min(max(status.availablePieces, 0), status.pieceCount),
            distributedCopies: status.distributedCopies > 0 ? status.distributedCopies : progress
        )
    }

    private static func limits(from status: TorrentStatus) -> TorrentLimitsSnapshot {
        TorrentLimitsSnapshot(
            downloadLimitBytesPerSecond: positiveLimit(status.downloadLimit),
            uploadLimitBytesPerSecond: positiveLimit(status.uploadLimit)
        )
    }

    private static func queue(from status: TorrentStatus) -> TorrentQueueSnapshot {
        let isForcedStart = isForceStarted(status)
        if isForcedStart || status.queuePosition < 0 {
            return TorrentQueueSnapshot(position: nil, isForcedStart: isForcedStart)
        }
        // Engine queue positions are 0-based; the app presents them 1-based.
        return TorrentQueueSnapshot(position: status.queuePosition + 1, isForcedStart: false)
    }

    // MARK: - Events

    /// Maps a TorrentKit session event onto the app's engine event, using the
    /// supplied snapshot builder so category/tags/save-path metadata is applied
    /// consistently. `.error` events that correspond to a rejection become
    /// `.rejected`; others have no app event and return `nil`.
    static func engineEvent(
        from event: SessionEvent,
        snapshot makeSnapshot: (TorrentStatus) -> TorrentSnapshot
    ) -> TorrentEngineEvent? {
        switch event {
        case let .added(status):
            return .added(makeSnapshot(status))
        case let .started(status):
            return .started(makeSnapshot(status))
        case let .stopped(status):
            return .stopped(makeSnapshot(status))
        case let .updated(status), let .metadataReceived(status), let .finished(status):
            return .updated(makeSnapshot(status))
        case let .removed(infoHash, deletingFiles):
            return .removed(torrentID(from: infoHash), deletingFiles: deletingFiles)
        case let .error(infoHash, error):
            guard let rejection = rejection(from: error, infoHash: infoHash) else {
                return nil
            }
            return .rejected(rejection)
        }
    }

    /// Maps a TorrentKit error onto an engine rejection where one applies.
    static func rejection(from error: TorrentKitError, infoHash: InfoHash?) -> TorrentEngineRejection? {
        switch error {
        case let .duplicate(hash):
            return .duplicate(torrentID(from: hash))
        case let .notFound(hash):
            return .missingTorrent(torrentID(from: hash))
        case let .invalidMagnet(message):
            return .invalidMagnet(message)
        default:
            if let infoHash {
                return .missingTorrent(torrentID(from: infoHash))
            }
            return nil
        }
    }

    // MARK: - Numeric helpers

    static func normalizedProgress(_ progress: Double) -> Double {
        guard progress.isFinite else { return 0 }
        return min(max(progress, 0), 1)
    }

    static func eta(totalDone: Int64, totalWanted: Int64, downloadRate: Int64) -> TimeInterval? {
        guard totalDone >= 0, totalWanted > totalDone, downloadRate > 0 else { return nil }
        return Double(totalWanted - totalDone) / Double(downloadRate)
    }

    private static func fileSizeSum(_ files: [FileEntry]) -> Int64 {
        files.reduce(0) { partial, file in
            let next = partial &+ max(0, file.sizeBytes)
            return next < partial ? Int64.max : next
        }
    }

    private static func positiveLimit(_ limit: Int) -> Int64? {
        guard limit > 0 else { return nil }
        return Int64(limit)
    }

    private static func clampedPort(_ port: Int) -> UInt16 {
        guard port > 0, port <= Int(UInt16.max) else { return 0 }
        return UInt16(port)
    }

    private static func clampedPort(_ port: UInt16) -> UInt16 { port }

    private static func seconds(from duration: Duration) -> TimeInterval {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
