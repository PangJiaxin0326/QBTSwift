//
//  PieceFileMap.swift
//  TorrentKit — Storage
//
//  Maps the torrent's logical byte stream onto its constituent files. A read or
//  write at a global offset is split at file boundaries into per-file slices.
//

import Foundation

/// A contiguous slice of one file within the torrent's logical byte stream.
struct FileSlice: Sendable, Hashable {
    /// The index of the file in `metainfo.files`.
    let fileIndex: Int
    /// The byte offset within that file.
    let fileOffset: Int64
    /// The slice length in bytes.
    let length: Int
    /// The offset of this slice within the originating block (for buffer copies).
    let bufferOffset: Int
}

/// Resolves global byte ranges into per-file slices, using precomputed offsets.
struct PieceFileMap: Sendable {
    let metainfo: TorrentMetainfo

    init(metainfo: TorrentMetainfo) {
        self.metainfo = metainfo
    }

    /// The total content length.
    var totalLength: Int64 { metainfo.totalLength }

    /// Splits the global byte range `[globalOffset, globalOffset + length)` into
    /// per-file slices, in file order.
    ///
    /// - Precondition: the range lies within `[0, totalLength)`.
    func slices(globalOffset: Int64, length: Int) -> [FileSlice] {
        precondition(globalOffset >= 0, "negative global offset")
        precondition(length >= 0, "negative length")
        let end = globalOffset + Int64(length)
        precondition(end <= totalLength, "range exceeds total length")

        var slices: [FileSlice] = []
        var bufferOffset = 0
        for (index, file) in metainfo.files.enumerated() {
            let fileStart = file.offset
            let fileEnd = file.offset + file.length
            if fileEnd <= globalOffset { continue }
            if fileStart >= end { break }
            let lo = Swift.max(globalOffset, fileStart)
            let hi = Swift.min(end, fileEnd)
            let sliceLength = Int(hi - lo)
            if sliceLength > 0 {
                slices.append(
                    FileSlice(
                        fileIndex: index,
                        fileOffset: lo - fileStart,
                        length: sliceLength,
                        bufferOffset: bufferOffset
                    )
                )
                bufferOffset += sliceLength
            }
        }
        return slices
    }

    /// The global byte offset where a piece begins.
    func pieceGlobalOffset(_ index: Int) -> Int64 {
        Int64(index) * Int64(metainfo.pieceLength)
    }

    /// The full path of a file on disk, rooted at the torrent's content directory.
    ///
    /// - Single-file torrents store content at `saveDirectory/<name>`.
    /// - Multi-file torrents store content under `saveDirectory/<name>/…`.
    func fileURL(_ fileIndex: Int, contentRoot: URL) -> URL {
        let file = metainfo.files[fileIndex]
        var url = contentRoot
        for component in file.path {
            url.appendPathComponent(component)
        }
        return url
    }

    /// The directory that holds the torrent's content.
    ///
    /// For multi-file torrents this is `saveDirectory/<name>`; for single-file
    /// torrents the content lives directly in `saveDirectory`.
    func contentRoot(saveDirectory: URL) -> URL {
        if metainfo.isSingleFile {
            return saveDirectory
        }
        return saveDirectory.appendingPathComponent(metainfo.name)
    }
}
