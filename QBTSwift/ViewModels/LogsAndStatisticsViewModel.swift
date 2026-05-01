import AppKit
import Foundation
import Observation

@MainActor
@Observable
final class LogsAndStatisticsViewModel {
    @ObservationIgnored private let logService: AppLogService
    @ObservationIgnored private let statisticsService: SessionStatisticsService
    @ObservationIgnored private let maximumRecentLogCount: Int
    @ObservationIgnored private let diagnosticsLogLimit: Int
    @ObservationIgnored private let copyDiagnosticsAction: @MainActor @Sendable (String) -> Void
    @ObservationIgnored private var diagnosticsSummary: SessionSummary = .empty
    @ObservationIgnored private var refreshGeneration = 0
    @ObservationIgnored private var logViewGeneration = 0
    @ObservationIgnored private var logClearGeneration = 0

    var selectedLogLevel: AppLogLevel?
    var logSearchText = ""
    var diagnosticsStatusMessage: String?

    private(set) var logEntries: [AppLogEntry] = []
    private(set) var statisticsSnapshot: SessionStatisticsSnapshot = .empty
    private(set) var diagnosticsText = ""

    init(
        logService: AppLogService,
        statisticsService: SessionStatisticsService,
        maximumRecentLogCount: Int = 500,
        diagnosticsLogLimit: Int = 20,
        copyDiagnosticsAction: @escaping @MainActor @Sendable (String) -> Void = LogsAndStatisticsViewModel.copyDiagnosticsToPasteboard
    ) {
        self.logService = logService
        self.statisticsService = statisticsService
        self.maximumRecentLogCount = max(1, maximumRecentLogCount)
        self.diagnosticsLogLimit = max(1, diagnosticsLogLimit)
        self.copyDiagnosticsAction = copyDiagnosticsAction
    }

    var filteredLogEntries: [AppLogEntry] {
        let query = logSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        return logEntries.filter { entry in
            matchesSelectedLevel(entry) && matchesSearch(entry, query: query)
        }
    }

    func refresh(summary: SessionSummary) async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let viewGeneration = logViewGeneration
        let clearGeneration = logClearGeneration
        let fetchedEntries = await logService.entries(limit: maximumRecentLogCount)
        let snapshot = await statisticsService.snapshot(summary: summary)

        guard canApplyRefresh(generation) else {
            return
        }

        diagnosticsSummary = summary
        statisticsSnapshot = snapshot
        applyFetchedLogEntries(
            fetchedEntries,
            capturedViewGeneration: viewGeneration,
            capturedClearGeneration: clearGeneration
        )
        await refreshDiagnostics(summary: summary, refreshGeneration: generation)
    }

    func observeLogEvents() async {
        let stream = await logService.events(bufferingPolicy: .bufferingNewest(maximumRecentLogCount))
        await replayCurrentLogEntries()

        for await event in stream {
            switch event {
            case let .appended(entry):
                append(entry)
            case .cleared:
                clearLocalLogEntries()
            }

            await refreshDiagnostics(summary: diagnosticsSummary, refreshGeneration: refreshGeneration)
        }
    }

    func clearLogs(summary: SessionSummary) async {
        diagnosticsSummary = summary
        await logService.clear()
        clearLocalLogEntries()
        diagnosticsStatusMessage = "Cleared logs."
        await refresh(summary: summary)
    }

    func copyDiagnostics() {
        copyDiagnosticsAction(diagnosticsText)
        diagnosticsStatusMessage = "Copied diagnostics."
    }

    private func replayCurrentLogEntries() async {
        let viewGeneration = logViewGeneration
        let clearGeneration = logClearGeneration
        let fetchedEntries = await logService.entries(limit: maximumRecentLogCount)

        guard Task.isCancelled == false else {
            return
        }

        applyFetchedLogEntries(
            fetchedEntries,
            capturedViewGeneration: viewGeneration,
            capturedClearGeneration: clearGeneration
        )
        await refreshDiagnostics(summary: diagnosticsSummary, refreshGeneration: refreshGeneration)
    }

    private func refreshDiagnostics(summary: SessionSummary, refreshGeneration generation: Int) async {
        let logGeneration = logViewGeneration
        let recentLogs = Array(logEntries.suffix(diagnosticsLogLimit))
        let snapshot = await statisticsService.snapshot(summary: summary)
        let diagnostics = await statisticsService.diagnosticsExport(
            summary: summary,
            recentLogs: recentLogs
        )

        guard canApplyRefresh(generation), logGeneration == logViewGeneration else {
            return
        }

        statisticsSnapshot = snapshot
        diagnosticsText = diagnostics
    }

    private func canApplyRefresh(_ generation: Int) -> Bool {
        Task.isCancelled == false && generation == refreshGeneration
    }

    private func applyFetchedLogEntries(
        _ fetchedEntries: [AppLogEntry],
        capturedViewGeneration: Int,
        capturedClearGeneration: Int
    ) {
        guard capturedClearGeneration == logClearGeneration else {
            return
        }

        if capturedViewGeneration == logViewGeneration {
            replaceLogEntries(with: fetchedEntries)
        } else {
            mergeLogEntries(fetchedEntries)
        }
    }

    private func replaceLogEntries(with entries: [AppLogEntry]) {
        let boundedEntries = Array(entries.suffix(maximumRecentLogCount))
        guard boundedEntries != logEntries else {
            return
        }

        logEntries = boundedEntries
        logViewGeneration += 1
    }

    private func mergeLogEntries(_ entries: [AppLogEntry]) {
        guard entries.isEmpty == false else {
            return
        }

        var entriesByID = Dictionary(uniqueKeysWithValues: logEntries.map { ($0.id, $0) })
        for entry in entries {
            entriesByID[entry.id] = entry
        }

        let mergedEntries = Array(entriesByID.values.sorted { $0.id < $1.id }.suffix(maximumRecentLogCount))
        guard mergedEntries != logEntries else {
            return
        }

        logEntries = mergedEntries
        logViewGeneration += 1
    }

    private func clearLocalLogEntries() {
        logClearGeneration += 1
        guard logEntries.isEmpty == false else {
            return
        }

        logEntries.removeAll()
        logViewGeneration += 1
    }

    private func append(_ entry: AppLogEntry) {
        guard logEntries.contains(where: { $0.id == entry.id }) == false else {
            return
        }

        logEntries.append(entry)
        if logEntries.count > maximumRecentLogCount {
            logEntries.removeFirst(logEntries.count - maximumRecentLogCount)
        }
        logViewGeneration += 1
    }

    private func matchesSelectedLevel(_ entry: AppLogEntry) -> Bool {
        guard let selectedLogLevel else {
            return true
        }

        return entry.level == selectedLogLevel
    }

    private func matchesSearch(_ entry: AppLogEntry, query: String) -> Bool {
        guard query.isEmpty == false else {
            return true
        }

        return entry.message.localizedStandardContains(query)
            || entry.level.displayName.localizedStandardContains(query)
            || entry.level.rawValue.localizedStandardContains(query)
            || entry.subsystem?.localizedStandardContains(query) == true
    }

    private static func copyDiagnosticsToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
