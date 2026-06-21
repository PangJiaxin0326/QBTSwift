//
//  SessionEvent.swift
//  TorrentKit — Core
//

/// An event emitted on `Session.events()`.
///
/// The adapter maps these to the app's `TorrentEngineEvent`. The stream is
/// multicast: each caller gets its own buffered continuation.
public enum SessionEvent: Sendable {
    case added(TorrentStatus)
    case started(TorrentStatus)
    case stopped(TorrentStatus)
    /// Periodic refresh and on meaningful change.
    case updated(TorrentStatus)
    case metadataReceived(TorrentStatus)
    /// Download complete (now seeding).
    case finished(TorrentStatus)
    case removed(InfoHash, deletingFiles: Bool)
    case error(InfoHash?, TorrentKitError)
}
