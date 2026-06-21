//
//  ExtensionHandshake.swift
//  TorrentKit — PeerWire
//
//  BEP-10 extension-protocol handshake (extended message id 0) and the BEP-9
//  ut_metadata control codecs (request/data/reject). The extended handshake's
//  payload is a bencoded dict `{ m: { ut_metadata: N, ... }, metadata_size, v,
//  p, reqq }`. ut_metadata messages are extended messages whose payload is a
//  bencoded control dict, immediately followed (for `data`) by the raw chunk.
//

/// The well-known extension name for BEP-9 metadata transfer.
let utMetadataExtensionName = "ut_metadata"

/// The extended message id 0, reserved by BEP-10 for the handshake itself.
let extensionHandshakeID: UInt8 = 0

/// A parsed/composed BEP-10 extended handshake.
struct ExtensionHandshake: Sendable, Equatable {
    /// The peer's `m` map: extension name → the id the peer wants us to use when
    /// sending it that extension's messages.
    var messageIDs: [String: UInt8]
    /// The total `info` dictionary size in bytes, if advertised (`metadata_size`).
    var metadataSize: Int?
    /// The peer's client version string (`v`), if advertised.
    var clientVersion: String?
    /// The peer's listen port (`p`), if advertised.
    var listenPort: UInt16?
    /// The peer's request-queue depth (`reqq`), if advertised.
    var requestQueueSize: Int?

    init(
        messageIDs: [String: UInt8] = [:],
        metadataSize: Int? = nil,
        clientVersion: String? = nil,
        listenPort: UInt16? = nil,
        requestQueueSize: Int? = nil
    ) {
        self.messageIDs = messageIDs
        self.metadataSize = metadataSize
        self.clientVersion = clientVersion
        self.listenPort = listenPort
        self.requestQueueSize = requestQueueSize
    }

    /// The extended message id the peer assigned to `ut_metadata`, if any.
    var utMetadataID: UInt8? { messageIDs[utMetadataExtensionName] }

    /// Encodes the bencoded payload of the extended handshake (the bytes that
    /// follow the extended id 0 in a `.extended` message).
    func encodePayload() -> [UInt8] {
        var mEntries: [BencodeDictEntry] = []
        for (name, id) in messageIDs.sorted(by: { $0.key < $1.key }) {
            mEntries.append(BencodeDictEntry(key: Array(name.utf8), value: .integer(Int64(id))))
        }
        var root: [BencodeDictEntry] = [
            BencodeDictEntry(key: Array("m".utf8), value: .dictionary(mEntries)),
        ]
        if let metadataSize {
            root.append(BencodeDictEntry(key: Array("metadata_size".utf8), value: .integer(Int64(metadataSize))))
        }
        if let listenPort {
            root.append(BencodeDictEntry(key: Array("p".utf8), value: .integer(Int64(listenPort))))
        }
        if let requestQueueSize {
            root.append(BencodeDictEntry(key: Array("reqq".utf8), value: .integer(Int64(requestQueueSize))))
        }
        if let clientVersion {
            root.append(BencodeDictEntry(key: Array("v".utf8), value: .string(clientVersion)))
        }
        return Bencode.encode(.dictionary(root))
    }

    /// Decodes the bencoded payload of an extended handshake.
    static func decodePayload(_ payload: [UInt8]) throws(PeerWireError) -> ExtensionHandshake {
        let value: BencodeValue
        do {
            // Lenient key order: real-world clients do not all sort their handshake
            // (and `m`) dict keys canonically. This dict is a transient control
            // message, never re-hashed, so accepting any key order is safe and is
            // required for interop — a strict decode would reject conforming peers
            // and abort the BEP-9 metadata fetch.
            value = try Bencode.decodeLenient(payload)
        } catch {
            throw .malformedMessage("extension handshake bencode")
        }
        var messageIDs: [String: UInt8] = [:]
        if let mEntries = value["m"]?.dictionaryValue {
            for entry in mEntries {
                guard let name = String(bytes: entry.key, encoding: .utf8),
                      let id = entry.value.integerValue, id >= 0, id <= 255 else { continue }
                messageIDs[name] = UInt8(id)
            }
        }
        var metadataSize: Int?
        // Clamp `metadata_size` at the accept boundary: a remote peer fully
        // controls this field, and an unbounded value would later overflow the
        // metadata-piece arithmetic or drive a multi-GB allocation. Only accept a
        // sane, fetchable size; an out-of-range value is treated as "not advertised".
        if let size = value["metadata_size"]?.integerValue,
           size > 0, size <= Int64(MetadataExchange.maxMetadataSize) {
            metadataSize = Int(size)
        }
        var listenPort: UInt16?
        if let port = value["p"]?.integerValue, port > 0, port <= 65535 {
            listenPort = UInt16(port)
        }
        var requestQueueSize: Int?
        if let reqq = value["reqq"]?.integerValue, reqq >= 0 {
            requestQueueSize = Int(reqq)
        }
        let clientVersion = value["v"]?.stringValue
        return ExtensionHandshake(
            messageIDs: messageIDs,
            metadataSize: metadataSize,
            clientVersion: clientVersion,
            listenPort: listenPort,
            requestQueueSize: requestQueueSize
        )
    }
}

import Foundation

// MARK: - ut_metadata (BEP-9)

/// A decoded BEP-9 ut_metadata message.
enum UTMetadataMessage: Sendable, Equatable {
    /// `{ msg_type: 0, piece: i }` — request metadata piece `i`.
    case request(piece: Int)
    /// `{ msg_type: 1, piece: i, total_size: n }` ‖ raw chunk.
    case data(piece: Int, totalSize: Int, chunk: [UInt8])
    /// `{ msg_type: 2, piece: i }` — reject piece `i`.
    case reject(piece: Int)

    private enum MsgType: Int64 {
        case request = 0
        case data = 1
        case reject = 2
    }

    /// Encodes the extended-message payload (control dict, then for `data` the
    /// raw chunk). This is the payload that follows the ut_metadata extended id.
    func encodePayload() -> [UInt8] {
        switch self {
        case let .request(piece):
            return Bencode.encode(.dictionary([
                BencodeDictEntry(key: Array("msg_type".utf8), value: .integer(MsgType.request.rawValue)),
                BencodeDictEntry(key: Array("piece".utf8), value: .integer(Int64(piece))),
            ]))
        case let .data(piece, totalSize, chunk):
            var out = Bencode.encode(.dictionary([
                BencodeDictEntry(key: Array("msg_type".utf8), value: .integer(MsgType.data.rawValue)),
                BencodeDictEntry(key: Array("piece".utf8), value: .integer(Int64(piece))),
                BencodeDictEntry(key: Array("total_size".utf8), value: .integer(Int64(totalSize))),
            ]))
            out.append(contentsOf: chunk)
            return out
        case let .reject(piece):
            return Bencode.encode(.dictionary([
                BencodeDictEntry(key: Array("msg_type".utf8), value: .integer(MsgType.reject.rawValue)),
                BencodeDictEntry(key: Array("piece".utf8), value: .integer(Int64(piece))),
            ]))
        }
    }

    /// Decodes a ut_metadata extended-message payload: the leading bencoded
    /// control dict, then (for `data`) the trailing raw chunk.
    static func decodePayload(_ payload: [UInt8]) throws(PeerWireError) -> UTMetadataMessage {
        // The control dict is a prefix; we must find where it ends so the trailing
        // raw bytes (the `data` chunk) are separated out.
        let (value, consumed): (BencodeValue, Int)
        do {
            // Lenient key order (see `ExtensionHandshake.decodePayload`): the
            // ut_metadata control dict is transient and never re-hashed.
            (value, consumed) = try Bencode.decodePrefix(payload, lenientKeyOrder: true)
        } catch {
            throw .malformedMessage("ut_metadata bencode")
        }
        guard let typeRaw = value["msg_type"]?.integerValue,
              let type = MsgType(rawValue: typeRaw),
              let piece = value["piece"]?.integerValue, piece >= 0 else {
            throw .malformedMessage("ut_metadata fields")
        }
        switch type {
        case .request:
            return .request(piece: Int(piece))
        case .reject:
            return .reject(piece: Int(piece))
        case .data:
            guard let totalSize = value["total_size"]?.integerValue, totalSize >= 0 else {
                throw .malformedMessage("ut_metadata total_size")
            }
            let chunk = Array(payload[consumed...])
            return .data(piece: Int(piece), totalSize: Int(totalSize), chunk: chunk)
        }
    }
}
