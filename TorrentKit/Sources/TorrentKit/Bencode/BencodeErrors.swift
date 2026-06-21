//
//  BencodeErrors.swift
//  TorrentKit — Bencode
//

/// Failures from decoding or validating bencode.
public enum BencodeError: Error, Sendable, Equatable {
    /// Input ended before a complete value was parsed.
    case unexpectedEnd
    /// An integer token was syntactically invalid (e.g. empty, non-digit).
    case invalidInteger
    /// An integer had a forbidden leading zero (e.g. `i03e`).
    case leadingZero
    /// The negative-zero integer `i-0e`, which BEP-3 forbids.
    case negativeZero
    /// A byte-string length prefix was invalid, negative, or out of range.
    case invalidLength
    /// Dictionary keys were not in ascending raw-byte order (strict mode).
    case unsortedKeys
    /// Trailing bytes remained after a complete top-level value.
    case trailingData
    /// Nesting exceeded the safety depth limit.
    case depthExceeded
}
