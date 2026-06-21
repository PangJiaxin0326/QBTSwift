//
//  BencodeTests.swift
//  TorrentKitTests
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("Bencode")
struct BencodeTests {
    private func decode(_ string: String) throws(BencodeError) -> BencodeValue {
        try Bencode.decode(Array(string.utf8))
    }

    // MARK: - Integers

    @Test("decodes valid integers")
    func validIntegers() throws {
        #expect(try decode("i0e") == .integer(0))
        #expect(try decode("i42e") == .integer(42))
        #expect(try decode("i-42e") == .integer(-42))
        #expect(try decode("i9223372036854775807e") == .integer(Int64.max))
        #expect(try decode("i-9223372036854775808e") == .integer(Int64.min))
    }

    @Test("rejects malformed integers", arguments: [
        "ie", "i-0e", "i03e", "i-03e", "i00e", "i 1e", "i1", "i+1e", "iabce",
    ])
    func rejectsBadIntegers(_ input: String) {
        #expect(throws: BencodeError.self) {
            _ = try Bencode.decode(Array(input.utf8))
        }
    }

    @Test("negative zero is its own error")
    func negativeZero() {
        #expect(throws: BencodeError.negativeZero) {
            _ = try Bencode.decode(Array("i-0e".utf8))
        }
    }

    @Test("leading zero is its own error")
    func leadingZero() {
        #expect(throws: BencodeError.leadingZero) {
            _ = try Bencode.decode(Array("i012e".utf8))
        }
    }

    // MARK: - Byte strings

    @Test("decodes byte strings including binary and empty")
    func byteStrings() throws {
        #expect(try decode("0:") == .bytes([]))
        #expect(try decode("4:spam") == .bytes(Array("spam".utf8)))
        // Binary-safe: a string containing bytes that are not valid UTF-8.
        let binary: [UInt8] = [0xFF, 0x00, 0x80, 0x01]
        var raw = Array("4:".utf8)
        raw.append(contentsOf: binary)
        #expect(try Bencode.decode(raw) == .bytes(binary))
    }

    @Test("rejects bad string lengths", arguments: ["01:a", "5:abc", "-1:x", ":abc"])
    func rejectsBadLengths(_ input: String) {
        #expect(throws: BencodeError.self) {
            _ = try Bencode.decode(Array(input.utf8))
        }
    }

    // B-2 (round 1): a byte-string length prefix near `Int.max` must be rejected
    // gracefully. Before the fix, `payloadStart + length` overflowed `Int` and
    // trapped (`SIGABRT`) *before* the bounds check. `Bencode.decode` is the
    // substrate for tracker/peer/DHT/.torrent/resume bytes, so this is a
    // remotely-triggerable crash. It must throw, never trap.
    @Test("rejects absurd byte-string length prefixes without trapping", arguments: [
        "9223372036854775807:",          // Int.max — overflows payloadStart + length
        "9223372036854775806:abc",       // Int.max - 1
        "100000000000000:",              // 10^14, far beyond any real payload
        "99999999999999999999999999:x",  // beyond Int64 — Int(...) returns nil
        "18446744073709551616:y",        // 2^64
    ])
    func rejectsAbsurdStringLengths(_ input: String) {
        #expect(throws: BencodeError.self) {
            _ = try Bencode.decode(Array(input.utf8))
        }
    }

    @Test("a length one past the buffer is rejected, exact-fit accepted")
    func stringLengthBoundary() throws {
        // "4:spam" is exactly 4 payload bytes — accepted.
        #expect(try decode("4:spam") == .bytes(Array("spam".utf8)))
        // "5:spam" claims one more byte than exists — must throw, not trap.
        #expect(throws: BencodeError.self) { _ = try Bencode.decode(Array("5:spam".utf8)) }
    }

    // MARK: - Lists and dictionaries

    @Test("decodes nested structures")
    func nested() throws {
        let value = try decode("l4:spam4:eggsi42ee")
        #expect(value == .list([.bytes(Array("spam".utf8)), .bytes(Array("eggs".utf8)), .integer(42)]))

        let dict = try decode("d3:cow3:moo4:spam4:eggse")
        guard case let .dictionary(entries) = dict else {
            Issue.record("expected dictionary")
            return
        }
        #expect(entries.count == 2)
        #expect(entries[0].key == Array("cow".utf8))
        #expect(entries[0].value == .bytes(Array("moo".utf8)))
        #expect(dict["spam"] == .bytes(Array("eggs".utf8)))
    }

    @Test("dictionary keys are raw bytes, not UTF-8")
    func rawByteKeys() throws {
        var raw = Array("d".utf8)
        raw.append(contentsOf: Array("2:".utf8))
        raw.append(contentsOf: [0xFF, 0xFE])      // non-UTF-8 key
        raw.append(contentsOf: Array("i7ee".utf8))
        let value = try Bencode.decode(raw)
        #expect(value[[0xFF, 0xFE]] == .integer(7))
    }

    @Test("rejects unsorted dictionary keys")
    func unsortedKeys() {
        #expect(throws: BencodeError.unsortedKeys) {
            _ = try Bencode.decode(Array("d4:spam4:eggs3:cow3:mooe".utf8))
        }
    }

    // MARK: - Structural errors

    @Test("rejects trailing data")
    func trailingData() {
        #expect(throws: BencodeError.trailingData) {
            _ = try Bencode.decode(Array("i42ei43e".utf8))
        }
        #expect(throws: BencodeError.trailingData) {
            _ = try Bencode.decode(Array("4:spamX".utf8))
        }
    }

    @Test("rejects premature end", arguments: ["i42", "4:sp", "l4:spam", "d3:cow"])
    func prematureEnd(_ input: String) {
        #expect(throws: BencodeError.self) {
            _ = try Bencode.decode(Array(input.utf8))
        }
    }

    @Test("rejects excessive nesting depth")
    func depthLimit() {
        let deep = String(repeating: "l", count: 200) + String(repeating: "e", count: 200)
        #expect(throws: BencodeError.depthExceeded) {
            _ = try Bencode.decode(Array(deep.utf8))
        }
    }

    // MARK: - Round-trip and canonical encoding

    @Test("round-trips canonical fixtures")
    func roundTrip() throws {
        let inputs = [
            "i42e", "0:", "4:spam", "le", "de",
            "l4:spam4:eggse",
            "d3:cow3:moo4:spam4:eggse",
            "d3:cow3:moo4:spam4:eggse",
        ]
        for input in inputs {
            let bytes = Array(input.utf8)
            let value = try Bencode.decode(bytes)
            #expect(Bencode.encode(value) == bytes)
        }
    }

    @Test("encode sorts dictionary keys canonically")
    func encodeSortsKeys() {
        let value = BencodeValue.dictionary([
            BencodeDictEntry(key: Array("spam".utf8), value: .bytes(Array("eggs".utf8))),
            BencodeDictEntry(key: Array("cow".utf8), value: .bytes(Array("moo".utf8))),
        ])
        #expect(Bencode.encode(value) == Array("d3:cow3:moo4:spam4:eggse".utf8))
    }

    // MARK: - Span capture (info-hash correctness)

    @Test("decodeWithSpans recovers the exact info byte range")
    func infoSpan() throws {
        let bytes = try Fixtures.bytes(Fixtures.SingleFile.fileName)
        let (_, infoRange) = try Bencode.decodeWithSpans(bytes)
        let range = try #require(infoRange)
        let infoBytes = Array(bytes[range])
        // The info range must start with 'd' and end with 'e'.
        #expect(infoBytes.first == UInt8(ascii: "d"))
        #expect(infoBytes.last == UInt8(ascii: "e"))
        // SHA-1 of the exact bytes equals the independent libtorrent info-hash.
        #expect(SHA1.hash(infoBytes).hex == Fixtures.SingleFile.infoHashHex)
    }

    @Test("re-encoding a non-canonical info dict changes its hash — why spans matter")
    func nonCanonicalReEncodeDiffers() throws {
        // A dict where keys are NOT in canonical byte order. A standard client
        // hashing the original bytes gets one hash; re-encoding (which our encoder
        // sorts) yields different bytes and therefore a different hash. This is
        // exactly why the info-hash must come from the *original* byte range, not
        // from a re-encode.
        let nonCanonical = Array("d4:spam4:eggs3:cow3:mooe".utf8)  // spam before cow
        let canonical = Array("d3:cow3:moo4:spam4:eggse".utf8)
        // Decoding the non-canonical bytes is rejected by our strict decoder, so
        // these bytes only ever appear "as found in a file". Their hashes differ:
        #expect(SHA1.digest(nonCanonical) != SHA1.digest(canonical))
        // And our encoder always produces the canonical form:
        let value = try Bencode.decode(canonical)
        #expect(Bencode.encode(value) == canonical)
    }
}
