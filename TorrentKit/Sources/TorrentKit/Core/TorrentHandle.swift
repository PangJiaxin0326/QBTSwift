//
//  TorrentHandle.swift
//  TorrentKit — Core
//

/// An opaque, stable identity for a managed torrent.
///
/// Backed by the torrent's ``InfoHash`` (known even for a magnet before metadata
/// arrives). The app keys torrents by this value.
public struct TorrentHandle: Hashable, Sendable, CustomStringConvertible {
    /// The info-hash this handle refers to.
    public let infoHash: InfoHash

    public init(infoHash: InfoHash) {
        self.infoHash = infoHash
    }

    public var description: String { infoHash.hex }
}
