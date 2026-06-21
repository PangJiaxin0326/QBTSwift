//
//  Base32.swift
//  TorrentKit — Magnet
//
//  RFC 4648 Base32 decoding for the Base32 form of `xt=urn:btih:`.
//

enum Base32 {
    /// Decodes a Base32 string (RFC 4648, case-insensitive) into bytes.
    ///
    /// Padding (`=`) is tolerated but optional. Returns `nil` on any invalid
    /// character or a bit-length that does not align to whole bytes.
    static func decode(_ input: String) -> [UInt8]? {
        var buffer: UInt32 = 0
        var bitsInBuffer = 0
        var output: [UInt8] = []
        output.reserveCapacity(input.count * 5 / 8)

        for scalar in input.unicodeScalars {
            if scalar == "=" { break }            // padding terminates input
            guard let value = symbolValue(scalar) else { return nil }
            buffer = (buffer << 5) | UInt32(value)
            bitsInBuffer += 5
            if bitsInBuffer >= 8 {
                bitsInBuffer -= 8
                output.append(UInt8((buffer >> UInt32(bitsInBuffer)) & 0xFF))
            }
        }
        // Any remaining bits must be zero padding; non-zero leftover is malformed.
        if bitsInBuffer > 0 {
            let mask = (UInt32(1) << UInt32(bitsInBuffer)) - 1
            if buffer & mask != 0 { return nil }
        }
        return output
    }

    private static func symbolValue(_ scalar: Unicode.Scalar) -> UInt8? {
        switch scalar {
        case "A"..."Z": return UInt8(scalar.value - Unicode.Scalar("A").value)
        case "a"..."z": return UInt8(scalar.value - Unicode.Scalar("a").value)
        case "2"..."7": return UInt8(scalar.value - Unicode.Scalar("2").value + 26)
        default: return nil
        }
    }
}
