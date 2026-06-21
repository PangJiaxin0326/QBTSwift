//
//  FileEntry.swift
//  TorrentKit — Core
//

/// Per-file download priority. Maps to the app's `TorrentContentPriority`.
///
/// Slice A treats every file as ``normal``; real selective download
/// (``doNotDownload`` skipping) is a later enhancement.
public enum FilePriority: Sendable, Hashable, CaseIterable {
    case doNotDownload
    case low
    case normal
    case high
    case maximum
}

/// A single file within a torrent's content, with progress accounting.
public struct FileEntry: Sendable, Hashable {
    /// The torrent-relative path (POSIX separators).
    public let path: String
    /// The file's total size in bytes.
    public let sizeBytes: Int64
    /// Bytes of this file that are downloaded and verified.
    public let completedBytes: Int64
    /// Completion fraction in `0...1`.
    public let progress: Double
    /// The file's download priority.
    public let priority: FilePriority

    public init(
        path: String,
        sizeBytes: Int64,
        completedBytes: Int64,
        progress: Double,
        priority: FilePriority
    ) {
        self.path = path
        self.sizeBytes = sizeBytes
        self.completedBytes = completedBytes
        self.progress = progress
        self.priority = priority
    }
}
