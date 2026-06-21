//
//  MagnetLink.swift
//  TorrentKit — Magnet
//
//  Parses `magnet:?…` URIs into an info-hash + display name + tracker list.
//  Tolerant of hex (40 char) and Base32 (32 char) `btih`, multiple `tr=`, and
//  percent-encoding.
//

import Foundation

/// A parsed magnet URI.
public struct MagnetLink: Sendable, Hashable {
    /// The 20-byte info-hash from `xt=urn:btih:…`.
    public let infoHash: InfoHash
    /// The display name from `dn=`, if present.
    public let displayName: String?
    /// The tracker URLs from `tr=` (in order, deduplicated by first occurrence).
    public let trackers: [String]
    /// Peer addresses from `x.pe=` (host:port), if present.
    public let peers: [PeerAddress]
    /// The original URI string.
    public let rawURI: String

    /// Parses a magnet URI.
    ///
    /// - Throws: `TorrentKitError.invalidMagnet` if the scheme is wrong, there is
    ///   no `xt=urn:btih:` parameter, or the btih payload is neither a valid
    ///   40-char hex nor 32-char Base32 info-hash.
    public init(uri: String) throws(TorrentKitError) {
        let trimmed = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        let scheme = "magnet:"
        guard trimmed.lowercased().hasPrefix(scheme) else {
            throw TorrentKitError.invalidMagnet("not a magnet URI")
        }
        var query = String(trimmed.dropFirst(scheme.count))
        if query.hasPrefix("?") {
            query.removeFirst()
        }

        var infoHash: InfoHash?
        var displayName: String?
        var trackers: [String] = []
        var seenTrackers = Set<String>()
        var peers: [PeerAddress] = []

        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let rawKey = String(parts[0])
            let rawValue = parts.count > 1 ? String(parts[1]) : ""
            // Strip the `.N` multi-value suffix on keys like `tr.1`, `xt.1`.
            let key = Self.canonicalKey(rawKey)
            let value = Self.percentDecode(rawValue)

            switch key {
            case "xt":
                if infoHash == nil, let parsed = Self.parseExactTopic(value) {
                    infoHash = parsed
                }
            case "dn":
                if displayName == nil, !value.isEmpty {
                    displayName = value
                }
            case "tr":
                if !value.isEmpty, seenTrackers.insert(value).inserted {
                    trackers.append(value)
                }
            case "x.pe":
                if let peer = Self.parsePeer(value) {
                    peers.append(peer)
                }
            default:
                break
            }
        }

        guard let resolved = infoHash else {
            throw TorrentKitError.invalidMagnet("missing or invalid `xt=urn:btih:`")
        }
        self.infoHash = resolved
        self.displayName = displayName
        self.trackers = trackers
        self.peers = peers
        self.rawURI = trimmed
    }

    /// Builds a magnet URI for an info-hash with an optional name and trackers.
    public init(infoHash: InfoHash, displayName: String?, trackers: [String]) {
        self.infoHash = infoHash
        self.displayName = displayName
        self.trackers = trackers
        self.peers = []
        var uri = "magnet:?xt=urn:btih:\(infoHash.hex)"
        if let name = displayName, !name.isEmpty {
            uri += "&dn=\(Self.percentEncode(name))"
        }
        for tracker in trackers {
            uri += "&tr=\(Self.percentEncode(tracker))"
        }
        self.rawURI = uri
    }

    // MARK: - Parsing helpers

    /// Strips a `.N` index suffix from a magnet query key (e.g. `tr.1` → `tr`).
    private static func canonicalKey(_ key: String) -> String {
        let lower = key.lowercased()
        if let dot = lower.firstIndex(of: "."), lower.hasPrefix("tr.") || lower.hasPrefix("xt.") || lower.hasPrefix("ws.") {
            return String(lower[..<dot])
        }
        return lower
    }

    /// Parses an `xt` value of the form `urn:btih:<hex|base32>` into an info-hash.
    private static func parseExactTopic(_ value: String) -> InfoHash? {
        let prefix = "urn:btih:"
        guard value.lowercased().hasPrefix(prefix) else { return nil }
        let payload = String(value.dropFirst(prefix.count))
        if payload.count == 40, let hash = InfoHash(hex: payload) {
            return hash
        }
        if payload.count == 32, let bytes = Base32.decode(payload), bytes.count == InfoHash.byteCount {
            return InfoHash(bytes: bytes)
        }
        return nil
    }

    /// Parses an `x.pe` value `host:port` (IPv6 in brackets) into a peer address.
    private static func parsePeer(_ value: String) -> PeerAddress? {
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("[") {
            // [ipv6]:port
            guard let close = value.firstIndex(of: "]") else { return nil }
            let host = String(value[value.index(after: value.startIndex)..<close])
            let rest = value[value.index(after: close)...]
            guard rest.hasPrefix(":"), let port = UInt16(rest.dropFirst()) else { return nil }
            return PeerAddress(host: host, port: port)
        }
        guard let colon = value.lastIndex(of: ":") else { return nil }
        let host = String(value[..<colon])
        guard let port = UInt16(value[value.index(after: colon)...]), !host.isEmpty else {
            return nil
        }
        return PeerAddress(host: host, port: port)
    }

    /// Percent-decodes a query value, treating `+` as a space (form convention).
    static func percentDecode(_ value: String) -> String {
        let withSpaces = value.replacingOccurrences(of: "+", with: " ")
        return withSpaces.removingPercentEncoding ?? withSpaces
    }

    static func percentEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
    }
}
