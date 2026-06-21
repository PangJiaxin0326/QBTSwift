//
//  TorrentCreator.swift
//  TorrentKit — Creation
//
//  Builds a valid v1 `.torrent` (bencoded) from a file or directory: choose a
//  piece length, hash every piece, and emit the metainfo bytes + `TorrentMetainfo`
//  + a magnet. The byte layout matches a standard client so a `Session` seeding
//  it can satisfy a `Session` downloading the corresponding magnet.
//

import Foundation

/// The result of creating a torrent.
public struct CreatedTorrent: Sendable {
    /// The parsed model (info-hash, pieces, files).
    public let metainfo: TorrentMetainfo
    /// The complete `.torrent` file bytes.
    public let bencoded: [UInt8]
    /// A magnet link for the created torrent.
    public let magnet: MagnetLink
}

/// Creates a `.torrent` from local content.
public struct TorrentCreator: Sendable {
    /// The file or directory to package.
    public let contentURL: URL
    /// The piece length in bytes.
    public let pieceLength: Int
    /// Announce URLs (tier 0); the first becomes `announce`.
    public let trackers: [String]
    /// Whether to mark the torrent private.
    public let isPrivate: Bool
    /// An optional fixed creation date (defaults to "now" at create time).
    public let creationDate: Date?
    /// An optional `created by` string.
    public let createdBy: String?

    public init(
        contentURL: URL,
        pieceLength: Int = 16 * 1024,
        trackers: [String] = [],
        isPrivate: Bool = false,
        creationDate: Date? = nil,
        createdBy: String? = "TorrentKit"
    ) {
        self.contentURL = contentURL
        self.pieceLength = pieceLength
        self.trackers = trackers
        self.isPrivate = isPrivate
        self.creationDate = creationDate
        self.createdBy = createdBy
    }

    /// Reads the content, hashes pieces, and produces the torrent.
    public func create() async throws -> CreatedTorrent {
        guard pieceLength > 0 else {
            throw TorrentKitError.invalidMetainfo("piece length must be positive")
        }
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: contentURL.path, isDirectory: &isDirectory) else {
            throw TorrentKitError.io("content not found: \(contentURL.path)")
        }

        let infoValue: BencodeValue
        if isDirectory.boolValue {
            infoValue = try buildMultiFileInfo(directory: contentURL)
        } else {
            infoValue = try buildSingleFileInfo(file: contentURL)
        }

        // Build the full metainfo dictionary.
        var root: [BencodeDictEntry] = []
        func put(_ key: String, _ value: BencodeValue) {
            root.append(BencodeDictEntry(key: Array(key.utf8), value: value))
        }
        if let first = trackers.first {
            put("announce", .string(first))
        }
        if !trackers.isEmpty {
            // One tier per tracker (matches common single-URL-per-tier layout).
            put("announce-list", .list(trackers.map { .list([.string($0)]) }))
        }
        put("created by", .string(createdBy ?? "TorrentKit"))
        let date = creationDate ?? Date()
        put("creation date", .integer(Int64(date.timeIntervalSince1970)))
        put("info", infoValue)

        let bencoded = Bencode.encode(.dictionary(root))

        // Parse back through the canonical path so the model matches exactly what a
        // downloader will compute (and so the info-hash is over the *emitted* bytes).
        let metainfo = try TorrentMetainfo(decoding: bencoded)
        let magnet = MagnetLink(
            infoHash: metainfo.infoHash,
            displayName: metainfo.name,
            trackers: trackers
        )
        return CreatedTorrent(metainfo: metainfo, bencoded: bencoded, magnet: magnet)
    }

    // MARK: - Single file

    private func buildSingleFileInfo(file: URL) throws -> BencodeValue {
        let data = try readFile(file)
        let pieces = hashPieces(streaming: [data])
        let name = file.lastPathComponent
        let entries: [BencodeDictEntry] = [
            BencodeDictEntry(key: Array("length".utf8), value: .integer(Int64(data.count))),
            BencodeDictEntry(key: Array("name".utf8), value: .string(name)),
            BencodeDictEntry(key: Array("piece length".utf8), value: .integer(Int64(pieceLength))),
            BencodeDictEntry(key: Array("pieces".utf8), value: .bytes(pieces)),
            BencodeDictEntry(key: Array("private".utf8), value: .integer(isPrivate ? 1 : 0)),
        ]
        return .dictionary(entries)
    }

    // MARK: - Multi file

    private func buildMultiFileInfo(directory: URL) throws -> BencodeValue {
        let name = directory.lastPathComponent
        let files = try enumerateFiles(in: directory)
        guard !files.isEmpty else {
            throw TorrentKitError.io("directory has no files: \(directory.path)")
        }

        // Hash across the concatenated stream of all files in order.
        var datas: [Data] = []
        datas.reserveCapacity(files.count)
        var fileEntries: [BencodeValue] = []
        for file in files {
            let data = try readFile(file.url)
            datas.append(data)
            let pathComponents = file.relativeComponents.map { BencodeValue.string($0) }
            fileEntries.append(
                .dictionary([
                    BencodeDictEntry(key: Array("length".utf8), value: .integer(Int64(data.count))),
                    BencodeDictEntry(key: Array("path".utf8), value: .list(pathComponents)),
                ])
            )
        }
        let pieces = hashPieces(streaming: datas)
        let entries: [BencodeDictEntry] = [
            BencodeDictEntry(key: Array("files".utf8), value: .list(fileEntries)),
            BencodeDictEntry(key: Array("name".utf8), value: .string(name)),
            BencodeDictEntry(key: Array("piece length".utf8), value: .integer(Int64(pieceLength))),
            BencodeDictEntry(key: Array("pieces".utf8), value: .bytes(pieces)),
            BencodeDictEntry(key: Array("private".utf8), value: .integer(isPrivate ? 1 : 0)),
        ]
        return .dictionary(entries)
    }

    // MARK: - Hashing

    /// Concatenates the given data streams and SHA-1s each `pieceLength` chunk,
    /// returning the concatenated 20-byte hashes. The last piece may be short.
    private func hashPieces(streaming datas: [Data]) -> [UInt8] {
        var pieces: [UInt8] = []
        var buffer = [UInt8]()
        buffer.reserveCapacity(pieceLength)

        func flushFullPieces() {
            while buffer.count >= pieceLength {
                let piece = Array(buffer[0..<pieceLength])
                pieces.append(contentsOf: SHA1.digest(piece))
                buffer.removeFirst(pieceLength)
            }
        }

        for data in datas {
            buffer.append(contentsOf: data)
            flushFullPieces()
        }
        // Final short piece, if any.
        if !buffer.isEmpty {
            pieces.append(contentsOf: SHA1.digest(buffer))
        }
        return pieces
    }

    // MARK: - Filesystem

    private func readFile(_ url: URL) throws -> Data {
        do {
            return try Data(contentsOf: url, options: [.mappedIfSafe])
        } catch {
            throw TorrentKitError.io("read \(url.path): \(error.localizedDescription)")
        }
    }

    private struct EnumeratedFile {
        let url: URL
        let relativeComponents: [String]
    }

    /// Returns every regular file under `directory`, sorted lexicographically by
    /// path components (matching the canonical ordering standard tools use).
    private func enumerateFiles(in directory: URL) throws -> [EnumeratedFile] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw TorrentKitError.io("cannot enumerate \(directory.path)")
        }
        let base = directory.standardizedFileURL.pathComponents
        var files: [EnumeratedFile] = []
        for case let fileURL as URL in enumerator {
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            let components = Array(fileURL.standardizedFileURL.pathComponents.dropFirst(base.count))
            guard !components.isEmpty else { continue }
            files.append(EnumeratedFile(url: fileURL, relativeComponents: components))
        }
        files.sort { lhs, rhs in
            lhs.relativeComponents.lexicographicallyPrecedes(rhs.relativeComponents)
        }
        return files
    }
}
