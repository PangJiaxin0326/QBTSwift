import Testing
@testable import QBTSwift

struct TorrentDetailsStateTests {
    @Test func detailRowsUseSnapshotDerivedSizeAndCompletionValues() {
        let snapshot = TorrentSnapshot(
            id: TorrentID(rawValue: "btih:details"),
            name: "Restored Torrent",
            progress: 0.5,
            state: .stoppedDownloading,
            sizeBytes: 0,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            category: "",
            tags: [],
            trackers: [],
            files: [
                TorrentFileSnapshot(
                    path: "restored.bin",
                    sizeBytes: 4_096,
                    progress: 1,
                    priority: .normal
                )
            ]
        )

        let details = TorrentDetailsState(snapshot: snapshot)

        #expect(details.progress == 1)
        #expect(row("Total Size", in: details) == TransferFormatters.byteCount(4_096))
        #expect(row("Completed", in: details) == TransferFormatters.byteCount(4_096))
        #expect(row("Remaining", in: details) == TransferFormatters.byteCount(0))
    }

    private func row(_ label: String, in details: TorrentDetailsState) -> String? {
        details.generalRows.first { $0.label == label }?.value
    }
}
