//
//  PeerToken.swift
//  TorrentKit — PiecePicker
//
//  A lightweight, stable per-connection key used by the picker to attribute
//  availability and in-flight requests without holding a reference to the
//  connection actor.
//

/// A lightweight identity for a peer connection within the picker.
struct PeerToken: Hashable, Sendable {
    /// A monotonically assigned id, unique within a torrent's lifetime.
    let value: Int

    init(_ value: Int) { self.value = value }
}
