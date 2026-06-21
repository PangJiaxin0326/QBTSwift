//
//  PeerID.swift
//  TorrentKit — Core
//

import Foundation

/// A 20-byte BitTorrent peer id (local or remote).
public struct PeerID: Hashable, Sendable, CustomStringConvertible {
    /// The 20 raw bytes.
    public let bytes: [UInt8]

    /// The fixed length, in bytes, of a peer id.
    public static let byteCount = 20

    /// The Azureus-style client prefix for locally generated peer ids.
    public static let localPrefix = "-TK0001-"

    /// Creates a peer id from exactly 20 bytes.
    ///
    /// - Returns: `nil` if `bytes` is not exactly 20 bytes.
    public init?(bytes: [UInt8]) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    /// Creates a peer id from any 20-byte sequence.
    public init?(bytes: some Sequence<UInt8>) {
        let collected = Array(bytes)
        guard collected.count == Self.byteCount else { return nil }
        self.bytes = collected
    }

    /// Generates a fresh local peer id: the `-TK0001-` prefix plus 12 random bytes.
    public static func makeLocal() -> PeerID {
        var raw = Array(localPrefix.utf8)
        precondition(raw.count == 8, "local peer-id prefix must be 8 bytes")
        for _ in 0..<(byteCount - raw.count) {
            raw.append(UInt8.random(in: 0...255))
        }
        // Force-unwrap is safe: we always produce exactly `byteCount` bytes.
        return PeerID(bytes: raw)!
    }

    /// The lowercase hexadecimal rendering (40 characters).
    public var hex: String {
        bytes.reduce(into: "") { $0 += String(format: "%02x", $1) }
    }

    /// A best-effort readable description: ASCII where printable, else hex.
    public var description: String {
        if bytes.allSatisfy({ (0x20...0x7E).contains($0) }) {
            return String(decoding: bytes, as: UTF8.self)
        }
        return hex
    }
}
