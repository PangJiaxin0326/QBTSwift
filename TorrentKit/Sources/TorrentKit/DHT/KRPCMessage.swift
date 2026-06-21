//
//  KRPCMessage.swift
//  TorrentKit — DHT
//
//  KRPC: the bencoded request/response protocol the mainline DHT speaks over UDP
//  (BEP-5). Every datagram is a bencoded dict keyed by `t` (transaction id), `y`
//  (message kind: `q` query / `r` response / `e` error), plus the kind-specific
//  payload. This file is pure codec — no sockets — so it is golden-vector testable.
//
//  Wire shapes:
//    query:    { "t": <txn>, "y": "q", "q": <name>, "a": { "id": <20>, ... } }
//    response: { "t": <txn>, "y": "r", "r": { "id": <20>, ... } }
//    error:    { "t": <txn>, "y": "e", "e": [ <code:int>, <message:str> ] }
//
//  Compact encodings:
//    node info (IPv4): 26 bytes = 20-byte id ‖ 4-byte IP ‖ 2-byte port (big-endian)
//    peer (IPv4):       6 bytes = 4-byte IP ‖ 2-byte port (big-endian)
//

import Foundation

/// A contact: a node's id paired with its network endpoint. The unit of compact
/// node info exchanged in `find_node`/`get_peers` responses.
struct DHTContact: Hashable, Sendable {
    let id: DHTNodeID
    let address: PeerAddress
}

/// The KRPC query names we send and recognize.
enum KRPCQueryName: String, Sendable {
    case ping
    case findNode = "find_node"
    case getPeers = "get_peers"
    case announcePeer = "announce_peer"
}

/// A decoded KRPC message: either a query we received, a response to a query we
/// sent, or an error. Encoding produces canonical bencode bytes.
enum KRPCMessage: Sendable {
    case query(transactionID: [UInt8], query: KRPCQuery)
    case response(transactionID: [UInt8], response: KRPCResponse)
    case error(transactionID: [UInt8], code: Int, message: String)

    /// The transaction id, common to every message kind.
    var transactionID: [UInt8] {
        switch self {
        case let .query(t, _): return t
        case let .response(t, _): return t
        case let .error(t, _, _): return t
        }
    }
}

/// The argument payload of a query we send or answer.
enum KRPCQuery: Sendable {
    /// `ping { id }`.
    case ping(id: DHTNodeID)
    /// `find_node { id, target }`.
    case findNode(id: DHTNodeID, target: DHTNodeID)
    /// `get_peers { id, info_hash }`.
    case getPeers(id: DHTNodeID, infoHash: InfoHash)
    /// `announce_peer { id, info_hash, port, token, implied_port }`.
    case announcePeer(id: DHTNodeID, infoHash: InfoHash, port: UInt16, token: [UInt8], impliedPort: Bool)

    var name: KRPCQueryName {
        switch self {
        case .ping: return .ping
        case .findNode: return .findNode
        case .getPeers: return .getPeers
        case .announcePeer: return .announcePeer
        }
    }

    /// The querying node's own id (the `id` argument present in every query).
    var senderID: DHTNodeID {
        switch self {
        case let .ping(id): return id
        case let .findNode(id, _): return id
        case let .getPeers(id, _): return id
        case let .announcePeer(id, _, _, _, _): return id
        }
    }
}

/// The return payload of a response we receive or send.
struct KRPCResponse: Sendable {
    /// The responding node's id (always present).
    let id: DHTNodeID
    /// Compact node info (`find_node`, and `get_peers` when no peers are stored).
    let nodes: [DHTContact]
    /// Compact peers (`get_peers` `values`).
    let values: [PeerAddress]
    /// The write token for a later `announce_peer` (`get_peers`).
    let token: [UInt8]?

    init(id: DHTNodeID, nodes: [DHTContact] = [], values: [PeerAddress] = [], token: [UInt8]? = nil) {
        self.id = id
        self.nodes = nodes
        self.values = values
        self.token = token
    }
}

// MARK: - Errors

enum KRPCDecodeError: Error, Sendable, Equatable {
    case notADictionary
    case missingTransactionID
    case missingMessageType
    case unknownMessageType([UInt8])
    case missingQueryName
    case unknownQuery(String)
    case missingArguments
    case missingField(String)
    case badNodeID
    case badInfoHash
    case badError
    case bencode
}

// MARK: - Encoding

extension KRPCMessage {
    /// Serializes to canonical bencode (keys sorted by the encoder).
    func encoded() -> [UInt8] {
        Bencode.encode(bencodeValue())
    }

    func bencodeValue() -> BencodeValue {
        switch self {
        case let .query(transactionID, query):
            var entries: [BencodeDictEntry] = [
                .init(key: Array("t".utf8), value: .bytes(transactionID)),
                .init(key: Array("y".utf8), value: .string("q")),
                .init(key: Array("q".utf8), value: .string(query.name.rawValue)),
                .init(key: Array("a".utf8), value: query.argumentsValue()),
            ]
            entries.sort { Bencode.Parser.keyLess($0.key, $1.key) }
            return .dictionary(entries)

        case let .response(transactionID, response):
            var entries: [BencodeDictEntry] = [
                .init(key: Array("t".utf8), value: .bytes(transactionID)),
                .init(key: Array("y".utf8), value: .string("r")),
                .init(key: Array("r".utf8), value: response.returnValue()),
            ]
            entries.sort { Bencode.Parser.keyLess($0.key, $1.key) }
            return .dictionary(entries)

        case let .error(transactionID, code, message):
            var entries: [BencodeDictEntry] = [
                .init(key: Array("t".utf8), value: .bytes(transactionID)),
                .init(key: Array("y".utf8), value: .string("e")),
                .init(key: Array("e".utf8), value: .list([.integer(Int64(code)), .string(message)])),
            ]
            entries.sort { Bencode.Parser.keyLess($0.key, $1.key) }
            return .dictionary(entries)
        }
    }
}

extension KRPCQuery {
    func argumentsValue() -> BencodeValue {
        var entries: [BencodeDictEntry] = [
            .init(key: Array("id".utf8), value: .bytes(senderID.bytes)),
        ]
        switch self {
        case .ping:
            break
        case let .findNode(_, target):
            entries.append(.init(key: Array("target".utf8), value: .bytes(target.bytes)))
        case let .getPeers(_, infoHash):
            entries.append(.init(key: Array("info_hash".utf8), value: .bytes(infoHash.bytes)))
        case let .announcePeer(_, infoHash, port, token, impliedPort):
            entries.append(.init(key: Array("info_hash".utf8), value: .bytes(infoHash.bytes)))
            entries.append(.init(key: Array("port".utf8), value: .integer(Int64(port))))
            entries.append(.init(key: Array("token".utf8), value: .bytes(token)))
            entries.append(.init(key: Array("implied_port".utf8), value: .integer(impliedPort ? 1 : 0)))
        }
        return .dictionary(entries)
    }
}

extension KRPCResponse {
    func returnValue() -> BencodeValue {
        var entries: [BencodeDictEntry] = [
            .init(key: Array("id".utf8), value: .bytes(id.bytes)),
        ]
        if !nodes.isEmpty {
            entries.append(.init(key: Array("nodes".utf8), value: .bytes(KRPCCodec.encodeCompactNodes(nodes))))
        }
        if !values.isEmpty {
            let peerStrings = values.map { BencodeValue.bytes(KRPCCodec.encodeCompactPeer($0)) }
            entries.append(.init(key: Array("values".utf8), value: .list(peerStrings)))
        }
        if let token {
            entries.append(.init(key: Array("token".utf8), value: .bytes(token)))
        }
        return .dictionary(entries)
    }
}

// MARK: - Decoding

extension KRPCMessage {
    /// Decodes a KRPC datagram. Throws `KRPCDecodeError` on any structural problem.
    static func decode(_ bytes: [UInt8]) throws(KRPCDecodeError) -> KRPCMessage {
        let root: BencodeValue
        do {
            root = try Bencode.decode(bytes)
        } catch {
            throw .bencode
        }
        guard root.dictionaryValue != nil else { throw .notADictionary }
        guard let transactionID = root["t"]?.bytesValue else { throw .missingTransactionID }
        guard let typeBytes = root["y"]?.bytesValue, typeBytes.count == 1 else { throw .missingMessageType }

        switch typeBytes[0] {
        case UInt8(ascii: "q"):
            let query = try decodeQuery(root)
            return .query(transactionID: transactionID, query: query)
        case UInt8(ascii: "r"):
            guard let r = root["r"] else { throw .missingField("r") }
            let response = try decodeResponse(r)
            return .response(transactionID: transactionID, response: response)
        case UInt8(ascii: "e"):
            guard let list = root["e"]?.listValue, list.count >= 2,
                  let code = list[0].integerValue,
                  let message = list[1].stringValue else { throw .badError }
            return .error(transactionID: transactionID, code: Int(code), message: message)
        default:
            throw .unknownMessageType(typeBytes)
        }
    }

    private static func decodeQuery(_ root: BencodeValue) throws(KRPCDecodeError) -> KRPCQuery {
        guard let name = root["q"]?.stringValue else { throw .missingQueryName }
        guard let args = root["a"] else { throw .missingArguments }
        guard let idBytes = args["id"]?.bytesValue, let id = DHTNodeID(bytes: idBytes) else { throw .badNodeID }

        switch KRPCQueryName(rawValue: name) {
        case .ping:
            return .ping(id: id)
        case .findNode:
            guard let targetBytes = args["target"]?.bytesValue, let target = DHTNodeID(bytes: targetBytes) else {
                throw .missingField("target")
            }
            return .findNode(id: id, target: target)
        case .getPeers:
            guard let hashBytes = args["info_hash"]?.bytesValue, let infoHash = InfoHash(bytes: hashBytes) else {
                throw .badInfoHash
            }
            return .getPeers(id: id, infoHash: infoHash)
        case .announcePeer:
            guard let hashBytes = args["info_hash"]?.bytesValue, let infoHash = InfoHash(bytes: hashBytes) else {
                throw .badInfoHash
            }
            guard let token = args["token"]?.bytesValue else { throw .missingField("token") }
            let impliedPort = (args["implied_port"]?.integerValue ?? 0) != 0
            let portField = args["port"]?.integerValue
            // With implied_port, responders use the datagram source port; the `port`
            // field may then be absent. Default to 0 — the responder substitutes the
            // observed source port.
            let port = UInt16(clamping: portField ?? 0)
            return .announcePeer(id: id, infoHash: infoHash, port: port, token: token, impliedPort: impliedPort)
        case nil:
            throw .unknownQuery(name)
        }
    }

    private static func decodeResponse(_ r: BencodeValue) throws(KRPCDecodeError) -> KRPCResponse {
        guard let idBytes = r["id"]?.bytesValue, let id = DHTNodeID(bytes: idBytes) else { throw .badNodeID }
        var nodes: [DHTContact] = []
        if let nodeBytes = r["nodes"]?.bytesValue {
            nodes = KRPCCodec.parseCompactNodes(nodeBytes)
        }
        var values: [PeerAddress] = []
        if let list = r["values"]?.listValue {
            for entry in list {
                if let peerBytes = entry.bytesValue, let peer = KRPCCodec.parseCompactPeer(peerBytes) {
                    values.append(peer)
                }
            }
        }
        let token = r["token"]?.bytesValue
        return KRPCResponse(id: id, nodes: nodes, values: values, token: token)
    }
}

// MARK: - Compact node/peer codec

/// Pure compact-info encoders/parsers (26-byte IPv4 node info, 6-byte IPv4 peer).
enum KRPCCodec {
    /// Encodes one contact as 26 bytes: 20-byte id ‖ 4-byte IPv4 ‖ 2-byte port.
    /// Returns `nil` for a non-IPv4 host (we only emit IPv4 compact info).
    static func encodeCompactNode(_ contact: DHTContact) -> [UInt8]? {
        guard let ip = parseIPv4(contact.address.host) else { return nil }
        var out = contact.id.bytes
        out.append(contentsOf: ip)
        out.append(UInt8(contact.address.port >> 8))
        out.append(UInt8(contact.address.port & 0xFF))
        return out
    }

    /// Concatenates compact node info for every IPv4 contact (others dropped).
    static func encodeCompactNodes(_ contacts: [DHTContact]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(contacts.count * 26)
        for contact in contacts {
            if let encoded = encodeCompactNode(contact) { out.append(contentsOf: encoded) }
        }
        return out
    }

    /// Parses concatenated 26-byte IPv4 node-info records.
    static func parseCompactNodes(_ bytes: [UInt8]) -> [DHTContact] {
        var contacts: [DHTContact] = []
        var i = 0
        while i + 26 <= bytes.count {
            let idBytes = Array(bytes[i..<(i + 20)])
            let host = "\(bytes[i + 20]).\(bytes[i + 21]).\(bytes[i + 22]).\(bytes[i + 23])"
            let port = UInt16(bytes[i + 24]) << 8 | UInt16(bytes[i + 25])
            if let id = DHTNodeID(bytes: idBytes) {
                contacts.append(DHTContact(id: id, address: PeerAddress(host: host, port: port)))
            }
            i += 26
        }
        return contacts
    }

    /// Encodes one peer as a 6-byte IPv4 record (4-byte IP ‖ 2-byte port). A
    /// non-IPv4 host encodes its IP as zeros (callers filter to IPv4 first).
    static func encodeCompactPeer(_ peer: PeerAddress) -> [UInt8] {
        let ip = parseIPv4(peer.host) ?? [0, 0, 0, 0]
        var out = ip
        out.append(UInt8(peer.port >> 8))
        out.append(UInt8(peer.port & 0xFF))
        return out
    }

    /// Parses one 6-byte IPv4 compact peer record.
    static func parseCompactPeer(_ bytes: [UInt8]) -> PeerAddress? {
        guard bytes.count >= 6 else { return nil }
        let host = "\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])"
        let port = UInt16(bytes[4]) << 8 | UInt16(bytes[5])
        return PeerAddress(host: host, port: port)
    }

    /// Parses a dotted-quad IPv4 literal into 4 bytes, or `nil`.
    static func parseIPv4(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(4)
        for part in parts {
            guard let value = UInt8(part) else { return nil }
            out.append(value)
        }
        return out
    }
}
