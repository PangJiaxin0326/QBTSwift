import Foundation
import Testing
@testable import QBTSwift

struct TorrentSnapshotTests {
    @Test func completedBytesClampsAtTotalForMaximumSizedTorrent() {
        let snapshot = TorrentSnapshot(
            id: TorrentID(rawValue: "btih:huge"),
            name: "Huge Torrent",
            progress: 1,
            state: .downloading,
            sizeBytes: Int64.max,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            category: "",
            tags: [],
            trackers: []
        )

        #expect(snapshot.completedBytes == Int64.max)
        #expect(snapshot.remainingBytes == 0)
    }

    @Test func originalSizeBytesClampsOverflowingFileTotals() {
        let snapshot = TorrentSnapshot(
            id: TorrentID(rawValue: "btih:huge-files"),
            name: "Huge Files",
            progress: 0,
            state: .downloading,
            sizeBytes: 0,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            category: "",
            tags: [],
            trackers: [],
            files: [
                TorrentFileSnapshot(path: "a.bin", sizeBytes: Int64.max, progress: 0, priority: .normal),
                TorrentFileSnapshot(path: "b.bin", sizeBytes: 1, progress: 0, priority: .normal)
            ]
        )

        #expect(snapshot.originalSizeBytes == Int64.max)
    }

    @Test func completedBytesUsesCompletionStateWhenRawProgressIsNotFinite() {
        let snapshot = TorrentSnapshot(
            id: TorrentID(rawValue: "btih:completed-nan"),
            name: "Completed",
            progress: .nan,
            state: .stoppedUploading,
            sizeBytes: 1_024,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            category: "",
            tags: [],
            trackers: []
        )

        #expect(snapshot.completedBytes == 1_024)
        #expect(snapshot.remainingBytes == 0)
    }

    @Test func activeSeedingStateCountsAsDoneWhenRawProgressIsNotFinite() {
        let snapshot = TorrentSnapshot(
            id: TorrentID(rawValue: "btih:forced-seed-nan"),
            name: "Forced Seed",
            progress: .nan,
            state: .forcedUploading,
            sizeBytes: 1_024,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            category: "",
            tags: [],
            trackers: []
        )

        #expect(snapshot.isDone)
        #expect(snapshot.completedBytes == 1_024)
    }

    @Test func completedBytesUsesFileCompletionWhenRawProgressIsNotFinite() {
        let snapshot = TorrentSnapshot(
            id: TorrentID(rawValue: "btih:files-complete-nan"),
            name: "Files Complete",
            progress: .nan,
            state: .downloading,
            sizeBytes: 0,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            category: "",
            tags: [],
            trackers: [],
            files: [
                TorrentFileSnapshot(path: "a.bin", sizeBytes: 512, progress: 1, priority: .normal),
                TorrentFileSnapshot(path: "b.bin", sizeBytes: 512, progress: 1, priority: .normal)
            ]
        )

        #expect(snapshot.completedBytes == 1_024)
        #expect(snapshot.remainingBytes == 0)
    }
}
