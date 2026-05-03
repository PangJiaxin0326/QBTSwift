import Foundation

struct DownloadedFileMetadata: Codable, Equatable, Hashable, Sendable {
    var relativePath: String
    var fileURL: URL
    var sizeBytes: Int64
    var progress: Double

    var isComplete: Bool {
        normalizedProgress >= 1
    }

    var torrentFileSnapshot: TorrentFileSnapshot {
        TorrentFileSnapshot(
            path: relativePath,
            sizeBytes: sizeBytes,
            progress: normalizedProgress,
            priority: .normal
        )
    }

    init(
        relativePath: String,
        fileURL: URL,
        sizeBytes: Int64,
        progress: Double
    ) {
        self.relativePath = relativePath
        self.fileURL = fileURL
        self.sizeBytes = sizeBytes
        self.progress = progress
    }

    private var normalizedProgress: Double {
        Self.normalizedProgress(progress)
    }

    static func metadata(for snapshot: TorrentSnapshot, savePath: String) -> [DownloadedFileMetadata] {
        let files = snapshot.files.isEmpty ? fallbackFiles(for: snapshot) : snapshot.files
        return files.compactMap { file in
            guard let fileURL = resolvedFileURL(savePath: savePath, relativePath: file.path) else {
                return nil
            }

            return DownloadedFileMetadata(
                relativePath: file.path,
                fileURL: fileURL,
                sizeBytes: file.sizeBytes,
                progress: file.progress
            )
        }
    }

    static func totalSizeBytes(_ metadata: [DownloadedFileMetadata]) -> Int64 {
        metadata.reduce(Int64(0)) { total, file in
            total + max(0, file.sizeBytes)
        }
    }

    static func allFilesComplete(_ metadata: [DownloadedFileMetadata]) -> Bool {
        metadata.isEmpty == false && metadata.allSatisfy(\.isComplete)
    }

    private static func fallbackFiles(for snapshot: TorrentSnapshot) -> [TorrentFileSnapshot] {
        guard snapshot.sizeBytes > 0 else {
            return []
        }

        return [
            TorrentFileSnapshot(
                path: snapshot.name,
                sizeBytes: snapshot.sizeBytes,
                progress: snapshot.progress,
                priority: .normal
            )
        ]
    }

    private static func resolvedFileURL(savePath: String, relativePath: String) -> URL? {
        guard savePath.isEmpty == false, relativePath.isEmpty == false else {
            return nil
        }

        let baseURL = URL(fileURLWithPath: savePath, isDirectory: true).standardizedFileURL
        let fileURL = baseURL.appendingPathComponent(relativePath).standardizedFileURL
        guard fileURL.path == baseURL.path || fileURL.path.hasPrefix(baseURL.path + "/") else {
            return nil
        }

        return fileURL
    }

    private static func normalizedProgress(_ progress: Double) -> Double {
        guard progress.isFinite else {
            return 0
        }

        return min(max(progress, 0), 1)
    }
}
