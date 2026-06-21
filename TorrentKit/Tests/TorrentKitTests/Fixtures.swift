//
//  Fixtures.swift
//  TorrentKitTests
//
//  Helpers for loading committed fixtures and pinned independent vectors.
//

import Foundation
import Testing

enum Fixtures {
    /// Loads a fixture file's bytes from the test bundle's `Fixtures` directory.
    static func bytes(_ name: String) throws -> [UInt8] {
        guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures") else {
            throw FixtureError.missing(name)
        }
        return try Array(Data(contentsOf: url))
    }

    enum FixtureError: Error, CustomStringConvertible {
        case missing(String)
        var description: String {
            switch self {
            case let .missing(name): "fixture not found: \(name)"
            }
        }
    }

    // MARK: - Independent vectors (libtorrent 2.0.12.0, v1-only torrents)

    /// `singlefile.torrent`: name `singlefile.dat`, 50000 bytes, 16 KiB pieces.
    enum SingleFile {
        static let fileName = "singlefile.torrent"
        static let infoHashHex = "1cee6e52aa97822738a85e0a9bb3aad23188ceb6"
        static let name = "singlefile.dat"
        static let totalLength: Int64 = 50000
        static let pieceLength = 16 * 1024
        static let pieceCount = 4
    }

    /// `multi.torrent`: name `multi`, 3 files, 55000 bytes total, 16 KiB pieces.
    /// libtorrent ordered the files: sub/c.bin (5000), sub/b.bin (30000), a.bin (20000).
    enum Multi {
        static let fileName = "multi.torrent"
        static let infoHashHex = "546f47516102361eebc67c09ec52212dbc8de23a"
        static let name = "multi"
        static let totalLength: Int64 = 55000
        static let pieceLength = 16 * 1024
        static let pieceCount = 4
        /// (path, length, offset) in torrent order.
        static let files: [([String], Int64, Int64)] = [
            (["sub", "c.bin"], 5000, 0),
            (["sub", "b.bin"], 30000, 5000),
            (["a.bin"], 20000, 35000),
        ]
    }

    /// The repo's canonical test magnet (info-hash + 18 trackers), from
    /// DESIGN.md / MagnetForTesting.md.
    enum RepoMagnet {
        static let infoHashHex = "5f342628f28f63fbf2f962e17ff6e8aff035d8ba"
        static let displayName = "QBittorrentSwift Test Torrent"
        static let trackers: [String] = [
            "udp://tracker.opentrackr.org:1337/announce",
            "udp://open.tracker.cl:1337/announce",
            "udp://open.demonii.com:1337/announce",
            "udp://open.stealth.si:80/announce",
            "udp://tracker.torrent.eu.org:451/announce",
            "udp://exodus.desync.com:6969/announce",
            "udp://tracker.dler.org:6969/announce",
            "udp://tracker.theoks.net:6969/announce",
            "udp://tracker-udp.gbitt.info:80/announce",
            "udp://explodie.org:6969/announce",
            "udp://tracker.0x7c0.com:6969/announce",
            "udp://tracker.bittor.pw:1337/announce",
            "udp://tracker1.bt.moack.co.kr:80/announce",
            "udp://tracker.dump.cl:6969/announce",
            "udp://tracker.tiny-vps.com:6969/announce",
            "http://tracker.openbittorrent.com:80/announce",
            "https://tracker.tamersunion.org:443/announce",
            "http://bt.endpot.com:80/announce",
        ]
        /// A full magnet URI built from the pinned hash + trackers + name.
        static var uri: String {
            var s = "magnet:?xt=urn:btih:\(infoHashHex.uppercased())"
            s += "&dn=" + (displayName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? displayName)
            for tr in trackers {
                s += "&tr=" + (tr.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tr)
            }
            return s
        }
    }
}
