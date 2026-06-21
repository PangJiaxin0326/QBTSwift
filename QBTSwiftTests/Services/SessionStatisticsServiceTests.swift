import Foundation
import Testing
@testable import QBTSwift

struct SessionStatisticsServiceTests {
    @Test func sessionSummaryClampsOverflowingAggregatedRates() {
        let summary = SessionSummary(torrents: [
            torrent(rate: Int64.max, uploadRate: Int64.max),
            torrent(rate: 1, uploadRate: 1)
        ])

        #expect(summary.downloadRateBytesPerSecond == Int64.max)
        #expect(summary.uploadRateBytesPerSecond == Int64.max)
        #expect(summary.activeCount == 2)
    }

    @Test func sessionSummaryIgnoresNegativeMalformedRates() {
        let summary = SessionSummary(torrents: [
            torrent(rate: -10, uploadRate: -20),
            torrent(rate: 30, uploadRate: 40)
        ])

        #expect(summary.downloadRateBytesPerSecond == 30)
        #expect(summary.uploadRateBytesPerSecond == 40)
        #expect(summary.activeCount == 1)
    }

    @Test func snapshotUsesSummaryForCurrentRatesAndSamplesForHistory() async {
        let service = SessionStatisticsService(maximumSampleCount: 3)
        let summary = SessionSummary(
            torrentCount: 4,
            activeCount: 2,
            downloadRateBytesPerSecond: 999,
            uploadRateBytesPerSecond: 111
        )

        await service.record(
            summary: SessionSummary(torrentCount: 4, activeCount: 2, downloadRateBytesPerSecond: 10, uploadRateBytesPerSecond: 1),
            at: Date(timeIntervalSince1970: 1)
        )
        await service.record(
            summary: SessionSummary(torrentCount: 4, activeCount: 2, downloadRateBytesPerSecond: 40, uploadRateBytesPerSecond: 5),
            at: Date(timeIntervalSince1970: 2)
        )
        await service.record(
            summary: SessionSummary(torrentCount: 4, activeCount: 2, downloadRateBytesPerSecond: 20, uploadRateBytesPerSecond: 7),
            at: Date(timeIntervalSince1970: 3)
        )
        await service.record(
            summary: SessionSummary(torrentCount: 4, activeCount: 2, downloadRateBytesPerSecond: 80, uploadRateBytesPerSecond: 3),
            at: Date(timeIntervalSince1970: 4)
        )

        let snapshot = await service.snapshot(summary: summary)

        #expect(snapshot.summary == summary)
        #expect(snapshot.samples.map(\.downloadRateBytesPerSecond) == [40, 20, 80])
        #expect(snapshot.currentDownloadRateBytesPerSecond == 999)
        #expect(snapshot.currentUploadRateBytesPerSecond == 111)
        #expect(snapshot.peakDownloadRateBytesPerSecond == 80)
        #expect(snapshot.peakUploadRateBytesPerSecond == 7)
        #expect(snapshot.averageDownloadRateBytesPerSecond == 47)
        #expect(snapshot.averageUploadRateBytesPerSecond == 5)
    }

    @Test func snapshotAverageClampsExtremeRates() async {
        let service = SessionStatisticsService(maximumSampleCount: 2)
        let summary = SessionSummary(
            torrentCount: 1,
            activeCount: 1,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0
        )

        await service.record(
            summary: SessionSummary(
                torrentCount: 1,
                activeCount: 1,
                downloadRateBytesPerSecond: Int64.max,
                uploadRateBytesPerSecond: Int64.max
            )
        )
        await service.record(
            summary: SessionSummary(
                torrentCount: 1,
                activeCount: 1,
                downloadRateBytesPerSecond: Int64.max,
                uploadRateBytesPerSecond: Int64.max
            )
        )

        let snapshot = await service.snapshot(summary: summary)

        #expect(snapshot.averageDownloadRateBytesPerSecond == Int64.max)
        #expect(snapshot.averageUploadRateBytesPerSecond == Int64.max)
    }

    @Test func negativeRetentionLimitIsClampedToOneSample() async {
        let service = SessionStatisticsService(maximumSampleCount: -3)

        await service.record(
            summary: SessionSummary(torrentCount: 1, activeCount: 1, downloadRateBytesPerSecond: 10, uploadRateBytesPerSecond: 1),
            at: Date(timeIntervalSince1970: 1)
        )
        await service.record(
            summary: SessionSummary(torrentCount: 1, activeCount: 1, downloadRateBytesPerSecond: 20, uploadRateBytesPerSecond: 2),
            at: Date(timeIntervalSince1970: 2)
        )

        let history = await service.history()

        #expect(history.map(\.downloadRateBytesPerSecond) == [20])
    }

    @Test func diagnosticsExportIncludesStatisticsAndRecentLogs() async {
        let service = SessionStatisticsService(maximumSampleCount: 5)
        let summary = SessionSummary(
            torrentCount: 2,
            activeCount: 1,
            downloadRateBytesPerSecond: 1_024,
            uploadRateBytesPerSecond: 512
        )
        let warning = AppLogEntry(
            id: 1,
            timestamp: Date(timeIntervalSince1970: 10),
            level: .warning,
            message: "Disk space is low",
            subsystem: "Storage"
        )

        await service.record(summary: summary, at: Date(timeIntervalSince1970: 1))
        let diagnostics = await service.diagnosticsExport(summary: summary, recentLogs: [warning])

        #expect(diagnostics.contains("Torrents: 2"))
        #expect(diagnostics.contains("Active: 1"))
        #expect(diagnostics.contains("Current Download:"))
        #expect(diagnostics.contains("Average Upload:"))
        #expect(diagnostics.contains("Samples: 1"))
        #expect(diagnostics.contains("Recent Logs:"))
        #expect(diagnostics.contains("[warning] Storage: Disk space is low"))
    }

    private func torrent(rate: Int64, uploadRate: Int64) -> TorrentSnapshot {
        TorrentSnapshot(
            id: TorrentID(rawValue: UUID().uuidString),
            name: "Torrent",
            progress: 0,
            state: .downloading,
            sizeBytes: 1,
            downloadRateBytesPerSecond: rate,
            uploadRateBytesPerSecond: uploadRate,
            ratio: 0,
            eta: nil,
            category: "",
            tags: [],
            trackers: []
        )
    }
}
