//
//  PeerMessage.swift
//  TorrentKit — PeerWire
//
//  The BEP-3 length-prefixed peer message stream, plus the BEP-10 `.extended`
//  carrier. Each message on the wire is a 4-byte big-endian length prefix, then
//  (unless keep-alive) a 1-byte id, then the payload.
//

/// A single BEP-3 (+ BEP-10) peer-wire message.
public enum PeerMessage: Sendable, Equatable {
    /// Length-prefix 0; no id. A liveness ping.
    case keepAlive
    /// id 0.
    case choke
    /// id 1.
    case unchoke
    /// id 2.
    case interested
    /// id 3.
    case notInterested
    /// id 4 — piece index we now have.
    case have(Int)
    /// id 5 — our piece bitfield (MSB-first wire bytes).
    case bitfield([UInt8])
    /// id 6 — request a block.
    case request(BlockRequest)
    /// id 7 — a delivered block: `(piece index, begin offset, block bytes)`.
    case piece(index: Int, begin: Int, block: [UInt8])
    /// id 8 — cancel a previously requested block.
    case cancel(BlockRequest)
    /// id 9 — DHT listen port (parsed and surfaced; otherwise ignored).
    case port(UInt16)
    /// id 20 — BEP-10 extended message carrier (extended id + bencoded payload).
    case extended(id: UInt8, payload: [UInt8])

    /// The BEP-3 / BEP-10 message ids.
    enum ID: UInt8 {
        case choke = 0
        case unchoke = 1
        case interested = 2
        case notInterested = 3
        case have = 4
        case bitfield = 5
        case request = 6
        case piece = 7
        case cancel = 8
        case port = 9
        case extended = 20
    }

    /// A defensive cap on a single frame's length prefix (block + small header).
    /// Blocks are 16 KiB; we allow generous headroom for bitfields/metadata pieces.
    static let maxFrameLength = 1 << 20  // 1 MiB

    /// Encodes the message including its 4-byte big-endian length prefix.
    public func encode() -> [UInt8] {
        switch self {
        case .keepAlive:
            return [0, 0, 0, 0]

        case .choke:
            return Self.framed(id: .choke, payload: [])
        case .unchoke:
            return Self.framed(id: .unchoke, payload: [])
        case .interested:
            return Self.framed(id: .interested, payload: [])
        case .notInterested:
            return Self.framed(id: .notInterested, payload: [])

        case let .have(index):
            return Self.framed(id: .have, payload: Self.uint32(index))

        case let .bitfield(bytes):
            return Self.framed(id: .bitfield, payload: bytes)

        case let .request(req):
            var payload = Self.uint32(req.piece)
            payload += Self.uint32(req.offset)
            payload += Self.uint32(req.length)
            return Self.framed(id: .request, payload: payload)

        case let .piece(index, begin, block):
            var payload = Self.uint32(index)
            payload += Self.uint32(begin)
            payload += block
            return Self.framed(id: .piece, payload: payload)

        case let .cancel(req):
            var payload = Self.uint32(req.piece)
            payload += Self.uint32(req.offset)
            payload += Self.uint32(req.length)
            return Self.framed(id: .cancel, payload: payload)

        case let .port(port):
            return Self.framed(id: .port, payload: [UInt8(port >> 8), UInt8(port & 0xFF)])

        case let .extended(extendedID, payload):
            return Self.framed(id: .extended, payload: [extendedID] + payload)
        }
    }

    /// Decodes a single message from its *payload* frame (id byte + payload, the
    /// bytes after the 4-byte length prefix). An empty frame is a keep-alive.
    static func decode(frame: [UInt8]) throws(PeerWireError) -> PeerMessage {
        guard let first = frame.first else { return .keepAlive }
        guard let id = ID(rawValue: first) else {
            throw .malformedMessage("unknown id \(first)")
        }
        let payload = Array(frame.dropFirst())
        switch id {
        case .choke: return .choke
        case .unchoke: return .unchoke
        case .interested: return .interested
        case .notInterested: return .notInterested

        case .have:
            guard payload.count == 4 else { throw .malformedMessage("have payload") }
            return .have(Int(readUInt32(payload, at: 0)))

        case .bitfield:
            return .bitfield(payload)

        case .request:
            guard payload.count == 12 else { throw .malformedMessage("request payload") }
            return .request(BlockRequest(
                piece: Int(readUInt32(payload, at: 0)),
                offset: Int(readUInt32(payload, at: 4)),
                length: Int(readUInt32(payload, at: 8))
            ))

        case .piece:
            guard payload.count >= 8 else { throw .malformedMessage("piece payload") }
            let index = Int(readUInt32(payload, at: 0))
            let begin = Int(readUInt32(payload, at: 4))
            let block = Array(payload[8...])
            return .piece(index: index, begin: begin, block: block)

        case .cancel:
            guard payload.count == 12 else { throw .malformedMessage("cancel payload") }
            return .cancel(BlockRequest(
                piece: Int(readUInt32(payload, at: 0)),
                offset: Int(readUInt32(payload, at: 4)),
                length: Int(readUInt32(payload, at: 8))
            ))

        case .port:
            guard payload.count == 2 else { throw .malformedMessage("port payload") }
            return .port(UInt16(payload[0]) << 8 | UInt16(payload[1]))

        case .extended:
            guard let extendedID = payload.first else { throw .malformedMessage("extended id") }
            return .extended(id: extendedID, payload: Array(payload.dropFirst()))
        }
    }

    // MARK: - Byte helpers

    /// Frames an id + payload with a 4-byte big-endian length prefix.
    private static func framed(id: ID, payload: [UInt8]) -> [UInt8] {
        let length = UInt32(1 + payload.count)
        var out = uint32(length)
        out.append(id.rawValue)
        out.append(contentsOf: payload)
        return out
    }

    /// Big-endian 4-byte encoding of a non-negative integer.
    static func uint32(_ value: Int) -> [UInt8] {
        uint32(UInt32(truncatingIfNeeded: value))
    }

    static func uint32(_ value: UInt32) -> [UInt8] {
        [
            UInt8((value >> 24) & 0xFF),
            UInt8((value >> 16) & 0xFF),
            UInt8((value >> 8) & 0xFF),
            UInt8(value & 0xFF),
        ]
    }

    /// Reads a big-endian 4-byte integer from `bytes` at `offset`.
    static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24
            | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8
            | UInt32(bytes[offset + 3])
    }
}
