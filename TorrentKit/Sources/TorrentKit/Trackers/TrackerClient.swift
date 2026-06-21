//
//  TrackerClient.swift
//  TorrentKit — Trackers
//
//  The common tracker-client protocol plus shared codecs: BEP-23 compact-peer
//  parsing (IPv4 6-byte / IPv6 18-byte records and the legacy dict form) and
//  raw-byte percent-encoding for HTTP announce parameters.
//

import Foundation

/// A tracker transport that announces and returns peers.
protocol TrackerClient: Sendable {
    /// Announces and parses the response.
    func announce(_ request: AnnounceRequest) async throws -> AnnounceResponse
}

/// Shared tracker codecs.
enum TrackerCodec {
    /// Percent-encodes raw bytes for an HTTP announce query parameter.
    ///
    /// BEP-3 requires the `info_hash` and `peer_id` be the **raw 20 bytes**
    /// percent-encoded byte-by-byte (not the UTF-8 of any string form). Only the
    /// RFC 3986 unreserved set is left literal; everything else is `%XX`.
    static func percentEncode(bytes: [UInt8]) -> String {
        // Unreserved per RFC 3986: ALPHA / DIGIT / "-" / "." / "_" / "~".
        var out = String()
        out.reserveCapacity(bytes.count * 3)
        for byte in bytes {
            if isUnreserved(byte) {
                out.unicodeScalars.append(Unicode.Scalar(byte))
            } else {
                out.append("%")
                out.append(Self.hexDigits[Int(byte >> 4)])
                out.append(Self.hexDigits[Int(byte & 0x0F)])
            }
        }
        return out
    }

    private static let hexDigits: [Character] = Array("0123456789ABCDEF")

    private static func isUnreserved(_ byte: UInt8) -> Bool {
        switch byte {
        case 0x41...0x5A, 0x61...0x7A, 0x30...0x39: return true  // ALPHA / DIGIT
        case 0x2D, 0x2E, 0x5F, 0x7E: return true                // - . _ ~
        default: return false
        }
    }

    /// Parses a compact IPv4 peer list (BEP-23): 6-byte records `IP(4)‖port(2)`.
    static func parseCompactPeers4(_ bytes: [UInt8]) -> [PeerAddress] {
        var peers: [PeerAddress] = []
        var i = 0
        while i + 6 <= bytes.count {
            let host = "\(bytes[i]).\(bytes[i + 1]).\(bytes[i + 2]).\(bytes[i + 3])"
            let port = UInt16(bytes[i + 4]) << 8 | UInt16(bytes[i + 5])
            peers.append(PeerAddress(host: host, port: port))
            i += 6
        }
        return peers
    }

    /// Parses a compact IPv6 peer list (BEP-7): 18-byte records `IP(16)‖port(2)`.
    static func parseCompactPeers6(_ bytes: [UInt8]) -> [PeerAddress] {
        var peers: [PeerAddress] = []
        var i = 0
        while i + 18 <= bytes.count {
            var groups: [String] = []
            for g in 0..<8 {
                let hi = bytes[i + g * 2]
                let lo = bytes[i + g * 2 + 1]
                groups.append(String(format: "%x", UInt16(hi) << 8 | UInt16(lo)))
            }
            let host = groups.joined(separator: ":")
            let port = UInt16(bytes[i + 16]) << 8 | UInt16(bytes[i + 17])
            peers.append(PeerAddress(host: host, port: port))
            i += 18
        }
        return peers
    }

    /// Parses the legacy list-of-dicts peer form (`[{ip, port, peer id}, …]`).
    static func parseDictPeers(_ list: [BencodeValue]) -> [PeerAddress] {
        var peers: [PeerAddress] = []
        for entry in list {
            guard let host = entry["ip"]?.stringValue,
                  let port = entry["port"]?.integerValue, port > 0, port <= 65535 else { continue }
            peers.append(PeerAddress(host: host, port: UInt16(port)))
        }
        return peers
    }

    /// Parses a bencoded HTTP tracker response into an `AnnounceResponse`.
    static func parseHTTPResponse(_ bytes: [UInt8]) throws(TrackerError) -> AnnounceResponse {
        let root: BencodeValue
        do {
            root = try Bencode.decode(bytes)
        } catch {
            throw .malformedResponse("bencode")
        }
        if let failure = root["failure reason"]?.stringValue {
            return AnnounceResponse(interval: 0, failure: failure)
        }
        let warning = root["warning message"]?.stringValue
        let interval = Int(root["interval"]?.integerValue ?? 0)
        let minInterval = root["min interval"]?.integerValue.map(Int.init)
        let seeders = root["complete"]?.integerValue.map(Int.init)
        let leechers = root["incomplete"]?.integerValue.map(Int.init)

        var peers: [PeerAddress] = []
        if let peerValue = root["peers"] {
            switch peerValue {
            case let .bytes(compact):
                peers += parseCompactPeers4(compact)
            case let .list(list):
                peers += parseDictPeers(list)
            default:
                break
            }
        }
        if case let .bytes(compact6)? = root["peers6"] {
            peers += parseCompactPeers6(compact6)
        }
        return AnnounceResponse(
            interval: interval,
            minInterval: minInterval,
            seeders: seeders,
            leechers: leechers,
            peers: peers,
            warning: warning
        )
    }
}
