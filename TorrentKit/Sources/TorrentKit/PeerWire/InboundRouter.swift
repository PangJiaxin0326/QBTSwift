//
//  InboundRouter.swift
//  TorrentKit — PeerWire
//
//  Reads the BEP-3 handshake off a freshly accepted inbound connection so the
//  session can route it to the torrent that serves its info-hash. The parsed
//  handshake plus any trailing message-stream bytes are passed on so the
//  resulting `PeerConnection` does not re-read them.
//

/// A handshake read off an inbound connection, with any trailing stream bytes.
struct PrefetchedHandshake: Sendable {
    let handshake: Handshake
    /// Bytes received after the 68-byte handshake (belong to the message stream).
    let trailing: [UInt8]
}

/// Reads inbound handshakes for routing.
enum InboundRouter {
    /// Reads exactly one handshake (plus any coalesced trailing bytes).
    ///
    /// - Throws: ``PeerWireError`` on EOF or a malformed handshake.
    static func readHandshake(transport: PeerTransport) async throws -> PrefetchedHandshake {
        var buffer: [UInt8] = []
        while buffer.count < Handshake.byteCount {
            guard let chunk = try await transport.receive() else {
                throw PeerWireError.connectionClosed
            }
            buffer.append(contentsOf: chunk)
        }
        let handshakeBytes = Array(buffer[0..<Handshake.byteCount])
        let trailing = buffer.count > Handshake.byteCount
            ? Array(buffer[Handshake.byteCount...])
            : []
        let handshake = try Handshake.decode(handshakeBytes)
        return PrefetchedHandshake(handshake: handshake, trailing: trailing)
    }
}
