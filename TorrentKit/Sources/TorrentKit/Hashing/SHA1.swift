//
//  SHA1.swift
//  TorrentKit — Hashing
//
//  A thin wrapper around CryptoKit's `Insecure.SHA1`. SHA-1 is mandated by BEP-3
//  for info-hashes and piece verification; this is a protocol requirement, not a
//  security choice. Centralized here so the use is auditable in one place.
//

import CryptoKit
import Foundation

/// SHA-1 hashing for info-hashes and piece verification.
public enum SHA1 {
    /// The SHA-1 digest length in bytes.
    public static let digestByteCount = 20

    /// Computes the 20-byte SHA-1 digest of `bytes`.
    public static func digest(_ bytes: some DataProtocol) -> [UInt8] {
        var hasher = Insecure.SHA1()
        hasher.update(data: bytes)
        return Array(hasher.finalize())
    }

    /// Computes the SHA-1 of `bytes` as an ``InfoHash``.
    public static func hash(_ bytes: some DataProtocol) -> InfoHash {
        // The digest is always 20 bytes, so the force-unwrap is total.
        InfoHash(bytes: digest(bytes))!
    }
}
