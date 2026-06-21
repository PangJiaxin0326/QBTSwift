//
//  PeerInfo.swift
//  TorrentKit — Core
//

/// Connection-state flags for a peer, rendered to a short string by the adapter.
public struct PeerFlags: OptionSet, Sendable, Hashable {
    public let rawValue: UInt16
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    /// The remote peer is interested in pieces we have.
    public static let interested = PeerFlags(rawValue: 1 << 0)
    /// We are choking the remote peer (not sending data).
    public static let choked = PeerFlags(rawValue: 1 << 1)
    /// We are interested in pieces the remote peer has.
    public static let interesting = PeerFlags(rawValue: 1 << 2)
    /// The remote peer is choking us (not sending data).
    public static let choking = PeerFlags(rawValue: 1 << 3)
    /// The connection was initiated by the remote peer (inbound).
    public static let incoming = PeerFlags(rawValue: 1 << 4)
    /// The remote peer is a seed (has the complete torrent).
    public static let seed = PeerFlags(rawValue: 1 << 5)
}

/// A snapshot of a connected peer's identity and transfer state.
public struct PeerInfo: Sendable, Hashable {
    /// The peer's network endpoint.
    public let address: PeerAddress
    /// The peer's client software name, decoded from its peer id when possible.
    public let clientName: String
    /// The peer's completion fraction in `0...1`.
    public let progress: Double
    /// Bytes per second we are downloading from this peer.
    public let downloadRate: Int64
    /// Bytes per second we are uploading to this peer.
    public let uploadRate: Int64
    /// Connection-state flags.
    public let flags: PeerFlags
    /// Whether the peer is a seed.
    public let isSeed: Bool

    public init(
        address: PeerAddress,
        clientName: String,
        progress: Double,
        downloadRate: Int64,
        uploadRate: Int64,
        flags: PeerFlags,
        isSeed: Bool
    ) {
        self.address = address
        self.clientName = clientName
        self.progress = progress
        self.downloadRate = downloadRate
        self.uploadRate = uploadRate
        self.flags = flags
        self.isSeed = isSeed
    }
}
