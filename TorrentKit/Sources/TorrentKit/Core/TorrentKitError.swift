//
//  TorrentKitError.swift
//  TorrentKit — Core
//
//  The engine's typed error tree.
//

/// The typed error surface for TorrentKit operations.
public enum TorrentKitError: Error, Sendable, Equatable {
    /// A magnet URI could not be parsed; the string is a human-readable reason.
    case invalidMagnet(String)
    /// A `.torrent` / metainfo blob was malformed; the string is a reason.
    case invalidMetainfo(String)
    /// A torrent with this info-hash is already managed.
    case duplicate(InfoHash)
    /// No managed torrent has this info-hash.
    case notFound(InfoHash)
    /// A filesystem or I/O failure; the string is a reason.
    case io(String)
    /// A bencode decode/encode failure.
    case bencode(BencodeError)
    /// A piece (or assembled metadata) failed SHA-1 verification.
    case verificationFailed
    /// An operation exceeded its deadline.
    case timedOut
    /// An operation was cancelled.
    case cancelled
    /// A networking failure; the string is a reason.
    case network(String)
}
