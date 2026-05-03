import Foundation
import SwiftData

@MainActor
protocol DownloadRecordStoring: AnyObject {
    func fetchSnapshots() throws -> [TorrentSnapshot]
    func fetchRestorableRecords() throws -> [RestorableDownloadRecord]
    func upsert(_ snapshot: TorrentSnapshot, magnetURI: String?, savePath: String) throws
    func delete(id: TorrentID) throws
}

struct RestorableDownloadRecord: Equatable, Sendable {
    var snapshot: TorrentSnapshot
    var magnetURI: String?
    var savePath: String
    var downloadedFiles: [DownloadedFileMetadata]
    var resumeData: Data?
}

extension DownloadRecordStoring {
    func fetchRestorableRecords() throws -> [RestorableDownloadRecord] {
        try fetchSnapshots().compactMap { snapshot in
            guard let savePath = snapshot.savePath, savePath.isEmpty == false else {
                return nil
            }

            return RestorableDownloadRecord(
                snapshot: snapshot,
                magnetURI: nil,
                savePath: savePath,
                downloadedFiles: DownloadedFileMetadata.metadata(for: snapshot, savePath: savePath),
                resumeData: snapshot.resumeData
            )
        }
    }
}

@MainActor
final class DownloadRecordStore: DownloadRecordStoring {
    private let modelContext: ModelContext

    init(modelContext: ModelContext) {
        self.modelContext = modelContext
    }

    func fetchSnapshots() throws -> [TorrentSnapshot] {
        let descriptor = FetchDescriptor<DownloadRecord>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )

        return try modelContext.fetch(descriptor).map(\.torrentSnapshot)
    }

    func fetchRestorableRecords() throws -> [RestorableDownloadRecord] {
        let descriptor = FetchDescriptor<DownloadRecord>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )

        return try modelContext.fetch(descriptor).map(\.restorableRecord)
    }

    func upsert(_ snapshot: TorrentSnapshot, magnetURI: String? = nil, savePath: String) throws {
        let idRawValue = snapshot.id.rawValue
        var descriptor = FetchDescriptor<DownloadRecord>(
            predicate: #Predicate { record in
                record.idRawValue == idRawValue
            }
        )
        descriptor.fetchLimit = 1

        let now = Date()
        if let record = try modelContext.fetch(descriptor).first {
            record.update(from: snapshot, magnetURI: magnetURI, savePath: savePath, updatedAt: now)
        } else {
            let record = DownloadRecord(
                snapshot: snapshot,
                magnetURI: magnetURI,
                savePath: savePath,
                createdAt: now,
                updatedAt: now
            )
            modelContext.insert(record)
        }

        try modelContext.save()
    }

    func delete(id: TorrentID) throws {
        let idRawValue = id.rawValue
        var descriptor = FetchDescriptor<DownloadRecord>(
            predicate: #Predicate { record in
                record.idRawValue == idRawValue
            }
        )
        descriptor.fetchLimit = 1

        guard let record = try modelContext.fetch(descriptor).first else {
            return
        }

        modelContext.delete(record)
        try modelContext.save()
    }
}
