//
//  TrackerInfo.swift
//  TorrentKit — Core
//

import Foundation

/// The contact status of a tracker. Maps to the app's `TrackerStatus`.
public enum TrackerStatus: Sendable, Hashable {
    case disabled
    case notContacted
    case working
    case updating
    case warning
    case error
}

/// A snapshot of one tracker's state for a torrent.
public struct TrackerInfo: Sendable, Hashable {
    /// The tracker announce URL.
    public let url: String
    /// The tracker's tier (0-based; lower tiers are tried first).
    public let tier: Int
    /// The current contact status.
    public let status: TrackerStatus
    /// A human-readable message from the tracker (warning/failure reason), if any.
    public let message: String?
    /// The number of seeders the tracker reported, if known.
    public let seeds: Int
    /// The number of leechers the tracker reported, if known.
    public let leeches: Int
    /// The total number of peers the tracker reported, if known.
    public let peers: Int
    /// When the next announce is scheduled, if known.
    public let nextAnnounce: Date?

    public init(
        url: String,
        tier: Int,
        status: TrackerStatus,
        message: String? = nil,
        seeds: Int = 0,
        leeches: Int = 0,
        peers: Int = 0,
        nextAnnounce: Date? = nil
    ) {
        self.url = url
        self.tier = tier
        self.status = status
        self.message = message
        self.seeds = seeds
        self.leeches = leeches
        self.peers = peers
        self.nextAnnounce = nextAnnounce
    }
}
