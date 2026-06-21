//
//  InfoHash.swift
//  TorrentKit — Core
//
//  The 20-byte BitTorrent v1 info-hash (SHA-1 over the raw `info` dictionary).
//

import Foundation

/// The 20-byte SHA-1 v1 info-hash identifying a torrent.
///
/// Wraps an exactly-20-byte digest. Equality and hashing are over the raw bytes,
/// and `description`/`hex` render the lowercase hexadecimal form used everywhere
/// the engine and the app exchange identities.
public struct InfoHash: Hashable, Sendable, CustomStringConvertible {
    /// The 20 raw bytes of the digest.
    public let bytes: [UInt8]

    /// The fixed length, in bytes, of a v1 info-hash.
    public static let byteCount = 20

    /// Creates an info-hash from exactly 20 bytes.
    ///
    /// - Parameter bytes: The raw digest. Must be exactly ``byteCount`` long.
    /// - Returns: `nil` if `bytes` is not exactly 20 bytes.
    public init?(bytes: [UInt8]) {
        guard bytes.count == Self.byteCount else { return nil }
        self.bytes = bytes
    }

    /// Creates an info-hash from any 20-byte sequence.
    ///
    /// - Returns: `nil` if the sequence is not exactly 20 bytes.
    public init?(bytes: some Sequence<UInt8>) {
        let collected = Array(bytes)
        guard collected.count == Self.byteCount else { return nil }
        self.bytes = collected
    }

    /// Creates an info-hash from a 40-character hexadecimal string.
    ///
    /// Case-insensitive. - Returns: `nil` unless the string decodes to exactly 20 bytes.
    public init?(hex: String) {
        guard let parsed = Self.decodeHex(hex), parsed.count == Self.byteCount else {
            return nil
        }
        self.bytes = parsed
    }

    /// The lowercase hexadecimal rendering (40 characters), matching the bridge's `to_hex`.
    public var hex: String {
        var out = String()
        out.reserveCapacity(Self.byteCount * 2)
        for byte in bytes {
            out.append(Self.hexDigits[Int(byte >> 4)])
            out.append(Self.hexDigits[Int(byte & 0x0F)])
        }
        return out
    }

    public var description: String { hex }

    // MARK: - Hex helpers

    private static let hexDigits: [Character] = Array("0123456789abcdef")

    /// Decodes an even-length hexadecimal string into bytes, or `nil` on any invalid input.
    static func decodeHex(_ string: String) -> [UInt8]? {
        let scalars = Array(string.utf8)
        guard scalars.count % 2 == 0 else { return nil }
        var out = [UInt8]()
        out.reserveCapacity(scalars.count / 2)
        var index = 0
        while index < scalars.count {
            guard let high = nibble(scalars[index]),
                  let low = nibble(scalars[index + 1]) else {
                return nil
            }
            out.append(high << 4 | low)
            index += 2
        }
        return out
    }

    private static func nibble(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 0x30...0x39: return ascii - 0x30          // 0-9
        case 0x41...0x46: return ascii - 0x41 + 10     // A-F
        case 0x61...0x66: return ascii - 0x61 + 10     // a-f
        default: return nil
        }
    }
}
