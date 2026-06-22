//
//  InboundRouter.swift
//  TorrentKit — PeerWire
//
//  The parsed handshake read off an inbound connection, with any trailing
//  message-stream bytes, so the resulting `PeerConnection` does not re-read them.
//  Inbound connections are peeked and routed in `Session.handleInbound` (plaintext
//  vs MSE/PE), which produces this value for the matched torrent's
//  `acceptInbound`.
//

/// A handshake read off an inbound connection, with any trailing stream bytes.
struct PrefetchedHandshake: Sendable {
    let handshake: Handshake
    /// Bytes received after the 68-byte handshake (belong to the message stream).
    let trailing: [UInt8]
}
