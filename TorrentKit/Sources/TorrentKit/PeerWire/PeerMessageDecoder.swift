//
//  PeerMessageDecoder.swift
//  TorrentKit — PeerWire
//
//  A length-prefix framer that buffers bytes across socket receive callbacks and
//  yields complete `PeerMessage`s. Handles partial reads and coalesced frames
//  (multiple messages arriving in one chunk, or one message split across chunks).
//

/// Accumulates raw bytes from a peer socket and emits framed `PeerMessage`s.
///
/// Not an actor: it holds no shared state of its own and is always driven from a
/// single owning task (the `PeerConnection`). It is a `struct` so the owner keeps
/// it as private mutable state.
struct PeerMessageDecoder {
    private var buffer: [UInt8] = []

    /// Appends freshly received bytes and returns every complete message now
    /// available, in order. Incomplete trailing bytes stay buffered for next time.
    ///
    /// - Throws: ``PeerWireError`` if a length prefix exceeds the frame cap or a
    ///   frame is malformed.
    mutating func push(_ bytes: [UInt8]) throws(PeerWireError) -> [PeerMessage] {
        buffer.append(contentsOf: bytes)
        var messages: [PeerMessage] = []
        while true {
            // Need at least the 4-byte length prefix.
            guard buffer.count >= 4 else { break }
            let length = Int(PeerMessage.readUInt32(buffer, at: 0))
            guard length <= PeerMessage.maxFrameLength else {
                throw .frameTooLarge(length)
            }
            // Do we have the whole frame yet?
            guard buffer.count >= 4 + length else { break }
            let frame = Array(buffer[4..<(4 + length)])
            buffer.removeFirst(4 + length)
            messages.append(try PeerMessage.decode(frame: frame))
        }
        return messages
    }

    /// Appends bytes to the buffer **without** framing them into messages.
    ///
    /// Used to stash bytes the peer coalesced after its handshake (e.g. its
    /// extension handshake / bitfield) when we are not yet ready to dispatch
    /// messages — the owning connection frames them later via ``drainBuffered()``.
    ///
    /// This must NOT frame eagerly: ``push(_:)`` removes framed messages from the
    /// buffer and returns them, so framing here and discarding the result would
    /// silently drop those coalesced messages.
    mutating func buffer(_ bytes: [UInt8]) {
        buffer.append(contentsOf: bytes)
    }

    /// Frames any complete messages already in the buffer without adding bytes.
    ///
    /// Used after the handshake to process messages that arrived coalesced with
    /// it (so we don't block on the socket for bytes we already hold).
    mutating func drainBuffered() throws(PeerWireError) -> [PeerMessage] {
        try push([])
    }

    /// The number of buffered bytes not yet forming a complete frame.
    var bufferedByteCount: Int { buffer.count }
}
