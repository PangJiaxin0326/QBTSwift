import Foundation
import SwiftData

@Model
final class DownloadRecord {
    @Attribute(.unique) var idRawValue: String
    var magnetURI: String?
    var name: String
    var savePath: String
    var progress: Double
    var stateRawValue: String
    var sizeBytes: Int64
    var totalDoneBytes: Int64
    var downloadRateBytesPerSecond: Int64
    var uploadRateBytesPerSecond: Int64
    var ratio: Double
    var category: String?
    var tagsData: String?
    var detailsData: Data?
    var downloadedFilesData: Data?
    @Attribute(.externalStorage) var resumeData: Data?
    var createdAt: Date
    var updatedAt: Date

    init(
        idRawValue: String,
        magnetURI: String?,
        name: String,
        savePath: String,
        progress: Double,
        stateRawValue: String,
        sizeBytes: Int64,
        totalDoneBytes: Int64,
        downloadRateBytesPerSecond: Int64,
        uploadRateBytesPerSecond: Int64,
        ratio: Double,
        category: String? = nil,
        tagsData: String? = nil,
        detailsData: Data? = nil,
        downloadedFilesData: Data? = nil,
        resumeData: Data? = nil,
        createdAt: Date,
        updatedAt: Date
    ) {
        self.idRawValue = idRawValue
        self.magnetURI = magnetURI
        self.name = name
        self.savePath = savePath
        self.progress = progress
        self.stateRawValue = stateRawValue
        self.sizeBytes = sizeBytes
        self.totalDoneBytes = totalDoneBytes
        self.downloadRateBytesPerSecond = downloadRateBytesPerSecond
        self.uploadRateBytesPerSecond = uploadRateBytesPerSecond
        self.ratio = ratio
        self.category = category
        self.tagsData = tagsData
        self.detailsData = detailsData
        self.downloadedFilesData = downloadedFilesData
        self.resumeData = resumeData
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

extension DownloadRecord {
    convenience init(
        snapshot: TorrentSnapshot,
        magnetURI: String?,
        savePath: String,
        createdAt: Date,
        updatedAt: Date
    ) {
        let downloadedFiles = Self.downloadedFiles(for: snapshot, savePath: savePath)
        self.init(
            idRawValue: snapshot.id.rawValue,
            magnetURI: magnetURI,
            name: snapshot.name,
            savePath: savePath,
            progress: snapshot.progress,
            stateRawValue: snapshot.state.rawValue,
            sizeBytes: Self.sizeBytes(for: snapshot, downloadedFiles: downloadedFiles),
            totalDoneBytes: Self.totalDoneBytes(for: snapshot, downloadedFiles: downloadedFiles),
            downloadRateBytesPerSecond: snapshot.downloadRateBytesPerSecond,
            uploadRateBytesPerSecond: snapshot.uploadRateBytesPerSecond,
            ratio: snapshot.ratio,
            category: snapshot.category.nilIfEmpty,
            tagsData: Self.tagsData(for: snapshot.tags),
            detailsData: Self.detailsData(for: snapshot),
            downloadedFilesData: Self.downloadedFilesData(for: downloadedFiles),
            resumeData: snapshot.resumeData,
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    var torrentSnapshot: TorrentSnapshot {
        let details = Self.details(from: detailsData)
        let downloadedFiles = Self.downloadedFiles(from: downloadedFilesData)
        let restoredFiles = details.files.isEmpty
            ? downloadedFiles.map(\.torrentFileSnapshot)
            : details.files
        let restoredFilesSizeBytes = restoredFiles.reduce(Int64(0)) { total, file in
            total + max(0, file.sizeBytes)
        }
        let restoredSizeBytes = max(
            sizeBytes,
            DownloadedFileMetadata.totalSizeBytes(downloadedFiles),
            restoredFilesSizeBytes
        )
        let filesAreComplete = DownloadedFileMetadata.allFilesComplete(downloadedFiles)
            || Self.filesAreComplete(restoredFiles)
        let restoredProgress = filesAreComplete ? 1 : progress
        let restoredState = Self.restoredState(rawValue: stateRawValue, filesAreComplete: filesAreComplete)
        return TorrentSnapshot(
            id: TorrentID(rawValue: idRawValue),
            name: name,
            progress: restoredProgress,
            state: restoredState,
            sizeBytes: restoredSizeBytes,
            downloadRateBytesPerSecond: downloadRateBytesPerSecond,
            uploadRateBytesPerSecond: uploadRateBytesPerSecond,
            ratio: ratio,
            eta: nil,
            savePath: savePath,
            category: category ?? "",
            tags: Self.tags(from: tagsData),
            trackers: details.trackers,
            files: restoredFiles,
            peers: details.peers,
            webSeeds: details.webSeeds,
            pieceAvailability: details.pieceAvailability,
            limits: details.limits,
            queue: details.queue,
            shareRules: details.shareRules,
            resumeData: resumeData
        )
    }

    var restorableRecord: RestorableDownloadRecord {
        let snapshot = torrentSnapshot
        let downloadedFiles = Self.restorableDownloadedFiles(
            storedData: downloadedFilesData,
            snapshot: snapshot,
            savePath: savePath
        )
        return RestorableDownloadRecord(
            snapshot: snapshot,
            magnetURI: magnetURI,
            savePath: savePath,
            downloadedFiles: downloadedFiles,
            resumeData: snapshot.resumeData ?? resumeData
        )
    }

    func update(from snapshot: TorrentSnapshot, magnetURI: String?, savePath: String, updatedAt: Date) {
        let downloadedFiles = Self.downloadedFiles(for: snapshot, savePath: savePath)
        if let magnetURI {
            self.magnetURI = magnetURI
        }
        self.name = snapshot.name
        self.savePath = savePath
        self.progress = snapshot.progress
        self.stateRawValue = snapshot.state.rawValue
        self.sizeBytes = Self.sizeBytes(for: snapshot, downloadedFiles: downloadedFiles)
        self.totalDoneBytes = Self.totalDoneBytes(for: snapshot, downloadedFiles: downloadedFiles)
        self.downloadRateBytesPerSecond = snapshot.downloadRateBytesPerSecond
        self.uploadRateBytesPerSecond = snapshot.uploadRateBytesPerSecond
        self.ratio = snapshot.ratio
        category = snapshot.category.nilIfEmpty
        tagsData = Self.tagsData(for: snapshot.tags)
        detailsData = Self.detailsData(for: snapshot)
        downloadedFilesData = Self.downloadedFilesData(for: downloadedFiles)
        if let resumeData = snapshot.resumeData {
            self.resumeData = resumeData
        }
        self.updatedAt = updatedAt
    }

    private struct PersistedDetails: Codable {
        var trackers: [TrackerSnapshot] = []
        var files: [TorrentFileSnapshot] = []
        var peers: [PeerSnapshot] = []
        var webSeeds: [WebSeedSnapshot] = []
        var pieceAvailability: PieceAvailabilitySnapshot?
        var limits: TorrentLimitsSnapshot = .unlimited
        var queue: TorrentQueueSnapshot = .none
        var shareRules: TorrentShareRuleSnapshot = .defaults
    }

    private static func totalDoneBytes(for snapshot: TorrentSnapshot, downloadedFiles: [DownloadedFileMetadata]) -> Int64 {
        if DownloadedFileMetadata.allFilesComplete(downloadedFiles) {
            return sizeBytes(for: snapshot, downloadedFiles: downloadedFiles)
        }

        guard snapshot.progress.isFinite else {
            return 0
        }

        let completedBytes = Double(snapshot.originalSizeBytes) * snapshot.displayProgress
        return Int64(completedBytes.rounded())
    }

    private static func sizeBytes(for snapshot: TorrentSnapshot, downloadedFiles: [DownloadedFileMetadata]) -> Int64 {
        max(snapshot.originalSizeBytes, DownloadedFileMetadata.totalSizeBytes(downloadedFiles))
    }

    private static func tagsData(for tags: Set<String>) -> String? {
        let value = tags.sorted().joined(separator: ",")
        return value.isEmpty ? nil : value
    }

    private static func tags(from value: String?) -> Set<String> {
        guard let value else {
            return []
        }

        return Set(value.split(separator: ",").map(String.init).filter { $0.isEmpty == false })
    }

    private static func detailsData(for snapshot: TorrentSnapshot) -> Data? {
        let details = PersistedDetails(
            trackers: snapshot.trackers,
            files: snapshot.files,
            peers: snapshot.peers,
            webSeeds: snapshot.webSeeds,
            pieceAvailability: snapshot.pieceAvailability,
            limits: snapshot.limits,
            queue: snapshot.queue,
            shareRules: snapshot.shareRules
        )

        guard details.trackers.isEmpty == false
            || details.files.isEmpty == false
            || details.peers.isEmpty == false
            || details.webSeeds.isEmpty == false
            || details.pieceAvailability != nil
            || details.limits != .unlimited
            || details.queue != .none
            || details.shareRules != .defaults
        else {
            return nil
        }

        return try? JSONEncoder().encode(details)
    }

    private static func details(from data: Data?) -> PersistedDetails {
        guard let data else {
            return PersistedDetails()
        }

        return (try? JSONDecoder().decode(PersistedDetails.self, from: data)) ?? PersistedDetails()
    }

    private static func downloadedFiles(for snapshot: TorrentSnapshot, savePath: String) -> [DownloadedFileMetadata] {
        DownloadedFileMetadata.metadata(for: snapshot, savePath: savePath)
    }

    private static func downloadedFilesData(for downloadedFiles: [DownloadedFileMetadata]) -> Data? {
        guard downloadedFiles.isEmpty == false else {
            return nil
        }

        return try? JSONEncoder().encode(downloadedFiles)
    }

    private static func downloadedFiles(from data: Data?) -> [DownloadedFileMetadata] {
        guard let data else {
            return []
        }

        return (try? JSONDecoder().decode([DownloadedFileMetadata].self, from: data)) ?? []
    }

    private static func restorableDownloadedFiles(
        storedData: Data?,
        snapshot: TorrentSnapshot,
        savePath: String
    ) -> [DownloadedFileMetadata] {
        let storedDownloadedFiles = downloadedFiles(from: storedData)
        if storedDownloadedFiles.isEmpty == false {
            return storedDownloadedFiles
        }

        return downloadedFiles(for: snapshot, savePath: savePath)
    }

    private static func restoredState(rawValue: String, filesAreComplete: Bool) -> TorrentState {
        let state = TorrentState(rawValue: rawValue) ?? .unknown
        guard filesAreComplete, state == .stoppedDownloading else {
            return state
        }

        return .stoppedUploading
    }

    private static func filesAreComplete(_ files: [TorrentFileSnapshot]) -> Bool {
        files.isEmpty == false && files.allSatisfy { file in
            guard file.progress.isFinite else {
                return false
            }

            return file.progress >= 1
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
