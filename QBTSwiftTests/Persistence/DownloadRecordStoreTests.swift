import Foundation
import SwiftData
import Testing
@testable import QBTSwift

@MainActor
struct DownloadRecordStoreTests {
    @Test func upsertInsertsThenUpdatesSameRecord() throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let firstSnapshot = TorrentSnapshot(
            id: TorrentID(rawValue: "debian-stable"),
            name: "Debian Stable",
            progress: 0.25,
            state: .downloading,
            sizeBytes: 1_000,
            downloadRateBytesPerSecond: 100,
            uploadRateBytesPerSecond: 10,
            ratio: 0.1,
            eta: 120,
            category: "Linux",
            tags: ["iso"],
            trackers: []
        )
        var updatedSnapshot = TorrentSnapshot(
            id: firstSnapshot.id,
            name: "Debian Stable Updated",
            progress: 0.75,
            state: .uploading,
            sizeBytes: 2_000,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 300,
            ratio: 1.5,
            eta: nil,
            category: "Linux",
            tags: ["iso", "updated"],
            trackers: [],
            files: [
                TorrentFileSnapshot(
                    path: "debian.iso",
                    sizeBytes: 2_000,
                    progress: 0.75,
                    priority: .normal
                )
            ],
            pieceAvailability: PieceAvailabilitySnapshot(
                totalPieces: 4,
                availablePieces: 3,
                distributedCopies: 1.2
            )
        )
        let resumeData = Data("resume-data".utf8)
        updatedSnapshot.resumeData = resumeData

        try store.upsert(firstSnapshot, magnetURI: "magnet:?xt=urn:btih:debian", savePath: "/Downloads")
        try store.upsert(updatedSnapshot, magnetURI: nil, savePath: "/Volumes/Torrents")

        let records = try context.fetch(FetchDescriptor<DownloadRecord>())

        #expect(records.count == 1)
        #expect(records[0].idRawValue == "debian-stable")
        #expect(records[0].magnetURI == "magnet:?xt=urn:btih:debian")
        #expect(records[0].name == "Debian Stable Updated")
        #expect(records[0].savePath == "/Volumes/Torrents")
        #expect(records[0].progress == 0.75)
        #expect(records[0].stateRawValue == TorrentState.uploading.rawValue)
        #expect(records[0].sizeBytes == 2_000)
        #expect(records[0].totalDoneBytes == 1_500)
        #expect(records[0].downloadRateBytesPerSecond == 0)
        #expect(records[0].uploadRateBytesPerSecond == 300)
        #expect(records[0].ratio == 1.5)
        #expect(records[0].category == "Linux")
        #expect(records[0].tagsData == "iso,updated")
        #expect(records[0].detailsData != nil)
        #expect(records[0].downloadedFilesData != nil)
        #expect(records[0].resumeData == resumeData)
        #expect(records[0].updatedAt >= records[0].createdAt)
    }

    @Test func fetchSnapshotsRestoresTransferRows() throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let firstSnapshot = TorrentSnapshot.previewTorrents[0]
        let secondSnapshot = TorrentSnapshot.previewTorrents[1]
        let magnetURI = "magnet:?xt=urn:btih:preview&dn=Preview"

        try store.upsert(firstSnapshot, magnetURI: magnetURI, savePath: "/Downloads")
        try store.upsert(secondSnapshot, magnetURI: nil, savePath: "/Downloads")

        let snapshots = try store.fetchSnapshots()
        let records = try store.fetchRestorableRecords()

        #expect(snapshots.map(\.id) == [firstSnapshot.id, secondSnapshot.id])
        #expect(snapshots.map(\.name) == [firstSnapshot.name, secondSnapshot.name])
        #expect(snapshots.map(\.progress) == [firstSnapshot.progress, secondSnapshot.progress])
        #expect(snapshots.map(\.state) == [firstSnapshot.state, secondSnapshot.state])
        #expect(snapshots.map(\.sizeBytes) == [firstSnapshot.sizeBytes, secondSnapshot.sizeBytes])
        #expect(snapshots.map(\.downloadRateBytesPerSecond) == [
            firstSnapshot.downloadRateBytesPerSecond,
            secondSnapshot.downloadRateBytesPerSecond
        ])
        #expect(snapshots.map(\.uploadRateBytesPerSecond) == [
            firstSnapshot.uploadRateBytesPerSecond,
            secondSnapshot.uploadRateBytesPerSecond
        ])
        #expect(snapshots.map(\.ratio) == [firstSnapshot.ratio, secondSnapshot.ratio])
        #expect(snapshots.map(\.savePath) == ["/Downloads", "/Downloads"])
        #expect(snapshots.map(\.category) == [firstSnapshot.category, secondSnapshot.category])
        #expect(snapshots.map(\.tags) == [firstSnapshot.tags, secondSnapshot.tags])
        #expect(snapshots[0].files == firstSnapshot.files)
        #expect(snapshots[0].peers == firstSnapshot.peers)
        #expect(snapshots[0].webSeeds == firstSnapshot.webSeeds)
        #expect(snapshots[0].pieceAvailability == firstSnapshot.pieceAvailability)
        #expect(snapshots[0].limits == firstSnapshot.limits)
        #expect(snapshots[0].queue == firstSnapshot.queue)
        #expect(snapshots[0].shareRules == firstSnapshot.shareRules)
        #expect(records.map(\.snapshot.id) == [firstSnapshot.id, secondSnapshot.id])
        #expect(records.map(\.magnetURI) == [magnetURI, nil])
        #expect(records.map(\.savePath) == ["/Downloads", "/Downloads"])
        #expect(records[0].downloadedFiles.map(\.relativePath) == firstSnapshot.files.map(\.path))
        #expect(records[0].downloadedFiles.first?.fileURL.path == "/Downloads/ubuntu-24.04-desktop-amd64.iso")
    }

    @Test func fetchRestorableRecordsRestoresResumeData() throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let resumeData = Data("fast-resume".utf8)
        var snapshot = TorrentSnapshot.previewTorrents[0]
        snapshot.resumeData = resumeData

        try store.upsert(snapshot, magnetURI: nil, savePath: "/Downloads")

        let restoredSnapshot = try #require(try store.fetchSnapshots().first)
        let restoredRecord = try #require(try store.fetchRestorableRecords().first)

        #expect(restoredSnapshot.resumeData == resumeData)
        #expect(restoredRecord.resumeData == resumeData)
    }

    @Test func downloadedMetadataRestoresCompletedSizeAndFileURLs() throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let savePath = "/Downloads/Finished"
        let snapshot = TorrentSnapshot(
            id: TorrentID(rawValue: "finished"),
            name: "Finished",
            progress: 0,
            state: .stoppedDownloading,
            sizeBytes: 0,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            savePath: savePath,
            category: "",
            tags: [],
            trackers: [],
            files: [
                TorrentFileSnapshot(
                    path: "Album/track.flac",
                    sizeBytes: 4_096,
                    progress: 1,
                    priority: .normal
                )
            ]
        )

        try store.upsert(snapshot, magnetURI: nil, savePath: savePath)

        let restoredSnapshot = try #require(try store.fetchSnapshots().first)
        let restoredRecord = try #require(try store.fetchRestorableRecords().first)

        #expect(restoredSnapshot.state == .stoppedUploading)
        #expect(restoredSnapshot.progress == 1)
        #expect(restoredSnapshot.sizeBytes == 4_096)
        #expect(restoredSnapshot.originalSizeBytes == 4_096)
        #expect(restoredRecord.downloadedFiles == [
            DownloadedFileMetadata(
                relativePath: "Album/track.flac",
                fileURL: URL(fileURLWithPath: "/Downloads/Finished/Album/track.flac"),
                sizeBytes: 4_096,
                progress: 1
            )
        ])
    }

    @Test func deleteRemovesMatchingRecordOnly() throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let removedSnapshot = TorrentSnapshot.previewTorrents[0]
        let retainedSnapshot = TorrentSnapshot.previewTorrents[1]

        try store.upsert(removedSnapshot, magnetURI: nil, savePath: "/Downloads")
        try store.upsert(retainedSnapshot, magnetURI: nil, savePath: "/Downloads")

        try store.delete(id: removedSnapshot.id)

        let snapshots = try store.fetchSnapshots()
        #expect(snapshots.map(\.id) == [retainedSnapshot.id])
    }

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceConfiguration.makeModelContainer(configuration: .inMemory)
        return ModelContext(container)
    }
}
