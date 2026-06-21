//
//  AnnounceRequest.swift
//  TorrentKit — Trackers
//
//  The transport-agnostic announce request/response model shared by the HTTP and
//  UDP tracker clients.
//

/// The event qualifier on a tracker announce (BEP-3 / BEP-15).
enum AnnounceEvent: Sendable, Equatable {
    case none
    case started
    case completed
    case stopped

    /// The BEP-15 numeric code (`0 none, 1 completed, 2 started, 3 stopped`).
    var udpCode: UInt32 {
        switch self {
        case .none: return 0
        case .completed: return 1
        case .started: return 2
        case .stopped: return 3
        }
    }

    /// The HTTP `event=` query value (`nil` for `.none`).
    var httpValue: String? {
        switch self {
        case .none: return nil
        case .started: return "started"
        case .completed: return "completed"
        case .stopped: return "stopped"
        }
    }
}

/// A tracker announce request.
struct AnnounceRequest: Sendable {
    let infoHash: InfoHash
    let peerID: PeerID
    /// Our listen port (or 0).
    let port: UInt16
    let uploaded: Int64
    let downloaded: Int64
    /// Bytes still needed (0 when seeding/complete).
    let left: Int64
    let event: AnnounceEvent
    /// How many peers we want back (BEP-15 `-1` default when negative).
    let numWant: Int
    /// A client-chosen key that stays stable across announces (BEP-15/BEP-7).
    let key: UInt32

    init(
        infoHash: InfoHash,
        peerID: PeerID,
        port: UInt16,
        uploaded: Int64 = 0,
        downloaded: Int64 = 0,
        left: Int64,
        event: AnnounceEvent = .none,
        numWant: Int = 50,
        key: UInt32
    ) {
        self.infoHash = infoHash
        self.peerID = peerID
        self.port = port
        self.uploaded = uploaded
        self.downloaded = downloaded
        self.left = left
        self.event = event
        self.numWant = numWant
        self.key = key
    }
}

/// A parsed tracker announce response.
struct AnnounceResponse: Sendable, Equatable {
    /// Seconds the client should wait before re-announcing.
    let interval: Int
    /// The tracker's minimum re-announce interval, if provided.
    let minInterval: Int?
    let seeders: Int?
    let leechers: Int?
    let peers: [PeerAddress]
    /// A non-fatal warning the tracker returned, if any.
    let warning: String?
    /// A fatal failure reason the tracker returned, if any.
    let failure: String?

    init(
        interval: Int,
        minInterval: Int? = nil,
        seeders: Int? = nil,
        leechers: Int? = nil,
        peers: [PeerAddress] = [],
        warning: String? = nil,
        failure: String? = nil
    ) {
        self.interval = interval
        self.minInterval = minInterval
        self.seeders = seeders
        self.leechers = leechers
        self.peers = peers
        self.warning = warning
        self.failure = failure
    }
}

/// Errors raised by tracker clients.
enum TrackerError: Error, Sendable, Equatable {
    case invalidURL(String)
    case unsupportedScheme(String)
    case transport(String)
    case malformedResponse(String)
    case trackerFailure(String)
    case transactionMismatch
    case timedOut
}
