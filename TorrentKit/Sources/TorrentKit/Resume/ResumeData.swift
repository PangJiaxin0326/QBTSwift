//
//  ResumeData.swift
//  TorrentKit — Resume
//
//  TorrentKit's own bencoded fast-resume format. The app treats the bytes as
//  opaque `Data`; we control the schema. Versioned via the `tk-version` key.
//

import Foundation

/// A typed view of fast-resume state for one torrent.
public struct ResumeData: Sendable, Equatable {
    /// The current resume-format version.
    public static let currentVersion = 1

    public var infoHash: InfoHash
    public var savePath: String
    /// Which pieces are complete.
    public var bitfield: Bitfield
    public var totalUploaded: Int64
    public var totalDownloaded: Int64
    public var isPaused: Bool
    public var isAutoManaged: Bool
    public var isForcedStart: Bool
    public var queuePosition: Int
    /// Per-torrent download cap (bytes/sec; 0 = unlimited).
    public var downloadLimit: Int
    /// Per-torrent upload cap (bytes/sec; 0 = unlimited).
    public var uploadLimit: Int
    /// Per-torrent connection cap (<= 0 = unlimited).
    public var maxConnections: Int
    /// Trackers added beyond those in the metainfo.
    public var addedTrackers: [String]
    public var name: String
    /// The full `.torrent` metainfo bytes, present for `.torrent` adds so a
    /// resume alone can reconstruct the torrent (absent for magnet-before-metadata).
    public var metainfoBytes: [UInt8]?

    public init(
        infoHash: InfoHash,
        savePath: String,
        bitfield: Bitfield,
        totalUploaded: Int64 = 0,
        totalDownloaded: Int64 = 0,
        isPaused: Bool = false,
        isAutoManaged: Bool = true,
        isForcedStart: Bool = false,
        queuePosition: Int = 0,
        downloadLimit: Int = 0,
        uploadLimit: Int = 0,
        maxConnections: Int = 0,
        addedTrackers: [String] = [],
        name: String = "",
        metainfoBytes: [UInt8]? = nil
    ) {
        self.infoHash = infoHash
        self.savePath = savePath
        self.bitfield = bitfield
        self.totalUploaded = totalUploaded
        self.totalDownloaded = totalDownloaded
        self.isPaused = isPaused
        self.isAutoManaged = isAutoManaged
        self.isForcedStart = isForcedStart
        self.queuePosition = queuePosition
        self.downloadLimit = downloadLimit
        self.uploadLimit = uploadLimit
        self.maxConnections = maxConnections
        self.addedTrackers = addedTrackers
        self.name = name
        self.metainfoBytes = metainfoBytes
    }

    // MARK: - Encoding

    /// Serializes to versioned bencode bytes.
    public func encoded() -> Data {
        var entries: [BencodeDictEntry] = []
        func put(_ key: String, _ value: BencodeValue) {
            entries.append(BencodeDictEntry(key: Array(key.utf8), value: value))
        }
        // Keys are added in any order; the encoder sorts them canonically.
        put("tk-version", .integer(Int64(Self.currentVersion)))
        put("info-hash", .bytes(infoHash.bytes))
        put("save-path", .string(savePath))
        put("name", .string(name))
        put("piece-count", .integer(Int64(bitfield.count)))
        put("bitfield", .bytes(bitfield.bytes))
        put("uploaded", .integer(totalUploaded))
        put("downloaded", .integer(totalDownloaded))
        put("paused", .integer(isPaused ? 1 : 0))
        put("auto-managed", .integer(isAutoManaged ? 1 : 0))
        put("forced", .integer(isForcedStart ? 1 : 0))
        put("queue-position", .integer(Int64(queuePosition)))
        put("download-limit", .integer(Int64(downloadLimit)))
        put("upload-limit", .integer(Int64(uploadLimit)))
        put("max-connections", .integer(Int64(maxConnections)))
        put("trackers", .list(addedTrackers.map { .string($0) }))
        if let metainfoBytes {
            put("metainfo", .bytes(metainfoBytes))
        }
        return Data(Bencode.encode(.dictionary(entries)))
    }

    // MARK: - Decoding

    /// Decodes versioned resume bytes, tolerant of missing optional keys.
    ///
    /// - Throws: `TorrentKitError.invalidMetainfo` on a version mismatch or a
    ///   malformed/missing required field; `TorrentKitError.bencode` on a decode
    ///   failure.
    public init(decoding data: Data) throws(TorrentKitError) {
        let root: BencodeValue
        do {
            root = try Bencode.decode(Array(data))
        } catch {
            throw TorrentKitError.bencode(error)
        }
        guard case .dictionary = root else {
            throw TorrentKitError.invalidMetainfo("resume root is not a dictionary")
        }
        guard let version = root["tk-version"]?.integerValue else {
            throw TorrentKitError.invalidMetainfo("resume missing `tk-version`")
        }
        guard version == Int64(Self.currentVersion) else {
            throw TorrentKitError.invalidMetainfo("unsupported resume version \(version)")
        }
        guard let infoHashBytes = root["info-hash"]?.bytesValue,
              let infoHash = InfoHash(bytes: infoHashBytes) else {
            throw TorrentKitError.invalidMetainfo("resume missing/invalid `info-hash`")
        }
        guard let pieceCount = root["piece-count"]?.integerValue, pieceCount >= 0 else {
            throw TorrentKitError.invalidMetainfo("resume missing `piece-count`")
        }
        guard let bitfieldBytes = root["bitfield"]?.bytesValue else {
            throw TorrentKitError.invalidMetainfo("resume missing `bitfield`")
        }
        // Bound `piece-count` against the bitfield it must match *before* it sizes
        // any `Bitfield` (whose `(count + 7) / 8` would overflow/trap on a huge
        // value). A `Bitfield` of `pieceCount` bits occupies `(pieceCount + 7) / 8`
        // bytes, which must equal `bitfieldBytes.count`; anything else is a corrupt
        // resume blob and is rejected so the caller falls back to a full recheck.
        guard pieceCount <= Int64(bitfieldBytes.count) * 8 else {
            throw TorrentKitError.invalidMetainfo("resume `piece-count` exceeds bitfield")
        }
        let bitfield: Bitfield
        do {
            bitfield = try Bitfield(bytes: bitfieldBytes, count: Int(pieceCount))
        } catch {
            throw TorrentKitError.bencode(error)
        }

        let trackers = root["trackers"]?.listValue?.compactMap(\.stringValue) ?? []

        self.init(
            infoHash: infoHash,
            savePath: root["save-path"]?.stringValue ?? "",
            bitfield: bitfield,
            totalUploaded: root["uploaded"]?.integerValue ?? 0,
            totalDownloaded: root["downloaded"]?.integerValue ?? 0,
            isPaused: (root["paused"]?.integerValue ?? 0) == 1,
            isAutoManaged: (root["auto-managed"]?.integerValue ?? 1) == 1,
            isForcedStart: (root["forced"]?.integerValue ?? 0) == 1,
            queuePosition: Int(root["queue-position"]?.integerValue ?? 0),
            downloadLimit: Int(root["download-limit"]?.integerValue ?? 0),
            uploadLimit: Int(root["upload-limit"]?.integerValue ?? 0),
            maxConnections: Int(root["max-connections"]?.integerValue ?? 0),
            addedTrackers: trackers,
            name: root["name"]?.stringValue ?? "",
            metainfoBytes: root["metainfo"]?.bytesValue
        )
    }
}
