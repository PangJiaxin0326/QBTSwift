import Foundation

struct TorrentDetailsState: Equatable, Sendable {
    var title: String
    var progress: Double
    var generalRows: [TorrentDetailRow]
    var trackers: [TrackerDetailState]
    var files: [TorrentFileDetailState]
    var peers: [PeerDetailState]
    var webSeeds: [WebSeedDetailState]
    var pieceAvailability: PieceAvailabilityDetailState?
    var speedSamples: [SessionSpeedSampleState]

    init(
        snapshot: TorrentSnapshot,
        fallbackSavePath: String? = nil,
        speedSamples: [SessionSpeedSampleState] = []
    ) {
        title = snapshot.name
        progress = Self.normalizedProgress(snapshot.progress)
        let completedBytes = Self.completedBytes(sizeBytes: snapshot.sizeBytes, progress: snapshot.progress)
        let remainingBytes = max(0, snapshot.sizeBytes - completedBytes)
        let savePath = snapshot.savePath?.nilIfEmpty ?? fallbackSavePath?.nilIfEmpty
        self.speedSamples = speedSamples

        generalRows = [
            TorrentDetailRow(label: "Name", value: snapshot.name),
            TorrentDetailRow(label: "Status", value: snapshot.state.displayName),
            TorrentDetailRow(label: "Progress", value: TransferFormatters.progress(progress)),
            TorrentDetailRow(label: "Total Size", value: TransferFormatters.byteCount(snapshot.sizeBytes)),
            TorrentDetailRow(label: "Completed", value: TransferFormatters.byteCount(completedBytes)),
            TorrentDetailRow(label: "Remaining", value: TransferFormatters.byteCount(remainingBytes)),
            TorrentDetailRow(label: "Down Speed", value: TransferFormatters.rate(snapshot.downloadRateBytesPerSecond)),
            TorrentDetailRow(label: "Up Speed", value: TransferFormatters.rate(snapshot.uploadRateBytesPerSecond)),
            TorrentDetailRow(label: "Ratio", value: TransferFormatters.ratio(snapshot.ratio)),
            TorrentDetailRow(label: "ETA", value: TransferFormatters.eta(snapshot.eta)),
            TorrentDetailRow(label: "Category", value: snapshot.category.nilIfEmpty ?? "None"),
            TorrentDetailRow(label: "Tags", value: Self.tagsDescription(snapshot.tags)),
            TorrentDetailRow(label: "Queue Position", value: Self.queueDescription(snapshot.queue)),
            TorrentDetailRow(label: "Download Limit", value: Self.limitDescription(snapshot.limits.downloadLimitBytesPerSecond)),
            TorrentDetailRow(label: "Upload Limit", value: Self.limitDescription(snapshot.limits.uploadLimitBytesPerSecond)),
            TorrentDetailRow(label: "Share Ratio Limit", value: Self.ratioLimitDescription(snapshot.shareRules.ratioLimit)),
            TorrentDetailRow(label: "Seeding Time Limit", value: Self.timeLimitDescription(snapshot.shareRules.seedingTimeLimit)),
            TorrentDetailRow(label: "Share Stop Condition", value: snapshot.shareRules.stopCondition.displayName),
            TorrentDetailRow(label: "Info Hash", value: Self.infoHashDescription(snapshot.id)),
            TorrentDetailRow(label: "Save Path", value: savePath ?? "Unknown")
        ]

        trackers = snapshot.trackers.map(TrackerDetailState.init(snapshot:))
        files = snapshot.files.map(TorrentFileDetailState.init(snapshot:))
        peers = snapshot.peers.map(PeerDetailState.init(snapshot:))
        webSeeds = snapshot.webSeeds.map(WebSeedDetailState.init(snapshot:))
        pieceAvailability = snapshot.pieceAvailability.map(PieceAvailabilityDetailState.init(snapshot:))
    }

    private static func completedBytes(sizeBytes: Int64, progress: Double) -> Int64 {
        guard progress.isFinite, sizeBytes > 0 else {
            return 0
        }

        return Int64((Double(sizeBytes) * normalizedProgress(progress)).rounded())
    }

    private static func normalizedProgress(_ progress: Double) -> Double {
        guard progress.isFinite else {
            return 0
        }

        return min(max(progress, 0), 1)
    }

    private static func tagsDescription(_ tags: Set<String>) -> String {
        let sortedTags = tags.sorted()
        return sortedTags.isEmpty ? "None" : sortedTags.joined(separator: ", ")
    }

    private static func infoHashDescription(_ id: TorrentID) -> String {
        let rawValue = id.rawValue
        let prefix = "btih:"
        guard rawValue.lowercased().hasPrefix(prefix) else {
            return rawValue
        }

        return String(rawValue.dropFirst(prefix.count))
    }

    private static func queueDescription(_ queue: TorrentQueueSnapshot) -> String {
        guard let position = queue.position else {
            return queue.isForcedStart ? "Forced" : "None"
        }

        return queue.isForcedStart ? "\(position) (forced)" : "\(position)"
    }

    private static func limitDescription(_ limit: Int64?) -> String {
        guard let limit else {
            return "Unlimited"
        }

        return TransferFormatters.rate(limit)
    }

    private static func ratioLimitDescription(_ ratio: Double?) -> String {
        guard let ratio else {
            return "Unlimited"
        }

        return TransferFormatters.ratio(ratio)
    }

    private static func timeLimitDescription(_ timeLimit: TimeInterval?) -> String {
        guard let timeLimit else {
            return "Unlimited"
        }

        return TransferFormatters.eta(timeLimit)
    }
}

struct SessionSpeedSampleState: Equatable, Sendable {
    var timestamp: Date
    var downloadRateBytesPerSecond: Int64
    var uploadRateBytesPerSecond: Int64

    init(
        timestamp: Date = Date(),
        downloadRateBytesPerSecond: Int64,
        uploadRateBytesPerSecond: Int64
    ) {
        self.timestamp = timestamp
        self.downloadRateBytesPerSecond = max(0, downloadRateBytesPerSecond)
        self.uploadRateBytesPerSecond = max(0, uploadRateBytesPerSecond)
    }
}

struct TorrentDetailRow: Identifiable, Equatable, Sendable {
    var label: String
    var value: String

    var id: String { label }
}

struct TrackerDetailState: Identifiable, Equatable, Sendable {
    var url: String
    var tier: Int
    var status: String
    var message: String
    var seeds: Int
    var peers: Int
    var leeches: Int

    var id: String { "\(tier)-\(url)" }

    init(snapshot: TrackerSnapshot) {
        url = snapshot.url
        tier = snapshot.tier
        status = snapshot.status.displayName
        message = snapshot.message?.nilIfEmpty ?? "None"
        seeds = snapshot.seeds
        peers = snapshot.peers
        leeches = snapshot.leeches
    }
}

struct TorrentFileDetailState: Identifiable, Equatable, Sendable {
    var path: String
    var size: String
    var progress: String
    var priority: String

    var id: String { path }

    init(snapshot: TorrentFileSnapshot) {
        path = snapshot.path
        size = TransferFormatters.byteCount(snapshot.sizeBytes)
        progress = TransferFormatters.progress(snapshot.progress)
        priority = snapshot.priority.displayName
    }
}

struct PeerDetailState: Identifiable, Equatable, Sendable {
    var address: String
    var client: String
    var progress: String
    var downSpeed: String
    var upSpeed: String
    var flags: String
    var country: String

    var id: String { address }

    init(snapshot: PeerSnapshot) {
        address = snapshot.address
        client = snapshot.client.nilIfEmpty ?? "Unknown"
        progress = TransferFormatters.progress(snapshot.progress)
        downSpeed = TransferFormatters.rate(snapshot.downloadRateBytesPerSecond)
        upSpeed = TransferFormatters.rate(snapshot.uploadRateBytesPerSecond)
        flags = snapshot.flags.nilIfEmpty ?? "None"
        country = snapshot.countryCode?.nilIfEmpty ?? "Unknown"
    }
}

struct WebSeedDetailState: Identifiable, Equatable, Sendable {
    var url: String
    var status: String
    var message: String

    var id: String { url }

    init(snapshot: WebSeedSnapshot) {
        url = snapshot.url
        status = snapshot.status.displayName
        message = snapshot.message?.nilIfEmpty ?? "None"
    }
}

struct PieceAvailabilityDetailState: Equatable, Sendable {
    var availability: Double
    var availablePieces: String
    var distributedCopies: String

    init(snapshot: PieceAvailabilitySnapshot) {
        availability = snapshot.availabilityRatio
        availablePieces = "\(snapshot.availablePieces) / \(snapshot.totalPieces)"
        distributedCopies = TransferFormatters.ratio(snapshot.distributedCopies)
    }
}

extension TrackerStatus {
    var displayName: String {
        switch self {
        case .disabled:
            "Disabled"
        case .notContacted:
            "Not contacted"
        case .working:
            "Working"
        case .updating:
            "Updating"
        case .warning:
            "Warning"
        case .error:
            "Error"
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
