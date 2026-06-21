//
//  TorrentRunState.swift
//  TorrentKit — Core
//

/// The engine's native per-torrent state machine.
///
/// The first eight cases map 1:1 onto the libtorrent state strings the old C++
/// bridge emitted; the adapter translates these (plus paused/forced/rate flags)
/// into the app's richer `TorrentState`. ``stopped`` and ``error(_:)`` are
/// engine-only additions.
public enum TorrentRunState: Sendable, Hashable {
    case queuedForChecking
    case checkingFiles
    case downloadingMetadata
    case downloading
    case finished
    case seeding
    case allocating
    case checkingResumeData

    /// The torrent is not running (paused/stopped by the user or never started).
    case stopped
    /// The torrent is in an error state with a human-readable message.
    case error(String)
}
