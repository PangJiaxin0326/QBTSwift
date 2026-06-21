//
//  PieceStore.swift
//  TorrentKit — Storage
//
//  Owns the bytes on disk. Maps the torrent's piece/block space onto real files,
//  sparse-allocates them, reads/writes blocks across file boundaries, and
//  verifies pieces by SHA-1. An actor so disk access is serialized.
//

import Foundation

/// The on-disk piece store for one torrent.
public actor PieceStore {
    private let map: PieceFileMap
    private let saveDirectory: URL
    private(set) var contentRoot: URL
    private var bitfield: Bitfield
    /// Open file handles, lazily created and cached by file index.
    private var handles: [Int: FileHandle] = [:]
    private var prepared = false

    /// The torrent this store serves.
    public nonisolated var metainfo: TorrentMetainfo { map.metainfo }

    /// Creates a store for `metainfo` rooted at `saveDirectory`.
    ///
    /// - Throws: never in Slice A (the signature reserves `throws` for future
    ///   validation); construction itself only computes paths.
    public init(metainfo: TorrentMetainfo, saveDirectory: URL) throws {
        self.map = PieceFileMap(metainfo: metainfo)
        self.saveDirectory = saveDirectory
        self.contentRoot = map.contentRoot(saveDirectory: saveDirectory)
        self.bitfield = Bitfield(count: metainfo.pieceCount)
    }

    deinit {
        for handle in handles.values {
            try? handle.close()
        }
    }

    // MARK: - Lifecycle

    /// Creates the directory subtree and sparse-allocates each file to its final
    /// length via truncation (APFS keeps unwritten regions sparse; no pre-zeroing).
    public func prepare() async throws {
        guard !prepared else { return }
        let fm = FileManager.default
        for (index, file) in metainfo.files.enumerated() {
            let url = map.fileURL(index, contentRoot: contentRoot)
            let directory = url.deletingLastPathComponent()
            do {
                try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            } catch {
                throw TorrentKitError.io("create directory \(directory.path): \(error.localizedDescription)")
            }
            if !fm.fileExists(atPath: url.path) {
                guard fm.createFile(atPath: url.path, contents: nil) else {
                    throw TorrentKitError.io("create file \(url.path)")
                }
            }
            let handle = try openHandle(at: url)
            do {
                try handle.truncate(atOffset: UInt64(file.length))
            } catch {
                throw TorrentKitError.io("truncate \(url.path): \(error.localizedDescription)")
            }
            handles[index] = handle
        }
        prepared = true
    }

    // MARK: - Block I/O

    /// Writes a block at `(piece, offset)`, splitting across files as needed.
    ///
    /// The write is bounded to the *single* target piece: `offset + bytes.count`
    /// must not exceed `pieceSize(at: piece)`. A peer-supplied `.piece` whose length
    /// spills past the current piece into an adjacent (possibly already-verified)
    /// piece is rejected with a thrown error rather than silently corrupting the
    /// neighbour on disk (the per-piece SHA-1 gate only guards the active piece).
    public func writeBlock(piece: Int, offset: Int, bytes: [UInt8]) async throws {
        try await ensurePrepared()
        try validateBlockWithinPiece(piece: piece, offset: offset, length: bytes.count)
        let global = try globalOffset(piece: piece, offset: offset)
        try validateRange(global: global, length: bytes.count)
        for slice in map.slices(globalOffset: global, length: bytes.count) {
            let handle = try handle(for: slice.fileIndex)
            let chunk = Array(bytes[slice.bufferOffset..<(slice.bufferOffset + slice.length)])
            do {
                try handle.seek(toOffset: UInt64(slice.fileOffset))
                try handle.write(contentsOf: chunk)
            } catch {
                throw TorrentKitError.io("write file \(slice.fileIndex): \(error.localizedDescription)")
            }
        }
    }

    /// Reads `length` bytes at `(piece, offset)`, splitting across files as needed.
    public func readBlock(piece: Int, offset: Int, length: Int) async throws -> [UInt8] {
        try await ensurePrepared()
        let global = try globalOffset(piece: piece, offset: offset)
        try validateRange(global: global, length: length)
        return try readGlobal(offset: global, length: length)
    }

    // MARK: - Verification

    /// Reads the full piece, SHA-1s it, and compares to the expected piece hash.
    public func verifyPiece(_ index: Int) async throws -> Bool {
        try await ensurePrepared()
        let size = metainfo.pieceSize(at: index)
        let global = map.pieceGlobalOffset(index)
        let data = try readGlobal(offset: global, length: size)
        let digest = SHA1.digest(data)
        return digest == metainfo.pieces[index].bytes
    }

    /// Verifies every piece, building and storing a fresh bitfield.
    ///
    /// - Parameter progress: Optional callback invoked with `(checked, total)`
    ///   after each piece; runs on the actor.
    @discardableResult
    public func recheckAll(progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> Bitfield {
        try await ensurePrepared()
        var fresh = Bitfield(count: metainfo.pieceCount)
        for index in 0..<metainfo.pieceCount {
            if try await verifyPiece(index) {
                fresh.setBit(index)
            }
            progress?(index + 1, metainfo.pieceCount)
        }
        bitfield = fresh
        return fresh
    }

    /// Marks a piece complete in the tracked bitfield (caller has verified it).
    public func markPieceComplete(_ index: Int) {
        bitfield.setBit(index)
    }

    /// The currently tracked bitfield of complete pieces.
    public func currentBitfield() -> Bitfield { bitfield }

    /// Pre-seeds the tracked bitfield (e.g. from validated resume data).
    public func setBitfield(_ value: Bitfield) {
        precondition(value.count == metainfo.pieceCount, "bitfield count mismatch")
        bitfield = value
    }

    // MARK: - Progress

    /// Completed bytes per file, computed by intersecting completed pieces with
    /// each file's byte range. Matches the bridge's `file_progress()` semantics.
    public func fileProgress() -> [Int64] {
        var completed = [Int64](repeating: 0, count: metainfo.files.count)
        for piece in 0..<metainfo.pieceCount where bitfield[piece] {
            for (fileIndex, range) in metainfo.fileRanges(forPiece: piece) {
                completed[fileIndex] += range.upperBound - range.lowerBound
            }
        }
        return completed
    }

    /// The fraction of the torrent that is complete, in `0...1`.
    public func overallProgress() -> Double {
        guard metainfo.pieceCount > 0 else { return 1 }
        var done: Int64 = 0
        for piece in 0..<metainfo.pieceCount where bitfield[piece] {
            done += Int64(metainfo.pieceSize(at: piece))
        }
        guard metainfo.totalLength > 0 else { return 1 }
        return Double(done) / Double(metainfo.totalLength)
    }

    // MARK: - Filesystem operations

    /// Moves the content subtree to a new save directory and reopens handles.
    public func relocate(to newDirectory: URL) async throws {
        try closeAllHandles()
        let fm = FileManager.default
        let newRoot = map.contentRoot(saveDirectory: newDirectory)
        do {
            try fm.createDirectory(at: newDirectory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: newRoot.path) {
                try fm.removeItem(at: newRoot)
            }
            // For single-file torrents the "root" is the save directory itself;
            // move the individual file instead of the directory.
            if metainfo.isSingleFile {
                let oldFile = map.fileURL(0, contentRoot: contentRoot)
                let newFile = map.fileURL(0, contentRoot: newRoot)
                try fm.createDirectory(at: newFile.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: newFile.path) { try fm.removeItem(at: newFile) }
                try fm.moveItem(at: oldFile, to: newFile)
            } else {
                try fm.moveItem(at: contentRoot, to: newRoot)
            }
        } catch {
            throw TorrentKitError.io("relocate: \(error.localizedDescription)")
        }
        contentRoot = newRoot
    }

    /// Deletes the content subtree (for `removeTorrent(deletingFiles: true)`).
    public func deleteFiles() async throws {
        try closeAllHandles()
        let fm = FileManager.default
        let target = metainfo.isSingleFile ? map.fileURL(0, contentRoot: contentRoot) : contentRoot
        if fm.fileExists(atPath: target.path) {
            do {
                try fm.removeItem(at: target)
            } catch {
                throw TorrentKitError.io("delete files: \(error.localizedDescription)")
            }
        }
    }

    /// Closes all open file handles (call before shutdown).
    public func close() async {
        try? closeAllHandles()
    }

    // MARK: - Private

    private func ensurePrepared() async throws {
        if !prepared { try await prepare() }
    }

    /// Resolves a possibly-hostile `(piece, offset)` to a global byte offset,
    /// validating the piece index and guarding every multiply/add against `Int64`
    /// overflow *before* it is performed. A peer-supplied out-of-range `.piece`
    /// (or `.request`) index is rejected with a thrown error rather than trapping.
    private func globalOffset(piece: Int, offset: Int) throws -> Int64 {
        guard offset >= 0, let pieceStart = map.safePieceGlobalOffset(piece) else {
            throw TorrentKitError.io("bad piece/offset")
        }
        let (global, overflow) = pieceStart.addingReportingOverflow(Int64(offset))
        guard !overflow else { throw TorrentKitError.io("bad piece/offset") }
        return global
    }

    /// Ensures a `(piece, offset, length)` block lies entirely within its own
    /// piece — i.e. `0 <= offset`, `0 <= length`, and `offset + length <=
    /// pieceSize(at: piece)` — using overflow-safe arithmetic on the (possibly
    /// hostile) wire values. Rejects an out-of-range piece index up front so the
    /// later `pieceSize(at:)` precondition can never trap.
    private func validateBlockWithinPiece(piece: Int, offset: Int, length: Int) throws {
        guard piece >= 0, piece < metainfo.pieceCount, offset >= 0, length >= 0 else {
            throw TorrentKitError.io("block out of piece bounds")
        }
        let (end, overflow) = offset.addingReportingOverflow(length)
        guard !overflow, end <= metainfo.pieceSize(at: piece) else {
            throw TorrentKitError.io("block out of piece bounds")
        }
    }

    private func validateRange(global: Int64, length: Int) throws {
        guard global >= 0, length >= 0 else {
            throw TorrentKitError.io("range out of bounds")
        }
        let (end, overflow) = global.addingReportingOverflow(Int64(length))
        guard !overflow, end <= metainfo.totalLength else {
            throw TorrentKitError.io("range out of bounds")
        }
    }

    private func readGlobal(offset: Int64, length: Int) throws -> [UInt8] {
        guard length > 0 else { return [] }
        var out = [UInt8](repeating: 0, count: length)
        for slice in map.slices(globalOffset: offset, length: length) {
            let handle = try handle(for: slice.fileIndex)
            do {
                try handle.seek(toOffset: UInt64(slice.fileOffset))
            } catch {
                throw TorrentKitError.io("seek file \(slice.fileIndex): \(error.localizedDescription)")
            }
            let data: Data
            do {
                data = try handle.read(upToCount: slice.length) ?? Data()
            } catch {
                throw TorrentKitError.io("read file \(slice.fileIndex): \(error.localizedDescription)")
            }
            // A short read (sparse/unwritten tail) leaves zeros, which is correct
            // for a not-yet-downloaded region.
            let count = Swift.min(data.count, slice.length)
            if count > 0 {
                out.withUnsafeMutableBytes { dest in
                    data.copyBytes(
                        to: dest.baseAddress!.advanced(by: slice.bufferOffset).assumingMemoryBound(to: UInt8.self),
                        count: count
                    )
                }
            }
        }
        return out
    }

    private func handle(for fileIndex: Int) throws -> FileHandle {
        if let existing = handles[fileIndex] { return existing }
        let url = map.fileURL(fileIndex, contentRoot: contentRoot)
        let handle = try openHandle(at: url)
        handles[fileIndex] = handle
        return handle
    }

    private func openHandle(at url: URL) throws -> FileHandle {
        do {
            return try FileHandle(forUpdating: url)
        } catch {
            throw TorrentKitError.io("open \(url.path): \(error.localizedDescription)")
        }
    }

    private func closeAllHandles() throws {
        for handle in handles.values {
            try? handle.close()
        }
        handles.removeAll()
    }
}
