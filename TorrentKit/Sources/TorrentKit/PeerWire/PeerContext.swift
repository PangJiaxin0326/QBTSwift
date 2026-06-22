//
//  PeerContext.swift
//  TorrentKit — PeerWire
//
//  The immutable, shared context a peer connection needs. Mutable per-peer state
//  lives in the connection actor; this carries the torrent identity, our peer id,
//  the (optional) metainfo and piece store, the rate limiter, and config knobs.
//

import Foundation

/// Immutable context shared by all of a torrent's peer connections.
struct PeerContext: Sendable {
    /// The torrent's info-hash (known even before metadata for magnets).
    let infoHash: InfoHash
    /// Our local peer id.
    let localPeerID: PeerID
    /// The parsed metainfo, or `nil` for a magnet before metadata arrives.
    let metainfo: TorrentMetainfo?
    /// The on-disk store, or `nil` before metadata.
    let pieceStore: PieceStore?
    /// The shared rate limiter.
    let rateLimiter: RateLimiter
    /// The extended-handshake `v` string / tracker UA.
    let userAgent: String
    /// Per-peer outstanding-request cap.
    let perPeerRequestCap: Int
    /// Our advertised listen port (0 if none).
    let listenPort: UInt16
    /// MSE/PE encryption policy (BEP-8) for outbound peers.
    let encryptionPolicy: EncryptionPolicy

    init(
        infoHash: InfoHash,
        localPeerID: PeerID,
        metainfo: TorrentMetainfo?,
        pieceStore: PieceStore?,
        rateLimiter: RateLimiter,
        userAgent: String,
        perPeerRequestCap: Int,
        listenPort: UInt16,
        encryptionPolicy: EncryptionPolicy = .disabled
    ) {
        self.infoHash = infoHash
        self.localPeerID = localPeerID
        self.metainfo = metainfo
        self.pieceStore = pieceStore
        self.rateLimiter = rateLimiter
        self.userAgent = userAgent
        self.perPeerRequestCap = perPeerRequestCap
        self.listenPort = listenPort
        self.encryptionPolicy = encryptionPolicy
    }
}
