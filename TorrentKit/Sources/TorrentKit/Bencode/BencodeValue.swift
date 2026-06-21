//
//  BencodeValue.swift
//  TorrentKit — Bencode
//
//  The bencode value model. Strings are bytes (binary-safe, not UTF-8).
//  Dictionaries preserve their source order and keep keys as raw bytes.
//

/// A single bencoded value.
public indirect enum BencodeValue: Sendable, Equatable {
    /// A bencoded integer (`i…e`).
    case integer(Int64)
    /// A bencoded byte string (`<len>:<bytes>`). Binary-safe; not necessarily UTF-8.
    case bytes([UInt8])
    /// A bencoded list (`l…e`).
    case list([BencodeValue])
    /// A bencoded dictionary (`d…e`), preserving source/byte order of entries.
    case dictionary([BencodeDictEntry])
}

/// A single `key: value` pair in a bencoded dictionary. Keys are raw bytes.
public struct BencodeDictEntry: Sendable, Equatable {
    public let key: [UInt8]
    public let value: BencodeValue

    public init(key: [UInt8], value: BencodeValue) {
        self.key = key
        self.value = value
    }
}

// MARK: - Convenience accessors

extension BencodeValue {
    /// The integer payload, if this value is an integer.
    public var integerValue: Int64? {
        if case let .integer(value) = self { return value }
        return nil
    }

    /// The raw bytes, if this value is a byte string.
    public var bytesValue: [UInt8]? {
        if case let .bytes(value) = self { return value }
        return nil
    }

    /// The byte string decoded as UTF-8, if this value is a byte string.
    public var stringValue: String? {
        guard let bytes = bytesValue else { return nil }
        return String(bytes: bytes, encoding: .utf8)
    }

    /// The list elements, if this value is a list.
    public var listValue: [BencodeValue]? {
        if case let .list(value) = self { return value }
        return nil
    }

    /// The dictionary entries, if this value is a dictionary.
    public var dictionaryValue: [BencodeDictEntry]? {
        if case let .dictionary(value) = self { return value }
        return nil
    }

    /// Looks up a value by UTF-8 key in a dictionary value. First match wins.
    public subscript(key: String) -> BencodeValue? {
        self[Array(key.utf8)]
    }

    /// Looks up a value by raw-byte key in a dictionary value. First match wins.
    public subscript(key: [UInt8]) -> BencodeValue? {
        guard case let .dictionary(entries) = self else { return nil }
        for entry in entries where entry.key == key {
            return entry.value
        }
        return nil
    }
}

import Foundation

extension BencodeValue {
    /// A byte string from a Swift string's UTF-8.
    public static func string(_ string: String) -> BencodeValue {
        .bytes(Array(string.utf8))
    }
}
