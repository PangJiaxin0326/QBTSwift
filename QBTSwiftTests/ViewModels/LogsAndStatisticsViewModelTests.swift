import Foundation
import Testing
@testable import QBTSwift

@MainActor
struct LogsAndStatisticsViewModelTests {
    @Test func filtersLogsByLevelSearchMessageAndSubsystem() async {
        let logService = AppLogService()
        let statisticsService = SessionStatisticsService()
        let viewModel = LogsAndStatisticsViewModel(
            logService: logService,
            statisticsService: statisticsService
        )
        let summary = SessionSummary.empty

        _ = await logService.append("Session started", level: .info, subsystem: "Session")
        _ = await logService.append("Disk space is low", level: .warning, subsystem: "Storage")
        _ = await logService.append("Tracker failed", level: .error, subsystem: "Network")
        await viewModel.refresh(summary: summary)

        viewModel.selectedLogLevel = .warning
        #expect(viewModel.filteredLogEntries.map(\.message) == ["Disk space is low"])

        viewModel.selectedLogLevel = nil
        viewModel.logSearchText = "network"
        #expect(viewModel.filteredLogEntries.map(\.message) == ["Tracker failed"])

        viewModel.logSearchText = "session"
        #expect(viewModel.filteredLogEntries.map(\.message) == ["Session started"])
    }

    @Test func diagnosticsTextContainsStatsAndRecentLogs() async {
        let logService = AppLogService()
        let statisticsService = SessionStatisticsService()
        let copiedText = CopiedDiagnosticsRecorder()
        let viewModel = LogsAndStatisticsViewModel(
            logService: logService,
            statisticsService: statisticsService,
            diagnosticsLogLimit: 2,
            copyDiagnosticsAction: { text in
                copiedText.record(text)
            }
        )
        let summary = SessionSummary(
            torrentCount: 3,
            activeCount: 2,
            downloadRateBytesPerSecond: 4_096,
            uploadRateBytesPerSecond: 1_024
        )

        await statisticsService.record(summary: summary, at: Date(timeIntervalSince1970: 1))
        _ = await logService.append("Older log", level: .debug)
        _ = await logService.append("Torrent added", level: .notice, subsystem: "AddTorrent")
        _ = await logService.append("Tracker warning", level: .warning, subsystem: "Tracker")
        await viewModel.refresh(summary: summary)

        #expect(viewModel.statisticsSnapshot.currentDownloadRateBytesPerSecond == 4_096)
        #expect(viewModel.diagnosticsText.contains("Torrents: 3"))
        #expect(viewModel.diagnosticsText.contains("Active: 2"))
        #expect(viewModel.diagnosticsText.contains("[notice] AddTorrent: Torrent added"))
        #expect(viewModel.diagnosticsText.contains("[warning] Tracker: Tracker warning"))
        #expect(viewModel.diagnosticsText.contains("Older log") == false)

        viewModel.copyDiagnostics()

        #expect(copiedText.text == viewModel.diagnosticsText)
        #expect(viewModel.diagnosticsStatusMessage == "Copied diagnostics.")
    }

    @Test func clearLogsRemovesEntriesAndUpdatesDiagnostics() async {
        let logService = AppLogService()
        let statisticsService = SessionStatisticsService()
        let viewModel = LogsAndStatisticsViewModel(
            logService: logService,
            statisticsService: statisticsService
        )
        let summary = SessionSummary(torrentCount: 1, activeCount: 0, downloadRateBytesPerSecond: 0, uploadRateBytesPerSecond: 0)

        _ = await logService.append("Will clear", level: .info)
        await viewModel.refresh(summary: summary)
        #expect(viewModel.logEntries.isEmpty == false)

        await viewModel.clearLogs(summary: summary)

        #expect(viewModel.logEntries.isEmpty)
        #expect(viewModel.filteredLogEntries.isEmpty)
        #expect(viewModel.diagnosticsText.contains("Recent Logs:\nNone"))
        #expect(viewModel.diagnosticsStatusMessage == "Cleared logs.")
    }

    @Test func observingLogEventsReplaysCurrentEntriesAndTracksClearEvents() async throws {
        let logService = AppLogService()
        let statisticsService = SessionStatisticsService()
        let viewModel = LogsAndStatisticsViewModel(
            logService: logService,
            statisticsService: statisticsService
        )
        let existingEntry = await logService.append("Existing startup log", level: .info, subsystem: "App")

        let observationTask = Task {
            await viewModel.observeLogEvents()
        }
        defer {
            observationTask.cancel()
        }

        for _ in 0..<20 {
            if await logService.eventSubscriberCount > 0 {
                break
            }

            try await Task.sleep(nanoseconds: 10_000_000)
        }

        for _ in 0..<20 {
            if viewModel.logEntries.contains(existingEntry) {
                break
            }

            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(viewModel.logEntries.contains(existingEntry))

        let appendedEntry = await logService.append("Live warning", level: .warning, subsystem: "Engine")
        for _ in 0..<20 {
            if viewModel.logEntries.contains(appendedEntry) {
                break
            }

            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(viewModel.logEntries.contains(appendedEntry))

        await logService.clear()
        for _ in 0..<20 {
            if viewModel.logEntries.isEmpty {
                break
            }

            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(viewModel.logEntries.isEmpty)

        observationTask.cancel()
        for _ in 0..<20 {
            if await logService.eventSubscriberCount == 0 {
                break
            }

            try await Task.sleep(nanoseconds: 10_000_000)
        }

        #expect(await logService.eventSubscriberCount == 0)
    }

    @Test func refreshAfterExternalClearDoesNotKeepStaleLogEntries() async {
        let logService = AppLogService()
        let statisticsService = SessionStatisticsService()
        let viewModel = LogsAndStatisticsViewModel(
            logService: logService,
            statisticsService: statisticsService
        )
        let summary = SessionSummary.empty

        _ = await logService.append("Will be removed", level: .info)
        await viewModel.refresh(summary: summary)
        #expect(viewModel.logEntries.isEmpty == false)

        await logService.clear()
        await viewModel.refresh(summary: summary)

        #expect(viewModel.logEntries.isEmpty)
        #expect(viewModel.diagnosticsText.contains("Recent Logs:\nNone"))
    }
}

@MainActor
private final class CopiedDiagnosticsRecorder {
    private(set) var text = ""

    func record(_ text: String) {
        self.text = text
    }
}
