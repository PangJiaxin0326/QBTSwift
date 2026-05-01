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
        self.init(
            idRawValue: snapshot.id.rawValue,
            magnetURI: magnetURI,
            name: snapshot.name,
            savePath: savePath,
            progress: snapshot.progress,
            stateRawValue: snapshot.state.rawValue,
            sizeBytes: snapshot.sizeBytes,
            totalDoneBytes: Self.totalDoneBytes(for: snapshot),
            downloadRateBytesPerSecond: snapshot.downloadRateBytesPerSecond,
            uploadRateBytesPerSecond: snapshot.uploadRateBytesPerSecond,
            ratio: snapshot.ratio,
            category: snapshot.category.nilIfEmpty,
            tagsData: Self.tagsData(for: snapshot.tags),
            detailsData: Self.detailsData(for: snapshot),
            createdAt: createdAt,
            updatedAt: updatedAt
        )
    }

    var torrentSnapshot: TorrentSnapshot {
        let details = Self.details(from: detailsData)
        return TorrentSnapshot(
            id: TorrentID(rawValue: idRawValue),
            name: name,
            progress: progress,
            state: TorrentState(rawValue: stateRawValue) ?? .unknown,
            sizeBytes: sizeBytes,
            downloadRateBytesPerSecond: downloadRateBytesPerSecond,
            uploadRateBytesPerSecond: uploadRateBytesPerSecond,
            ratio: ratio,
            eta: nil,
            savePath: savePath,
            category: category ?? "",
            tags: Self.tags(from: tagsData),
            trackers: details.trackers,
            files: details.files,
            peers: details.peers,
            webSeeds: details.webSeeds,
            pieceAvailability: details.pieceAvailability,
            limits: details.limits,
            queue: details.queue,
            shareRules: details.shareRules
        )
    }

    var restorableRecord: RestorableDownloadRecord {
        RestorableDownloadRecord(
            snapshot: torrentSnapshot,
            magnetURI: magnetURI,
            savePath: savePath
        )
    }

    func update(from snapshot: TorrentSnapshot, magnetURI: String?, savePath: String, updatedAt: Date) {
        if let magnetURI {
            self.magnetURI = magnetURI
        }
        self.name = snapshot.name
        self.savePath = savePath
        self.progress = snapshot.progress
        self.stateRawValue = snapshot.state.rawValue
        self.sizeBytes = snapshot.sizeBytes
        self.totalDoneBytes = Self.totalDoneBytes(for: snapshot)
        self.downloadRateBytesPerSecond = snapshot.downloadRateBytesPerSecond
        self.uploadRateBytesPerSecond = snapshot.uploadRateBytesPerSecond
        self.ratio = snapshot.ratio
        category = snapshot.category.nilIfEmpty
        tagsData = Self.tagsData(for: snapshot.tags)
        detailsData = Self.detailsData(for: snapshot)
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

    private static func totalDoneBytes(for snapshot: TorrentSnapshot) -> Int64 {
        guard snapshot.progress.isFinite else {
            return 0
        }

        let completedBytes = Double(snapshot.sizeBytes) * snapshot.progress
        return Int64(completedBytes.rounded())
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
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
