//
//  TorrentStatus.swift
//  TorrentKit — Core
//
//  The native status snapshot. Carries every field the old C++ bridge emitted so
//  the adapter mapping to `TorrentSnapshot` is total and lossless.
//

import Foundation

/// A point-in-time snapshot of a managed torrent's state.
///
/// Every field the libtorrent bridge surfaced has a home here. The `Session`
/// produces these on its event stream and on demand; the app adapter maps them
/// to `TorrentSnapshot`.
public struct TorrentStatus: Sendable, Hashable {
    public var name: String
    public var infoHash: InfoHash
    /// Overall completion fraction in `0...1`.
    public var progress: Double
    /// Current download rate in bytes per second.
    public var downloadRate: Int64
    /// Current upload rate in bytes per second.
    public var uploadRate: Int64
    /// Bytes downloaded and verified.
    public var totalDone: Int64
    /// Total bytes wanted (sum of selected files).
    public var totalWanted: Int64
    public var numPeers: Int
    public var numSeeds: Int
    public var state: TorrentRunState
    public var isSeed: Bool
    public var hasMetadata: Bool
    public var isPaused: Bool
    public var isAutoManaged: Bool
    public var isForcedStart: Bool
    /// 0-based queue position (the adapter presents 1-based).
    public var queuePosition: Int
    /// Number of pieces available across all peers.
    public var availablePieces: Int
    /// Distributed-copies metric (whole + fractional availability).
    public var distributedCopies: Double
    public var savePath: String
    public var pieceCount: Int
    public var files: [FileEntry]
    /// Per-torrent download cap in bytes/sec; 0 = unlimited.
    public var downloadLimit: Int
    /// Per-torrent upload cap in bytes/sec; 0 = unlimited.
    public var uploadLimit: Int
    /// Per-torrent connection cap; <= 0 = unlimited.
    public var maxConnections: Int
    public var trackers: [TrackerInfo]
    public var peers: [PeerInfo]
    /// Share ratio (uploaded / downloaded), or 0 when nothing downloaded.
    public var ratio: Double
    public var uploadedBytes: Int64
    public var downloadedBytes: Int64
    /// The latest fast-resume bytes, attached so status emission and resume
    /// snapshotting share one path (mirrors the bridge attaching `resume_data`).
    public var resumeData: Data?

    public init(
        name: String,
        infoHash: InfoHash,
        progress: Double = 0,
        downloadRate: Int64 = 0,
        uploadRate: Int64 = 0,
        totalDone: Int64 = 0,
        totalWanted: Int64 = 0,
        numPeers: Int = 0,
        numSeeds: Int = 0,
        state: TorrentRunState = .stopped,
        isSeed: Bool = false,
        hasMetadata: Bool = false,
        isPaused: Bool = true,
        isAutoManaged: Bool = false,
        isForcedStart: Bool = false,
        queuePosition: Int = 0,
        availablePieces: Int = 0,
        distributedCopies: Double = 0,
        savePath: String = "",
        pieceCount: Int = 0,
        files: [FileEntry] = [],
        downloadLimit: Int = 0,
        uploadLimit: Int = 0,
        maxConnections: Int = 0,
        trackers: [TrackerInfo] = [],
        peers: [PeerInfo] = [],
        ratio: Double = 0,
        uploadedBytes: Int64 = 0,
        downloadedBytes: Int64 = 0,
        resumeData: Data? = nil
    ) {
        self.name = name
        self.infoHash = infoHash
        self.progress = progress
        self.downloadRate = downloadRate
        self.uploadRate = uploadRate
        self.totalDone = totalDone
        self.totalWanted = totalWanted
        self.numPeers = numPeers
        self.numSeeds = numSeeds
        self.state = state
        self.isSeed = isSeed
        self.hasMetadata = hasMetadata
        self.isPaused = isPaused
        self.isAutoManaged = isAutoManaged
        self.isForcedStart = isForcedStart
        self.queuePosition = queuePosition
        self.availablePieces = availablePieces
        self.distributedCopies = distributedCopies
        self.savePath = savePath
        self.pieceCount = pieceCount
        self.files = files
        self.downloadLimit = downloadLimit
        self.uploadLimit = uploadLimit
        self.maxConnections = maxConnections
        self.trackers = trackers
        self.peers = peers
        self.ratio = ratio
        self.uploadedBytes = uploadedBytes
        self.downloadedBytes = downloadedBytes
        self.resumeData = resumeData
    }
}
