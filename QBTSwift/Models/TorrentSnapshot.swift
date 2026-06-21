import Foundation

struct TorrentID: RawRepresentable, Identifiable, Hashable, Codable, Sendable {
    let rawValue: String

    var id: String { rawValue }

    init(rawValue: String) {
        self.rawValue = rawValue
    }
}

struct TorrentSnapshot: Identifiable, Hashable, Sendable {
    let id: TorrentID
    var name: String
    var progress: Double
    var state: TorrentState
    var sizeBytes: Int64
    var downloadRateBytesPerSecond: Int64
    var uploadRateBytesPerSecond: Int64
    var ratio: Double
    var eta: TimeInterval?
    var savePath: String?
    var category: String
    var tags: Set<String>
    var trackers: [TrackerSnapshot]
    var files: [TorrentFileSnapshot]
    var peers: [PeerSnapshot]
    var webSeeds: [WebSeedSnapshot]
    var pieceAvailability: PieceAvailabilitySnapshot?
    var limits: TorrentLimitsSnapshot
    var queue: TorrentQueueSnapshot
    var shareRules: TorrentShareRuleSnapshot
    var resumeData: Data?

    var completedBytes: Int64 {
        guard originalSizeBytes > 0 else {
            return 0
        }

        return Self.roundedCompletedBytes(totalBytes: originalSizeBytes, progress: displayProgress)
    }

    var remainingBytes: Int64 {
        max(0, originalSizeBytes - completedBytes)
    }

    var originalSizeBytes: Int64 {
        if sizeBytes > 0 {
            return sizeBytes
        }

        return ByteCount.saturatingNonNegativeSum(files.map(\.sizeBytes))
    }

    var displayProgress: Double {
        isDone ? 1 : normalizedProgress
    }

    var isDone: Bool {
        state.isCompleted || normalizedProgress >= 1 || filesAreComplete
    }

    var isErrored: Bool {
        state.isErrored
    }

    var stateSortName: String {
        state.displayName
    }

    var etaSortValue: TimeInterval {
        eta ?? .greatestFiniteMagnitude
    }

    var queueSortValue: Int {
        queue.position ?? .max
    }

    var isRunning: Bool {
        state.isStopped == false
    }

    var hasTransferActivity: Bool {
        downloadRateBytesPerSecond > 0 || uploadRateBytesPerSecond > 0
    }

    private var normalizedProgress: Double {
        guard progress.isFinite else {
            return 0
        }

        return min(max(progress, 0), 1)
    }

    private var filesAreComplete: Bool {
        files.isEmpty == false && files.allSatisfy { file in
            guard file.progress.isFinite else {
                return false
            }

            return file.progress >= 1
        }
    }

    private static func roundedCompletedBytes(totalBytes: Int64, progress: Double) -> Int64 {
        if progress <= 0 {
            return 0
        }

        if progress >= 1 {
            return totalBytes
        }

        let completedBytes = (Double(totalBytes) * progress).rounded()
        if completedBytes >= Double(Int64.max) {
            return Int64.max
        }

        return Int64(completedBytes)
    }

    init(
        id: TorrentID,
        name: String,
        progress: Double,
        state: TorrentState,
        sizeBytes: Int64,
        downloadRateBytesPerSecond: Int64,
        uploadRateBytesPerSecond: Int64,
        ratio: Double,
        eta: TimeInterval?,
        savePath: String? = nil,
        category: String,
        tags: Set<String>,
        trackers: [TrackerSnapshot],
        files: [TorrentFileSnapshot] = [],
        peers: [PeerSnapshot] = [],
        webSeeds: [WebSeedSnapshot] = [],
        pieceAvailability: PieceAvailabilitySnapshot? = nil,
        limits: TorrentLimitsSnapshot = .unlimited,
        queue: TorrentQueueSnapshot = .none,
        shareRules: TorrentShareRuleSnapshot = .defaults,
        resumeData: Data? = nil
    ) {
        self.id = id
        self.name = name
        self.progress = progress
        self.state = state
        self.sizeBytes = sizeBytes
        self.downloadRateBytesPerSecond = downloadRateBytesPerSecond
        self.uploadRateBytesPerSecond = uploadRateBytesPerSecond
        self.ratio = ratio
        self.eta = eta
        self.savePath = savePath
        self.category = category
        self.tags = TagListFormatter.normalizedTags(from: tags)
        self.trackers = trackers
        self.files = files
        self.peers = peers
        self.webSeeds = webSeeds
        self.pieceAvailability = pieceAvailability
        self.limits = limits
        self.queue = queue
        self.shareRules = shareRules
        self.resumeData = resumeData
    }

    static let previewTorrents = [
        TorrentSnapshot(
            id: TorrentID(rawValue: "ubuntu-2404"),
            name: "Ubuntu 24.04 Desktop",
            progress: 0.74,
            state: .downloading,
            sizeBytes: 5_800_000_000,
            downloadRateBytesPerSecond: 2_400_000,
            uploadRateBytesPerSecond: 128_000,
            ratio: 0.42,
            eta: 630,
            savePath: "/Users/example/Downloads",
            category: "Linux",
            tags: ["iso", "test"],
            trackers: [
                TrackerSnapshot(url: "https://tracker.example.org/announce", tier: 0, status: .working, message: nil, seeds: 120, peers: 42, leeches: 18)
            ],
            files: [
                TorrentFileSnapshot(path: "ubuntu-24.04-desktop-amd64.iso", sizeBytes: 5_800_000_000, progress: 0.74, priority: .normal)
            ],
            peers: [
                PeerSnapshot(address: "203.0.113.10:51413", client: "qBittorrent", progress: 0.91, downloadRateBytesPerSecond: 420_000, uploadRateBytesPerSecond: 0, flags: "I", countryCode: "US")
            ],
            webSeeds: [
                WebSeedSnapshot(url: "https://releases.ubuntu.example/ubuntu.iso", status: .working, message: nil)
            ],
            pieceAvailability: PieceAvailabilitySnapshot(totalPieces: 1_024, availablePieces: 812, distributedCopies: 8.4),
            limits: TorrentLimitsSnapshot(downloadLimitBytesPerSecond: nil, uploadLimitBytesPerSecond: 1_000_000),
            queue: TorrentQueueSnapshot(position: 1, isForcedStart: false),
            shareRules: TorrentShareRuleSnapshot(ratioLimit: 2, seedingTimeLimit: 86_400, stopCondition: .pause)
        ),
        TorrentSnapshot(
            id: TorrentID(rawValue: "archlinux-current"),
            name: "Arch Linux Current",
            progress: 1,
            state: .uploading,
            sizeBytes: 1_120_000_000,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 820_000,
            ratio: 2.84,
            eta: nil,
            savePath: "/Users/example/Downloads",
            category: "Linux",
            tags: ["iso"],
            trackers: [
                TrackerSnapshot(url: "https://tracker.archlinux.org/announce", tier: 0, status: .working, message: nil, seeds: 250, peers: 80, leeches: 20)
            ],
            files: [
                TorrentFileSnapshot(path: "archlinux-current-x86_64.iso", sizeBytes: 1_120_000_000, progress: 1, priority: .high)
            ],
            peers: [
                PeerSnapshot(address: "198.51.100.7:6881", client: "Transmission", progress: 1, downloadRateBytesPerSecond: 0, uploadRateBytesPerSecond: 120_000, flags: "E", countryCode: "DE")
            ],
            pieceAvailability: PieceAvailabilitySnapshot(totalPieces: 512, availablePieces: 512, distributedCopies: 15.2),
            limits: .unlimited,
            queue: TorrentQueueSnapshot(position: 2, isForcedStart: false),
            shareRules: TorrentShareRuleSnapshot(ratioLimit: nil, seedingTimeLimit: nil, stopCondition: .none)
        )
    ]
}

struct TorrentFileSnapshot: Identifiable, Hashable, Sendable, Codable {
    var path: String
    var sizeBytes: Int64
    var progress: Double
    var priority: TorrentContentPriority

    var id: String { path }
}

enum TorrentContentPriority: String, Hashable, Sendable, Codable {
    case doNotDownload
    case low
    case normal
    case high
    case maximum

    var displayName: String {
        switch self {
        case .doNotDownload:
            "Do not download"
        case .low:
            "Low"
        case .normal:
            "Normal"
        case .high:
            "High"
        case .maximum:
            "Maximum"
        }
    }
}

struct PeerSnapshot: Identifiable, Hashable, Sendable, Codable {
    var address: String
    var client: String
    var progress: Double
    var downloadRateBytesPerSecond: Int64
    var uploadRateBytesPerSecond: Int64
    var flags: String
    var countryCode: String?

    var id: String { address }
}

struct WebSeedSnapshot: Identifiable, Hashable, Sendable, Codable {
    var url: String
    var status: TrackerStatus
    var message: String?

    var id: String { url }
}

struct PieceAvailabilitySnapshot: Hashable, Sendable, Codable {
    var totalPieces: Int
    var availablePieces: Int
    var distributedCopies: Double

    var availabilityRatio: Double {
        guard totalPieces > 0 else {
            return 0
        }

        return min(max(Double(availablePieces) / Double(totalPieces), 0), 1)
    }
}

struct TorrentLimitsSnapshot: Hashable, Sendable, Codable {
    var downloadLimitBytesPerSecond: Int64?
    var uploadLimitBytesPerSecond: Int64?

    static let unlimited = TorrentLimitsSnapshot(
        downloadLimitBytesPerSecond: nil,
        uploadLimitBytesPerSecond: nil
    )
}

struct TorrentQueueSnapshot: Hashable, Sendable, Codable {
    var position: Int?
    var isForcedStart: Bool

    static let none = TorrentQueueSnapshot(position: nil, isForcedStart: false)
}

struct TorrentShareRuleSnapshot: Hashable, Sendable, Codable {
    var ratioLimit: Double?
    var seedingTimeLimit: TimeInterval?
    var stopCondition: TorrentStopCondition

    static let defaults = TorrentShareRuleSnapshot(
        ratioLimit: nil,
        seedingTimeLimit: nil,
        stopCondition: .none
    )
}

enum TorrentStopCondition: String, CaseIterable, Hashable, Sendable, Codable {
    case none
    case pause
    case remove

    var displayName: String {
        switch self {
        case .none:
            "None"
        case .pause:
            "Pause torrent"
        case .remove:
            "Remove torrent"
        }
    }
}

struct TrackerSnapshot: Hashable, Sendable, Codable {
    var url: String
    var tier: Int
    var status: TrackerStatus
    var message: String?
    var seeds: Int
    var peers: Int
    var leeches: Int
}

enum TrackerStatus: String, Hashable, Sendable, Codable {
    case disabled
    case notContacted
    case working
    case updating
    case warning
    case error
}
