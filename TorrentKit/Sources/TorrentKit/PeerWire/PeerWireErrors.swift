//
//  PeerWireErrors.swift
//  TorrentKit — PeerWire
//

/// Errors raised while encoding/decoding or running a peer connection.
enum PeerWireError: Error, Sendable, Equatable {
    /// The handshake was the wrong length or had a bad protocol string / fields.
    case malformedHandshake(String)
    /// The remote's info-hash did not match the torrent we serve.
    case infoHashMismatch
    /// A message frame was malformed (bad id, short payload, oversize).
    case malformedMessage(String)
    /// A length prefix exceeded the safety cap.
    case frameTooLarge(Int)
    /// The connection closed before a complete frame arrived.
    case connectionClosed
    /// The underlying transport failed.
    case transport(String)
    /// An operation timed out.
    case timedOut
    /// The MSE/PE handshake failed under the `.enabled` policy; the carried address
    /// should be redialed once in plaintext (the peer is likely plaintext-only).
    case mseFallbackNeeded(PeerAddress)
}
