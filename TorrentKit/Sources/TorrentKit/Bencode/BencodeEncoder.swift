//
//  BencodeEncoder.swift
//  TorrentKit — Bencode
//
//  Canonical bencode serialization: dictionary keys are emitted in ascending
//  raw-byte order, as BEP-3 requires for re-serialization.
//

extension Bencode {
    /// Serializes a value to canonical bencode bytes.
    ///
    /// Dictionary keys are sorted by ascending raw-byte comparison. The output is
    /// deterministic for a given value. Note: re-encoding a parsed `.torrent` may
    /// differ byte-for-byte from the original if the original was not canonical;
    /// for the info-hash, always hash the original `info` byte range, not this.
    public static func encode(_ value: BencodeValue) -> [UInt8] {
        var out: [UInt8] = []
        encode(value, into: &out)
        return out
    }

    private static func encode(_ value: BencodeValue, into out: inout [UInt8]) {
        switch value {
        case let .integer(int):
            out.append(UInt8(ascii: "i"))
            out.append(contentsOf: Array(String(int).utf8))
            out.append(UInt8(ascii: "e"))

        case let .bytes(bytes):
            out.append(contentsOf: Array(String(bytes.count).utf8))
            out.append(UInt8(ascii: ":"))
            out.append(contentsOf: bytes)

        case let .list(elements):
            out.append(UInt8(ascii: "l"))
            for element in elements {
                encode(element, into: &out)
            }
            out.append(UInt8(ascii: "e"))

        case let .dictionary(entries):
            out.append(UInt8(ascii: "d"))
            // Canonical: sort by raw-byte key order.
            let sorted = entries.sorted { Parser.keyLess($0.key, $1.key) }
            for entry in sorted {
                out.append(contentsOf: Array(String(entry.key.count).utf8))
                out.append(UInt8(ascii: ":"))
                out.append(contentsOf: entry.key)
                encode(entry.value, into: &out)
            }
            out.append(UInt8(ascii: "e"))
        }
    }
}
