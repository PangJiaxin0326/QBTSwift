//
//  BencodeDecoder.swift
//  TorrentKit — Bencode
//
//  A strict, byte-range-preserving bencode reader.
//
//  Byte-range preservation matters: the v1 info-hash is SHA-1 over the *exact*
//  original bytes of the `info` dictionary. Re-encoding can differ (key ordering,
//  integer canonicalization), so we must hash the source substring. The decoder
//  therefore tracks the source offset of each parsed value and can report the
//  byte range of the top-level `info` dictionary.
//

/// The bencode namespace: decode, span-aware decode, and canonical encode.
public enum Bencode {
    /// Decodes a single top-level bencoded value, rejecting trailing data.
    public static func decode(_ bytes: some Collection<UInt8>) throws(BencodeError) -> BencodeValue {
        try decode(Array(bytes))
    }

    /// Decodes a single top-level bencoded value from a byte array.
    public static func decode(_ bytes: [UInt8]) throws(BencodeError) -> BencodeValue {
        var parser = Parser(bytes: bytes)
        let value = try parser.parseValue(depth: 0, captureInfo: false)
        guard parser.isAtEnd else { throw BencodeError.trailingData }
        return value
    }

    /// Decodes a single bencoded value from the *start* of `bytes`, tolerating
    /// (and reporting) trailing bytes. Used where a bencoded control dict is
    /// immediately followed by raw payload (BEP-9 ut_metadata `data`).
    ///
    /// - Parameter lenientKeyOrder: when `true`, dictionaries are NOT required to
    ///   have ascending keys. Wire-control dicts (BEP-10 extension handshake,
    ///   BEP-9 ut_metadata) are transient and never hashed, and real-world clients
    ///   do not always sort their keys; rejecting them on order alone breaks
    ///   interop. The default (`false`) preserves the strict canonical-order check
    ///   required for byte-exact `info`-dictionary hashing.
    /// - Returns: the parsed value and the number of bytes it consumed (so the
    ///   caller can slice the trailing raw payload as `bytes[consumed...]`).
    public static func decodePrefix(
        _ bytes: [UInt8],
        lenientKeyOrder: Bool = false
    ) throws(BencodeError) -> (value: BencodeValue, consumed: Int) {
        var parser = Parser(bytes: bytes, lenientKeyOrder: lenientKeyOrder)
        let value = try parser.parseValue(depth: 0, captureInfo: false)
        return (value, parser.index)
    }

    /// Decodes a single top-level bencoded value with a relaxed dictionary
    /// key-order rule (see ``decodePrefix(_:lenientKeyOrder:)``). For transient
    /// wire-control dicts only — never for `info`-dictionary hashing.
    public static func decodeLenient(_ bytes: [UInt8]) throws(BencodeError) -> BencodeValue {
        var parser = Parser(bytes: bytes, lenientKeyOrder: true)
        let value = try parser.parseValue(depth: 0, captureInfo: false)
        guard parser.isAtEnd else { throw BencodeError.trailingData }
        return value
    }

    /// Decodes a top-level value and additionally reports the byte range of the
    /// top-level `info` dictionary, if present.
    ///
    /// The range is into the original `bytes` and covers the `info` value
    /// `d…e` exactly (not the key), so `SHA1.digest(bytes[range])` yields the
    /// v1 info-hash.
    public static func decodeWithSpans(_ bytes: [UInt8]) throws(BencodeError) -> (value: BencodeValue, infoRange: Range<Int>?) {
        var parser = Parser(bytes: bytes)
        let value = try parser.parseValue(depth: 0, captureInfo: true)
        guard parser.isAtEnd else { throw BencodeError.trailingData }
        return (value, parser.infoRange)
    }
}

extension Bencode {
    /// A single-pass cursor parser that records byte offsets.
    struct Parser {
        let bytes: [UInt8]
        var index: Int = 0
        /// The captured byte range of the top-level `info` dictionary value.
        var infoRange: Range<Int>?
        /// When `true`, dictionaries may have non-ascending keys (used only for
        /// transient wire-control dicts, never for `info`-dictionary hashing).
        let lenientKeyOrder: Bool

        init(bytes: [UInt8], lenientKeyOrder: Bool = false) {
            self.bytes = bytes
            self.lenientKeyOrder = lenientKeyOrder
        }

        private static let maxDepth = 100

        var isAtEnd: Bool { index >= bytes.count }

        private mutating func peek() throws(BencodeError) -> UInt8 {
            guard index < bytes.count else { throw BencodeError.unexpectedEnd }
            return bytes[index]
        }

        private mutating func advance() -> UInt8 {
            defer { index += 1 }
            return bytes[index]
        }

        /// Parses one value. When `captureInfo` is true, the byte range of the
        /// value bound to a top-level `info` key is recorded into `infoRange`.
        mutating func parseValue(depth: Int, captureInfo: Bool) throws(BencodeError) -> BencodeValue {
            guard depth <= Self.maxDepth else { throw BencodeError.depthExceeded }
            let marker = try peek()
            switch marker {
            case UInt8(ascii: "i"):
                return try parseInteger()
            case UInt8(ascii: "l"):
                return try parseList(depth: depth)
            case UInt8(ascii: "d"):
                return try parseDictionary(depth: depth, captureInfo: captureInfo)
            case UInt8(ascii: "0")...UInt8(ascii: "9"):
                return .bytes(try parseByteString())
            default:
                throw BencodeError.invalidInteger
            }
        }

        // MARK: Integer

        private mutating func parseInteger() throws(BencodeError) -> BencodeValue {
            index += 1 // consume 'i'
            let start = index
            // Optional leading minus.
            var negative = false
            if try peek() == UInt8(ascii: "-") {
                negative = true
                index += 1
            }
            let digitsStart = index
            while index < bytes.count, isDigit(bytes[index]) {
                index += 1
            }
            guard index < bytes.count, bytes[index] == UInt8(ascii: "e") else {
                // Either no terminator, or a non-digit before 'e'.
                if index >= bytes.count { throw BencodeError.unexpectedEnd }
                throw BencodeError.invalidInteger
            }
            let digitCount = index - digitsStart
            guard digitCount > 0 else { throw BencodeError.invalidInteger }

            let digits = bytes[digitsStart..<index]
            // Leading-zero rules.
            if digitCount > 1, digits.first == UInt8(ascii: "0") {
                throw BencodeError.leadingZero
            }
            if negative, digits.first == UInt8(ascii: "0") {
                // "-0" (or "-0…" already caught above) is forbidden.
                throw BencodeError.negativeZero
            }

            index += 1 // consume 'e'

            let text = String(decoding: bytes[start..<(index - 1)], as: UTF8.self)
            guard let value = Int64(text) else { throw BencodeError.invalidInteger }
            return .integer(value)
        }

        // MARK: Byte string

        private mutating func parseByteString() throws(BencodeError) -> [UInt8] {
            let lengthStart = index
            while index < bytes.count, isDigit(bytes[index]) {
                index += 1
            }
            guard index < bytes.count, bytes[index] == UInt8(ascii: ":") else {
                if index >= bytes.count { throw BencodeError.unexpectedEnd }
                throw BencodeError.invalidLength
            }
            let digits = bytes[lengthStart..<index]
            guard !digits.isEmpty else { throw BencodeError.invalidLength }
            // No leading zeros in a multi-digit length (canonical bencode).
            if digits.count > 1, digits.first == UInt8(ascii: "0") {
                throw BencodeError.invalidLength
            }
            let lengthText = String(decoding: digits, as: UTF8.self)
            guard let length = Int(lengthText), length >= 0 else {
                throw BencodeError.invalidLength
            }
            index += 1 // consume ':'
            let payloadStart = index
            // Bound the length *before* computing the end offset: a near-`Int.max`
            // prefix would otherwise overflow `payloadStart + length` and trap. The
            // payload can never exceed the bytes remaining after the ':'.
            guard length <= bytes.count - payloadStart else {
                throw BencodeError.unexpectedEnd
            }
            let payloadEnd = payloadStart + length
            index = payloadEnd
            return Array(bytes[payloadStart..<payloadEnd])
        }

        // MARK: List

        private mutating func parseList(depth: Int) throws(BencodeError) -> BencodeValue {
            index += 1 // consume 'l'
            var elements: [BencodeValue] = []
            while true {
                guard index < bytes.count else { throw BencodeError.unexpectedEnd }
                if bytes[index] == UInt8(ascii: "e") {
                    index += 1
                    break
                }
                let value = try parseValue(depth: depth + 1, captureInfo: false)
                elements.append(value)
            }
            return .list(elements)
        }

        // MARK: Dictionary

        private mutating func parseDictionary(depth: Int, captureInfo: Bool) throws(BencodeError) -> BencodeValue {
            index += 1 // consume 'd'
            var entries: [BencodeDictEntry] = []
            var previousKey: [UInt8]?
            while true {
                guard index < bytes.count else { throw BencodeError.unexpectedEnd }
                if bytes[index] == UInt8(ascii: "e") {
                    index += 1
                    break
                }
                // Keys must be byte strings.
                guard isDigit(bytes[index]) else { throw BencodeError.invalidLength }
                let key = try parseByteString()
                // Strict ascending key order (raw byte comparison) — required for
                // byte-exact `info`-dict hashing. Relaxed only for transient
                // wire-control dicts, whose key order is not under our control and
                // which are never re-hashed.
                if !lenientKeyOrder, let previous = previousKey, !Self.keyLess(previous, key) {
                    throw BencodeError.unsortedKeys
                }
                previousKey = key

                let isTopLevelInfo = captureInfo && depth == 0 && key == Self.infoKey
                let valueStart = index
                let value = try parseValue(depth: depth + 1, captureInfo: false)
                if isTopLevelInfo {
                    infoRange = valueStart..<index
                }
                entries.append(BencodeDictEntry(key: key, value: value))
            }
            return .dictionary(entries)
        }

        // MARK: Helpers

        private func isDigit(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
        }

        private static let infoKey = Array("info".utf8)

        /// Strict ascending order of dictionary keys by raw byte comparison.
        static func keyLess(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
            let n = Swift.min(lhs.count, rhs.count)
            var i = 0
            while i < n {
                if lhs[i] != rhs[i] { return lhs[i] < rhs[i] }
                i += 1
            }
            return lhs.count < rhs.count
        }
    }
}
