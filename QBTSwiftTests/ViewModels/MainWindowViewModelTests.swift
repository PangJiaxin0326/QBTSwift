import Foundation
import SwiftData
import Testing
@testable import QBTSwift

@MainActor
struct MainWindowViewModelTests {
    @Test func initialStateUsesServiceSnapshotsAndSummary() {
        let service = InMemoryTorrentListService(snapshots: TorrentSnapshot.previewTorrents)
        let viewModel = MainWindowViewModel(torrentListService: service)

        #expect(viewModel.filteredTorrents.count == 2)
        #expect(viewModel.selectedFilterID == .all)
        #expect(viewModel.summary.activeCount == 2)
    }

    @Test func appNavigationCanSelectLogsAndStatisticsSection() {
        let viewModel = MainWindowViewModel(torrentListService: InMemoryTorrentListService(snapshots: []))

        viewModel.showLogsAndStatistics()

        #expect(viewModel.selectedSection == .logsAndStatistics)
    }

    @Test func applyingPreferencesAppliesTorrentSessionSettings() async throws {
        let defaults = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        let applier = RecordingTorrentSessionSettingsApplier()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            sessionSettingsApplier: applier,
            preferences: defaults
        )
        var updated = defaults
        updated.network.listenPort = 51_514
        updated.network.proxyKind = .http
        updated.network.proxyHost = "127.0.0.1"
        updated.network.proxyPort = 8_080
        updated.network.useProxyForGeneralRequests = true
        updated.advanced.enableDHT = false

        viewModel.applyPreferences(updated)

        let settings = try await applier.waitForLastApplied()
        #expect(settings.connection.listenPort == 51_514)
        #expect(settings.proxy.kind == .http)
        #expect(settings.proxy.host == "127.0.0.1")
        #expect(settings.bitTorrent.isDHTEnabled == false)
        for _ in 0..<100 where viewModel.transferActionStatusMessage != "Session settings applied." {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(viewModel.transferActionStatusMessage == "Session settings applied.")
    }

    @Test func loadPreferencesForcesInitialTorrentSessionSettingsApply() async throws {
        let defaults = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        let suiteName = "QBTSwift.MainWindowViewModelTests.\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        userDefaults.removePersistentDomain(forName: suiteName)
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let repository = PreferencesRepository(userDefaults: userDefaults) {
            defaults
        }
        let applier = RecordingTorrentSessionSettingsApplier()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            preferencesRepository: repository,
            sessionSettingsApplier: applier,
            preferences: defaults
        )

        let didLoadPreferences = await viewModel.loadPreferences()

        let settings = try await applier.waitForLastApplied()
        #expect(didLoadPreferences)
        #expect(settings.connection.maximumConnections == defaults.advanced.maximumConnections)
        #expect(settings.connection.maximumConnectionsPerTorrent == defaults.network.maximumConnectionsPerTorrent)
        #expect(viewModel.transferActionStatusMessage == nil)
    }

    @Test func loadPreferencesWaitsForSessionSettingsBeforeWatchedFolderImports() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let torrentFile = watchedFolder.appending(path: "startup.torrent")
        try Data("torrent".utf8).write(to: torrentFile)

        var loadedPreferences = AppPreferences.defaults(downloadsDirectory: saveDirectory)
        loadedPreferences.downloads.watchedFolders = [
            WatchedFolderRule(
                folderURL: watchedFolder,
                saveDirectory: saveDirectory,
                category: "Startup",
                tags: ["boot"],
                startImmediately: true
            )
        ]
        loadedPreferences.network.useProxy = true
        loadedPreferences.network.proxyKind = .http
        loadedPreferences.network.proxyHost = "127.0.0.1"
        loadedPreferences.network.proxyPort = 8_088
        let startupPreferences = loadedPreferences

        let suiteName = "QBTSwift.MainWindowViewModelTests.\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        userDefaults.removePersistentDomain(forName: suiteName)
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let repository = PreferencesRepository(userDefaults: userDefaults) {
            startupPreferences
        }
        let applier = DelayedTorrentSessionSettingsApplier(gatedApplyIndices: [0])
        let engine = RecordingMainWindowTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            preferencesRepository: repository,
            sessionSettingsApplier: applier,
            preferences: AppPreferences.defaults(downloadsDirectory: saveDirectory)
        )

        let loadTask = Task {
            await viewModel.loadPreferences()
        }
        try await applier.waitForStartedCount(1)

        #expect(await engine.recordedTorrentFileRequests().isEmpty)

        await applier.releaseApply(at: 0)
        #expect(await loadTask.value)
        #expect(await applier.appliedSettings().count == 1)

        await viewModel.scanAndImportWatchedFolders()

        let request = try #require(await engine.recordedTorrentFileRequests().first)
        #expect(request.fileURL == torrentFile)
        #expect(request.saveDirectory == saveDirectory)
        #expect(request.category == "Startup")
        #expect(request.tags == ["boot"])
        #expect(request.startImmediately)
    }

    @Test func manualPreferenceApplyWaitsForSessionSettingsBeforeWatchedFolderScan() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let torrentFile = watchedFolder.appending(path: "manual.torrent")
        try Data("torrent".utf8).write(to: torrentFile)

        let applier = DelayedTorrentSessionSettingsApplier(gatedApplyIndices: [0])
        let engine = RecordingMainWindowTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            sessionSettingsApplier: applier,
            preferences: AppPreferences.defaults(downloadsDirectory: saveDirectory)
        )
        var updatedPreferences = AppPreferences.defaults(downloadsDirectory: saveDirectory)
        updatedPreferences.downloads.watchedFolders = [
            WatchedFolderRule(
                folderURL: watchedFolder,
                saveDirectory: saveDirectory,
                category: "Manual",
                tags: ["settings"],
                startImmediately: true
            )
        ]
        updatedPreferences.network.useProxy = true
        updatedPreferences.network.proxyKind = .http
        updatedPreferences.network.proxyHost = "127.0.0.1"
        updatedPreferences.network.proxyPort = 8_088

        let applyTask = try #require(viewModel.applyPreferences(updatedPreferences))
        try await applier.waitForStartedCount(1)

        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        await applier.releaseApply(at: 0)
        #expect(await applyTask.value)

        for _ in 0..<100 where await engine.recordedTorrentFileRequests().isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let request = try #require(await engine.recordedTorrentFileRequests().first)
        #expect(request.fileURL == torrentFile)
        #expect(request.saveDirectory == saveDirectory)
        #expect(request.category == "Manual")
        #expect(request.tags == ["settings"])
        #expect(request.startImmediately)
    }

    @Test func watchedFolderScanWaitsForOverlappingLatestSessionSettingsApply() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let torrentFile = watchedFolder.appending(path: "overlap.torrent")
        try Data("torrent".utf8).write(to: torrentFile)

        let applier = DelayedTorrentSessionSettingsApplier(gatedApplyIndices: [0, 1])
        let engine = RecordingMainWindowTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            sessionSettingsApplier: applier,
            preferences: AppPreferences.defaults(downloadsDirectory: saveDirectory)
        )
        var firstPreferences = AppPreferences.defaults(downloadsDirectory: saveDirectory)
        firstPreferences.downloads.watchedFolders = [
            WatchedFolderRule(folderURL: watchedFolder, saveDirectory: saveDirectory, category: "First")
        ]
        firstPreferences.network.useProxy = true
        firstPreferences.network.proxyKind = .http
        firstPreferences.network.proxyHost = "127.0.0.1"
        firstPreferences.network.proxyPort = 8_088
        var secondPreferences = firstPreferences
        secondPreferences.downloads.watchedFolders = [
            WatchedFolderRule(folderURL: watchedFolder, saveDirectory: saveDirectory, category: "Second")
        ]
        secondPreferences.network.proxyPort = 8_089

        let firstApplyTask = try #require(viewModel.applyPreferences(firstPreferences, scansWatchedFolders: false))
        try await applier.waitForStartedCount(1)
        let scanTask = Task {
            await viewModel.scanAndImportWatchedFolders()
        }
        let secondApplyTask = try #require(viewModel.applyPreferences(secondPreferences, scansWatchedFolders: false))

        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        await applier.releaseApply(at: 0)
        #expect(await firstApplyTask.value)
        try await applier.waitForStartedCount(2)

        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        await applier.releaseApply(at: 1)
        #expect(await secondApplyTask.value)
        await scanTask.value

        let request = try #require(await engine.recordedTorrentFileRequests().first)
        #expect(request.fileURL == torrentFile)
        #expect(request.saveDirectory == saveDirectory)
        #expect(request.category == "Second")
    }

    @Test func watchedFolderScanStopsWhenOverlappingLatestSessionSettingsApplyFails() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try Data("torrent".utf8).write(to: watchedFolder.appending(path: "blocked-overlap.torrent"))

        let applier = DelayedTorrentSessionSettingsApplier(
            gatedApplyIndices: [0, 1],
            failingApplyIndices: [1]
        )
        let engine = RecordingMainWindowTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            sessionSettingsApplier: applier,
            preferences: AppPreferences.defaults(downloadsDirectory: saveDirectory)
        )
        var firstPreferences = AppPreferences.defaults(downloadsDirectory: saveDirectory)
        firstPreferences.downloads.watchedFolders = [
            WatchedFolderRule(folderURL: watchedFolder, saveDirectory: saveDirectory)
        ]
        firstPreferences.network.useProxy = true
        firstPreferences.network.proxyKind = .http
        firstPreferences.network.proxyHost = "127.0.0.1"
        firstPreferences.network.proxyPort = 8_088
        var secondPreferences = firstPreferences
        secondPreferences.network.proxyPort = 8_089

        let firstApplyTask = try #require(viewModel.applyPreferences(firstPreferences, scansWatchedFolders: false))
        try await applier.waitForStartedCount(1)
        let scanTask = Task {
            await viewModel.scanAndImportWatchedFolders()
        }
        let secondApplyTask = try #require(viewModel.applyPreferences(secondPreferences, scansWatchedFolders: false))

        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        await applier.releaseApply(at: 0)
        #expect(await firstApplyTask.value)
        try await applier.waitForStartedCount(2)
        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        await applier.releaseApply(at: 1)
        #expect(await secondApplyTask.value == false)
        await scanTask.value

        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        #expect(viewModel.transferActionErrorMessage == "Could not apply session settings: session rejected")
    }

    @Test func watchedFolderScanRestartsWhenSettingsApplyStartsAfterScanEntry() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let torrentFile = watchedFolder.appending(path: "after-entry.torrent")
        try Data("torrent".utf8).write(to: torrentFile)

        var initialPreferences = AppPreferences.defaults(downloadsDirectory: saveDirectory)
        initialPreferences.downloads.watchedFolders = [
            WatchedFolderRule(folderURL: watchedFolder, saveDirectory: saveDirectory, category: "Stale")
        ]
        var updatedPreferences = initialPreferences
        updatedPreferences.downloads.watchedFolders = [
            WatchedFolderRule(folderURL: watchedFolder, saveDirectory: saveDirectory, category: "Latest")
        ]
        updatedPreferences.network.useProxy = true
        updatedPreferences.network.proxyKind = .http
        updatedPreferences.network.proxyHost = "127.0.0.1"
        updatedPreferences.network.proxyPort = 8_088

        let watchedFolderService = DelayedWatchedTorrentFolderService(gatedScanIndices: [0])
        let applier = DelayedTorrentSessionSettingsApplier(gatedApplyIndices: [0])
        let engine = RecordingMainWindowTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            watchedFolderService: watchedFolderService,
            sessionSettingsApplier: applier,
            preferences: initialPreferences
        )

        let staleScanTask = Task {
            await viewModel.scanAndImportWatchedFolders()
        }
        try await watchedFolderService.waitForStartedScanCount(1)
        let applyTask = try #require(viewModel.applyPreferences(updatedPreferences))
        try await applier.waitForStartedCount(1)
        await watchedFolderService.releaseScan(at: 0)
        try await watchedFolderService.waitForCompletedScanCount(1)

        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        await applier.releaseApply(at: 0)
        #expect(await applyTask.value)

        for _ in 0..<100 where await engine.recordedTorrentFileRequests().isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        await staleScanTask.value

        let requests = await engine.recordedTorrentFileRequests()
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.fileURL == torrentFile)
        #expect(request.saveDirectory == saveDirectory)
        #expect(request.category == "Latest")
    }

    @Test func watchedFolderScanRestartsWhenSettingsApplyStartsDuringEngineAdd() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let torrentFile = watchedFolder.appending(path: "during-add.torrent")
        try Data("torrent".utf8).write(to: torrentFile)

        var initialPreferences = AppPreferences.defaults(downloadsDirectory: saveDirectory)
        initialPreferences.downloads.watchedFolders = [
            WatchedFolderRule(folderURL: watchedFolder, saveDirectory: saveDirectory, category: "Stale")
        ]
        var updatedPreferences = initialPreferences
        updatedPreferences.downloads.watchedFolders = [
            WatchedFolderRule(folderURL: watchedFolder, saveDirectory: saveDirectory, category: "Latest")
        ]
        updatedPreferences.network.useProxy = true
        updatedPreferences.network.proxyKind = .http
        updatedPreferences.network.proxyHost = "127.0.0.1"
        updatedPreferences.network.proxyPort = 8_088

        let engine = RecordingMainWindowTorrentEngine(gatedTorrentFileAddIndices: [0])
        let applier = DelayedTorrentSessionSettingsApplier(firstApplyDelayNanoseconds: 0)
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            sessionSettingsApplier: applier,
            preferences: initialPreferences
        )

        let staleScanTask = Task {
            await viewModel.scanAndImportWatchedFolders()
        }
        try await engine.waitForStartedTorrentFileAddCount(1)
        let applyTask = try #require(viewModel.applyPreferences(updatedPreferences))

        #expect(await applier.appliedSettings().isEmpty)
        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        await engine.releaseTorrentFileAdd(at: 0)
        #expect(await applyTask.value)

        for _ in 0..<100 where await engine.recordedTorrentFileRequests().count < 2 {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        await staleScanTask.value

        let requests = await engine.recordedTorrentFileRequests()
        #expect(requests.count == 2)
        #expect(requests.first?.fileURL == torrentFile)
        #expect(requests.first?.category == "Stale")
        #expect(requests.last?.fileURL == torrentFile)
        #expect(requests.last?.category == "Latest")
        #expect(await engine.recordedRemovalRequests() == [
            RemovalRequest(
                id: TorrentID(rawValue: "file:\(torrentFile.standardizedFileURL.path)"),
                deletingFiles: false
            )
        ])
    }

    @Test func loadPreferencesFailurePreventsStartupWatchedFolderImport() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        try Data("torrent".utf8).write(to: watchedFolder.appending(path: "blocked.torrent"))

        var loadedPreferences = AppPreferences.defaults(downloadsDirectory: saveDirectory)
        loadedPreferences.downloads.watchedFolders = [
            WatchedFolderRule(folderURL: watchedFolder, saveDirectory: saveDirectory)
        ]
        loadedPreferences.network.useProxy = true
        loadedPreferences.network.proxyKind = .http
        loadedPreferences.network.proxyHost = "127.0.0.1"
        loadedPreferences.network.proxyPort = 8_088
        let startupPreferences = loadedPreferences

        let suiteName = "QBTSwift.MainWindowViewModelTests.\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        userDefaults.removePersistentDomain(forName: suiteName)
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let repository = PreferencesRepository(userDefaults: userDefaults) {
            startupPreferences
        }
        let applier = FailingTorrentSessionSettingsApplier()
        let engine = RecordingMainWindowTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            preferencesRepository: repository,
            sessionSettingsApplier: applier,
            preferences: AppPreferences.defaults(downloadsDirectory: saveDirectory)
        )

        let didLoadPreferences = await viewModel.loadPreferences()

        #expect(didLoadPreferences == false)
        #expect(await applier.appliedCount() == 1)
        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        #expect(viewModel.transferActionErrorMessage == "Could not apply session settings: session rejected")

        await viewModel.scanAndImportWatchedFolders()

        #expect(await engine.recordedTorrentFileRequests().isEmpty)
    }

    @Test func nonRuntimePreferenceEditRetriesFailedSessionSettingsBeforeWatchedFolderScan() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let torrentFile = watchedFolder.appending(path: "retry-after-failed-settings.torrent")
        try Data("torrent".utf8).write(to: torrentFile)

        let defaults = AppPreferences.defaults(downloadsDirectory: saveDirectory)
        let applier = DelayedTorrentSessionSettingsApplier(
            gatedApplyIndices: [2],
            failingApplyIndices: [1]
        )
        let engine = RecordingMainWindowTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            sessionSettingsApplier: applier,
            preferences: defaults
        )

        let startupApplyTask = try #require(viewModel.applyPreferences(
            defaults,
            forceSessionSettingsApply: true,
            scansWatchedFolders: false
        ))
        #expect(await startupApplyTask.value)

        var failedRuntimePreferences = defaults
        failedRuntimePreferences.network.useProxy = true
        failedRuntimePreferences.network.proxyKind = .http
        failedRuntimePreferences.network.proxyHost = "127.0.0.1"
        failedRuntimePreferences.network.proxyPort = 8_088
        let failedApplyTask = try #require(viewModel.applyPreferences(
            failedRuntimePreferences,
            scansWatchedFolders: false
        ))
        #expect(await failedApplyTask.value == false)

        var metadataOnlyPreferences = failedRuntimePreferences
        metadataOnlyPreferences.downloads.watchedFolders = [
            WatchedFolderRule(folderURL: watchedFolder, saveDirectory: saveDirectory, category: "Recovered")
        ]
        let retryApplyTask = try #require(viewModel.applyPreferences(metadataOnlyPreferences))
        try await applier.waitForStartedCount(3)

        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        await applier.releaseApply(at: 2)
        #expect(await retryApplyTask.value)

        for _ in 0..<100 where await engine.recordedTorrentFileRequests().isEmpty {
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        let appliedSettings = await applier.appliedSettings()
        #expect(appliedSettings.count == 2)
        #expect(appliedSettings.last?.proxy.host == "127.0.0.1")
        let request = try #require(await engine.recordedTorrentFileRequests().first)
        #expect(request.fileURL == torrentFile)
        #expect(request.category == "Recovered")
    }

    @Test func schedulerReappliesSessionSettingsWithoutManualApply() async throws {
        let defaults = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        let applier = RecordingTorrentSessionSettingsApplier()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            sessionSettingsApplier: applier,
            sessionSettingsSchedulerIntervalNanoseconds: 1_000_000,
            preferences: defaults
        )
        var updated = defaults
        updated.speed.alternativeDownloadLimitKiBPerSecond = 64
        updated.speed.alternativeUploadLimitKiBPerSecond = 32
        updated.speed.scheduler = SpeedSchedulerPreferences(
            isEnabled: true,
            startMinuteOfDay: 0,
            endMinuteOfDay: 1_439,
            days: .everyDay
        )

        viewModel.applyPreferences(updated)

        let applied = try await applier.waitForAppliedCount(2)
        #expect(applied.allSatisfy { $0.speed.scheduler.isEnabled })
        #expect(applied.last?.speed.alternativeDownloadLimitBytesPerSecond == 64 * 1_024)
    }

    @Test func rapidPreferenceAppliesLeaveLatestSessionSettingsApplied() async throws {
        let defaults = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        let applier = DelayedTorrentSessionSettingsApplier()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            sessionSettingsApplier: applier,
            preferences: defaults
        )
        var first = defaults
        first.network.listenPort = 51_001
        var second = defaults
        second.network.listenPort = 51_002

        viewModel.applyPreferences(first)
        viewModel.applyPreferences(second)

        let applied = try await applier.waitForLatestListenPort(51_002)
        #expect(applied.last?.connection.listenPort == 51_002)
        try await Task.sleep(nanoseconds: 150_000_000)
        #expect(await applier.appliedSettings().last?.connection.listenPort == 51_002)
    }

    @Test func addTorrentWorkflowAppendsExecutionLogEntry() async throws {
        let logService = AppLogService()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: FakeTorrentEngine(),
            logService: logService
        )
        viewModel.pendingMagnetURI = "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&dn=Logged%20Add"

        await viewModel.addPendingMagnet()
        await viewModel.logsAndStatisticsViewModel.refresh(summary: viewModel.summary)

        #expect(viewModel.logsAndStatisticsViewModel.logEntries.contains { entry in
            entry.level == .notice
                && entry.subsystem == "Transfers"
                && entry.message == "Added torrent \"Logged Add\"."
            })
    }

    @Test func cancelingFileAddAfterEngineCreatesTorrentRemovesEngineTorrent() async throws {
        let sourceFile = FileManager.default.temporaryDirectory.appending(path: "Cancel-\(UUID().uuidString).torrent")
        try Data("torrent".utf8).write(to: sourceFile)
        defer { try? FileManager.default.removeItem(at: sourceFile) }

        let engine = RecordingMainWindowTorrentEngine(gatedTorrentFileAddIndices: [0])
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine
        )
        viewModel.pendingMagnetURI = sourceFile.absoluteString

        let addTask = Task {
            await viewModel.addPendingMagnet()
        }
        try await engine.waitForStartedTorrentFileAddCount(1)
        addTask.cancel()
        await engine.releaseTorrentFileAdd(at: 0)
        await addTask.value

        let id = TorrentID(rawValue: "file:\(sourceFile.standardizedFileURL.path)")
        #expect(await engine.recordedRemovalRequests() == [RemovalRequest(id: id, deletingFiles: false)])
        #expect(await engine.snapshots().isEmpty)
        #expect(viewModel.torrents.isEmpty)
        #expect(viewModel.addLinkStatusMessage == "Download canceled.")
        #expect(viewModel.addLinkErrorMessage == nil)
    }

    @Test func logsAndStatisticsUseLatestRefreshSummaryForCurrentRates() async {
        let active = makeSnapshot(
            id: "active-stats",
            name: "Active Stats",
            state: .downloading,
            downloadRateBytesPerSecond: 12_345,
            uploadRateBytesPerSecond: 6_789
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [active])
        )

        viewModel.refresh()
        await viewModel.logsAndStatisticsViewModel.refresh(summary: viewModel.summary)

        #expect(viewModel.logsAndStatisticsViewModel.statisticsSnapshot.summary == viewModel.summary)
        #expect(viewModel.logsAndStatisticsViewModel.statisticsSnapshot.currentDownloadRateBytesPerSecond == 12_345)
        #expect(viewModel.logsAndStatisticsViewModel.statisticsSnapshot.currentUploadRateBytesPerSecond == 6_789)
    }

    @Test func externalMagnetOpenPrefillsAddLinkSheet() throws {
        let viewModel = MainWindowViewModel(torrentListService: InMemoryTorrentListService(snapshots: []))
        let magnetURL = try #require(URL(string: "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&dn=External"))

        viewModel.handleExternalOpen(magnetURL)

        #expect(viewModel.isAddLinkSheetPresented)
        #expect(viewModel.pendingMagnetURI == magnetURL.absoluteString)
        #expect(viewModel.addLinkStatusMessage == "Ready to add external torrent.")
        #expect(viewModel.addLinkErrorMessage == nil)
    }

    @Test func externalMagnetOpenBeforePreferenceLoadUsesLoadedDownloadPath() async throws {
        let fallbackPreferences = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Fallback", isDirectory: true))
        var loadedPreferences = fallbackPreferences
        loadedPreferences.downloads.defaultSavePath = "/Configured"
        loadedPreferences.downloads.startTransfersAfterAdding = false
        let repository = PreferencesRepository(defaultsProvider: { fallbackPreferences })
        await repository.save(loadedPreferences)
        let engine = RecordingMainWindowTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            preferencesRepository: repository,
            preferences: fallbackPreferences
        )
        let magnetURL = try #require(URL(string: "magnet:?xt=urn:btih:cccccccccccccccccccccccccccccccccccccccc&dn=External"))

        viewModel.handleExternalOpen(magnetURL)

        #expect(viewModel.isAddLinkSheetPresented == false)

        #expect(await viewModel.loadPreferences())
        #expect(viewModel.isAddLinkSheetPresented)
        #expect(viewModel.pendingMagnetURI == magnetURL.absoluteString)
        #expect(viewModel.pendingSavePath == "/Configured")
        #expect(viewModel.pendingStartPaused)

        await viewModel.addPendingMagnet()

        let request = try #require(await engine.recordedMagnetRequests().first)
        #expect(request.saveDirectory.path == "/Configured")
        #expect(request.startImmediately == false)
    }

    @Test func externalTorrentFileOpenPrefillsAddLinkSheet() {
        let viewModel = MainWindowViewModel(torrentListService: InMemoryTorrentListService(snapshots: []))
        let torrentFileURL = URL(fileURLWithPath: "/tmp/External.TORRENT")

        viewModel.handleExternalOpen(torrentFileURL)

        #expect(viewModel.isAddLinkSheetPresented)
        #expect(viewModel.pendingMagnetURI == torrentFileURL.absoluteString)
        #expect(viewModel.addLinkStatusMessage == "Ready to add external torrent.")
        #expect(viewModel.addLinkErrorMessage == nil)
    }

    @Test func duplicateExternalOpenDoesNotResetPresentedAddLinkSheet() throws {
        let viewModel = MainWindowViewModel(torrentListService: InMemoryTorrentListService(snapshots: []))
        let magnetURL = try #require(URL(string: "magnet:?xt=urn:btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb&dn=External"))

        viewModel.handleExternalOpen(magnetURL)
        viewModel.addLinkErrorMessage = "Keep current sheet state."
        viewModel.addLinkStatusMessage = "Keep current sheet status."
        viewModel.handleExternalOpen(magnetURL)

        #expect(viewModel.isAddLinkSheetPresented)
        #expect(viewModel.pendingMagnetURI == magnetURL.absoluteString)
        #expect(viewModel.addLinkErrorMessage == "Keep current sheet state.")
        #expect(viewModel.addLinkStatusMessage == "Keep current sheet status.")
    }

    @Test func platformIntegrationAppliesLatestSummaryAndPreferences() async {
        let active = makeSnapshot(
            id: "platform-stats",
            name: "Platform Stats",
            state: .downloading,
            downloadRateBytesPerSecond: 8_192,
            uploadRateBytesPerSecond: 2_048
        )
        let platformIntegrationService = RecordingMacOSPlatformIntegrationService()
        var preferences = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        preferences.macOSIntegration.menuBarSpeedItemEnabled = true
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [active]),
            platformIntegrationService: platformIntegrationService,
            preferences: preferences
        )

        viewModel.refresh()
        await viewModel.applyMacOSPlatformIntegration()

        let applications = await platformIntegrationService.appliedRequests()
        #expect(applications.last?.summary == viewModel.summary)
        #expect(applications.last?.input == MacOSPlatformApplyInput(torrents: viewModel.torrents))
        #expect(applications.last?.preferences == preferences.macOSIntegration)
    }

    @Test func platformIntegrationUsesTorrentStateWhenSummaryDoesNotChange() async throws {
        let queued = makeSnapshot(
            id: "platform-state-only",
            name: "Platform State Only",
            state: .queuedDownloading,
            eta: nil
        )
        let stopped = makeSnapshot(
            id: "platform-state-only",
            name: "Platform State Only",
            state: .stoppedDownloading,
            eta: nil
        )
        let engine = RecordingMainWindowTorrentEngine(initialSnapshots: [queued])
        await engine.setRefreshedSnapshots([stopped])
        let platformIntegrationService = MacOSPlatformIntegrationService()
        var preferences = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        preferences.macOSIntegration.inhibitSleepWhileActive = true
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [queued]),
            torrentEngine: engine,
            platformIntegrationService: platformIntegrationService,
            preferences: preferences
        )
        let initialSummary = viewModel.summary

        await viewModel.applyMacOSPlatformIntegration()
        #expect(await platformIntegrationService.isSleepInhibited)

        try await viewModel.refreshActiveTorrentStatuses()
        #expect(viewModel.summary == initialSummary)
        #expect(viewModel.macOSPlatformIntegrationInput.sleepInhibitionTransfers?.map(\.state) == [.stoppedDownloading])

        await viewModel.applyMacOSPlatformIntegration()
        #expect(await platformIntegrationService.isSleepInhibited == false)
    }

    @Test func torrentCompletionSendsOnePlatformNotification() async throws {
        let initial = makeSnapshot(
            id: "finishes-on-refresh",
            name: "Finishes On Refresh",
            progress: 0.75,
            state: .downloading
        )
        let completed = makeSnapshot(
            id: "finishes-on-refresh",
            name: "Finishes On Refresh",
            progress: 1,
            state: .uploading
        )
        let engine = RecordingMainWindowTorrentEngine(initialSnapshots: [initial])
        await engine.setRefreshedSnapshots([completed])
        let platformIntegrationService = RecordingMacOSPlatformIntegrationService()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [initial]),
            torrentEngine: engine,
            platformIntegrationService: platformIntegrationService
        )

        try await viewModel.refreshActiveTorrentStatuses()
        try await waitForPlatformNotifications(platformIntegrationService, count: 1)
        try await viewModel.refreshActiveTorrentStatuses()

        let notifications = await platformIntegrationService.deliveredNotifications()
        #expect(notifications == [MacOSPlatformNotification(title: "Torrent Finished", body: "Finishes On Refresh")])
    }

    @Test func statusFilterNarrowsVisibleTorrents() {
        let service = InMemoryTorrentListService(snapshots: TorrentSnapshot.previewTorrents)
        let viewModel = MainWindowViewModel(torrentListService: service)

        viewModel.selectedFilterID = .seeding

        #expect(viewModel.filteredTorrents.map(\.state) == [.uploading])
    }

    @Test func statusFiltersFollowQBittorrentStateSemantics() {
        let stoppedDownloading = makeSnapshot(
            id: "stopped-download",
            name: "Stopped Download",
            progress: 0.25,
            state: .stoppedDownloading
        )
        let activeDownloading = makeSnapshot(
            id: "active-download",
            name: "Active Download",
            progress: 1,
            state: .downloading
        )
        let stoppedCompleted = makeSnapshot(
            id: "stopped-complete",
            name: "Stopped Complete",
            progress: 0.75,
            state: .stoppedUploading
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [
                stoppedDownloading,
                activeDownloading,
                stoppedCompleted
            ])
        )

        let counts = Dictionary(uniqueKeysWithValues: viewModel.sidebarFilters.map { ($0.kind, $0.count) })
        #expect(counts[.downloading] == 2)
        #expect(counts[.completed] == 1)
        #expect(counts[.stopped] == 2)

        viewModel.selectedFilterID = .downloading
        #expect(Set(viewModel.filteredTorrents.map(\.id)) == Set([activeDownloading.id, stoppedDownloading.id]))

        viewModel.selectedFilterID = .completed
        #expect(viewModel.filteredTorrents.map(\.id) == [stoppedCompleted.id])
    }

    @Test func searchMatchesNameCategoryAndTags() {
        let service = InMemoryTorrentListService(snapshots: TorrentSnapshot.previewTorrents)
        let viewModel = MainWindowViewModel(torrentListService: service)

        viewModel.searchText = "arch"
        #expect(viewModel.filteredTorrents.map(\.name) == ["Arch Linux Current"])

        viewModel.searchText = "Linux"
        #expect(viewModel.filteredTorrents.count == 2)

        viewModel.searchText = "test"
        #expect(viewModel.filteredTorrents.map(\.name) == ["Ubuntu 24.04 Desktop"])
    }

    @Test func categoryAndTagSidebarFiltersExposeCountsAndFiltering() {
        let linux = makeSnapshot(id: "linux", name: "Linux", category: "ISO", tags: ["linux", "installer"])
        let docs = makeSnapshot(id: "docs", name: "Docs", category: "Manuals", tags: ["docs"])
        let uncategorized = makeSnapshot(id: "blank", name: "Blank")
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [
                linux,
                docs,
                uncategorized
            ])
        )

        let counts = Dictionary(uniqueKeysWithValues: viewModel.sidebarFilters.map { ($0.kind, $0.count) })
        #expect(counts[.category("ISO")] == 1)
        #expect(counts[.category("Manuals")] == 1)
        #expect(counts[.uncategorized] == 1)
        #expect(counts[.tag("linux")] == 1)
        #expect(counts[.tag("docs")] == 1)
        #expect(counts[.untagged] == 1)

        viewModel.selectedFilterID = .category("ISO")
        #expect(viewModel.filteredTorrents.map(\.id) == [linux.id])

        viewModel.selectedFilterID = .tag("docs")
        #expect(viewModel.filteredTorrents.map(\.id) == [docs.id])
    }

    @Test func labelEditsApplyToMultiSelectionAndPersistence() async throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let first = makeSnapshot(id: "first", name: "First", savePath: "/Downloads")
        let second = makeSnapshot(id: "second", name: "Second", savePath: "/Downloads")
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first, second]),
            downloadRecordStore: store
        )

        viewModel.selectedTorrentIDs = [first.id, second.id]
        viewModel.applyLabelsToSelectedTorrents(category: "Linux", tags: ["iso", "test"])

        #expect(Set(viewModel.torrents.map(\.category)) == ["Linux"])
        #expect(viewModel.torrents.map(\.tags) == [["iso", "test"], ["iso", "test"]])

        let restored = try store.fetchSnapshots()
        #expect(restored.map(\.category) == ["Linux", "Linux"])
        #expect(restored.map(\.tags) == [["iso", "test"], ["iso", "test"]])
    }

    @Test func copyAndOpenTransferCommandsUseVisibleSelectionOnly() throws {
        let platform = RecordingTorrentWorkflowPlatformService()
        let visible = makeSnapshot(
            id: "btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
            name: "Visible Torrent",
            savePath: "/Downloads/Visible"
        )
        let hidden = makeSnapshot(
            id: "btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            name: "Hidden Torrent",
            savePath: "/Downloads/Hidden"
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [visible, hidden]),
            platformService: platform
        )
        viewModel.selectedTorrentIDs = [visible.id, hidden.id]
        viewModel.searchText = "Visible"

        let copiedNames = viewModel.copySelectedTorrents(.name)
        let copiedMagnet = viewModel.copySelectedTorrents(.magnetURI)
        let openedURLs = viewModel.openSelectedTorrentDestinations()

        let magnet = try #require(copiedMagnet)
        #expect(copiedNames == "Visible Torrent")
        #expect(magnet.contains("xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))
        #expect(magnet.contains("dn=Visible%20Torrent"))
        #expect(openedURLs.map(\.path) == ["/Downloads/Visible"])
        #expect(platform.copiedStrings == ["Visible Torrent", magnet])
        #expect(platform.openedURLs.map(\.path) == ["/Downloads/Visible"])
    }

    @Test func renameSetLocationRecheckReannounceAndQueueFallbacksPersistSnapshots() async throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let first = makeSnapshot(id: "first", name: "First", savePath: "/Downloads/First")
        let second = makeSnapshot(id: "second", name: "Second", savePath: "/Downloads/Second")
        let third = makeSnapshot(id: "third", name: "Third", progress: 1, state: .uploading, savePath: "/Downloads/Third")
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first, second, third]),
            downloadRecordStore: store
        )

        viewModel.selectedTorrentID = second.id
        viewModel.presentRenameSelectedTorrent()
        #expect(viewModel.pendingTorrentName == "Second")

        await viewModel.renameSelectedTorrent(to: "Second Renamed")
        #expect(viewModel.torrents.first { $0.id == second.id }?.name == "Second Renamed")
        #expect(viewModel.isRenameSheetPresented == false)

        viewModel.selectedTorrentIDs = [first.id, third.id]
        await viewModel.setLocationOfSelectedTorrents(to: "/Moved")
        #expect(viewModel.torrents.first { $0.id == first.id }?.savePath == "/Moved")
        #expect(viewModel.torrents.first { $0.id == third.id }?.savePath == "/Moved")

        await viewModel.recheckSelectedTorrents()
        #expect(viewModel.torrents.first { $0.id == first.id }?.state == .checkingDownloading)
        #expect(viewModel.torrents.first { $0.id == third.id }?.state == .checkingUploading)

        await viewModel.reannounceSelectedTorrents()
        #expect(viewModel.transferActionStatusMessage == "Reannounce requested for 2 torrents.")

        await viewModel.moveSelectedTorrentsInQueue(.top)
        #expect(viewModel.torrents.map(\.id) == [first.id, third.id, second.id])
        #expect(viewModel.torrents.map(\.queue.position) == [1, 2, 3])

        let restored = try store.fetchSnapshots()
        #expect(restored.first { $0.id == second.id }?.name == "Second Renamed")
        #expect(restored.first { $0.id == first.id }?.savePath == "/Moved")
        #expect(restored.first { $0.id == third.id }?.state == .checkingUploading)
        #expect(restored.first { $0.id == first.id }?.queue.position == 1)
    }

    @Test func transferWorkflowCommandsUseEngineForLiveVisibleSelection() async throws {
        let first = makeSnapshot(id: "first", name: "First Live", savePath: "/Downloads/First")
        let second = makeSnapshot(id: "second", name: "Second Live", savePath: "/Downloads/Second")
        let third = makeSnapshot(id: "third", name: "Third Live", savePath: "/Downloads/Third")
        let engine = RecordingMainWindowTorrentEngine(
            initialSnapshots: [first, second, third],
            refreshedSnapshots: [first, second, third]
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first, second, third]),
            torrentEngine: engine
        )

        try await viewModel.refreshActiveTorrentStatuses()
        viewModel.selectedTorrentID = first.id
        await viewModel.renameSelectedTorrent(to: "First Live Renamed")

        viewModel.selectedTorrentIDs = [first.id, second.id]
        await viewModel.setLocationOfSelectedTorrents(to: "/LiveMoved")
        await viewModel.forceStartSelectedTorrents()
        await viewModel.recheckSelectedTorrents()
        await viewModel.reannounceSelectedTorrents()
        await viewModel.moveSelectedTorrentsInQueue(.bottom)
        await viewModel.setLimitsForSelectedTorrents(download: 1_024, upload: 2_048)
        await viewModel.setShareRulesForSelectedTorrents(ratioLimit: 3, seedingTimeLimit: 7_200, stopCondition: .remove)

        #expect(viewModel.torrents.first { $0.id == first.id }?.name == "First Live Renamed")
        #expect(viewModel.torrents.first { $0.id == second.id }?.savePath == "/LiveMoved")
        #expect(viewModel.torrents.first { $0.id == first.id }?.state == .checkingDownloading)
        #expect(viewModel.torrents.map(\.id) == [third.id, first.id, second.id])
        #expect(viewModel.torrents.first { $0.id == first.id }?.queue.isForcedStart == true)
        #expect(viewModel.torrents.first { $0.id == first.id }?.limits.downloadLimitBytesPerSecond == 1_024)
        #expect(viewModel.torrents.first { $0.id == second.id }?.shareRules.stopCondition == .remove)

        let commands = await engine.recordedWorkflowCommands()
        #expect(commands == [
            .rename(first.id, "First Live Renamed"),
            .setLocation(first.id, "/LiveMoved"),
            .setLocation(second.id, "/LiveMoved"),
            .forceStart(first.id),
            .forceStart(second.id),
            .recheck(first.id),
            .recheck(second.id),
            .reannounce(first.id),
            .reannounce(second.id),
            .moveQueue(first.id, .bottom),
            .moveQueue(second.id, .bottom),
            .setLimits(first.id, TorrentLimitsSnapshot(downloadLimitBytesPerSecond: 1_024, uploadLimitBytesPerSecond: 2_048)),
            .setLimits(second.id, TorrentLimitsSnapshot(downloadLimitBytesPerSecond: 1_024, uploadLimitBytesPerSecond: 2_048)),
            .setShareRules(first.id, TorrentShareRuleSnapshot(ratioLimit: 3, seedingTimeLimit: 7_200, stopCondition: .remove)),
            .setShareRules(second.id, TorrentShareRuleSnapshot(ratioLimit: 3, seedingTimeLimit: 7_200, stopCondition: .remove))
        ])
    }

    @Test func watchedFolderScanImportsTorrentFilesThroughEngineAndPersistence() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let torrentFile = watchedFolder.appending(path: "release.torrent")
        try Data("torrent".utf8).write(to: torrentFile)

        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let engine = RecordingMainWindowTorrentEngine()
        var preferences = AppPreferences.defaults(downloadsDirectory: saveDirectory)
        preferences.downloads.watchedFolders = [
            WatchedFolderRule(
                folderURL: watchedFolder,
                saveDirectory: saveDirectory,
                category: "Auto",
                tags: ["watch"],
                startImmediately: false
            )
        ]
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            downloadRecordStore: store,
            preferences: preferences
        )

        await viewModel.scanAndImportWatchedFolders()

        let requests = await engine.recordedTorrentFileRequests()
        let request = try #require(requests.first)
        let torrent = try #require(viewModel.torrents.first)
        let persisted = try #require(try store.fetchSnapshots().first)

        #expect(requests.count == 1)
        #expect(request.fileURL == torrentFile)
        #expect(request.saveDirectory == saveDirectory)
        #expect(request.category == "Auto")
        #expect(request.tags == ["watch"])
        #expect(request.startImmediately == false)
        #expect(torrent.name == "release")
        #expect(torrent.category == "Auto")
        #expect(torrent.tags == ["watch"])
        #expect(torrent.savePath == saveDirectory.path)
        #expect(persisted.id == torrent.id)
        #expect(viewModel.selectedTorrentID == torrent.id)
        #expect(viewModel.transferActionStatusMessage == "Imported 1 torrent from watched folders.")

        await viewModel.scanAndImportWatchedFolders()

        #expect(await engine.recordedTorrentFileRequests().count == 1)
        #expect(viewModel.torrents.count == 1)
    }

    @Test func startAndPauseUseVisibleMultiSelectionOnly() async throws {
        let hidden = makeSnapshot(id: "hidden", name: "Hidden Stopped", state: .stoppedDownloading)
        let stopped = makeSnapshot(id: "visible-stopped", name: "Visible Stopped", state: .stoppedDownloading)
        let running = makeSnapshot(id: "visible-running", name: "Visible Running", state: .downloading)
        let engine = RecordingMainWindowTorrentEngine(
            initialSnapshots: [hidden, stopped, running],
            refreshedSnapshots: [hidden, stopped, running]
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [hidden, stopped, running]),
            torrentEngine: engine
        )
        try await viewModel.refreshActiveTorrentStatuses()
        viewModel.selectedTorrentIDs = [hidden.id, stopped.id, running.id]
        viewModel.searchText = "Visible"

        await viewModel.startSelectedTorrent()
        await viewModel.pauseSelectedTorrent()

        #expect(await engine.recordedStartRequests() == [stopped.id])
        #expect(await engine.recordedStopRequests() == [running.id, stopped.id])
    }

    @Test func startAndPauseFailuresUseTransferActionErrorState() async throws {
        let stopped = makeSnapshot(id: "stopped", name: "Stopped", state: .stoppedDownloading)
        let running = makeSnapshot(id: "running", name: "Running", state: .downloading)
        let engine = RecordingMainWindowTorrentEngine(
            initialSnapshots: [stopped, running],
            refreshedSnapshots: [stopped, running],
            failingStartIDs: [stopped.id],
            failingStopIDs: [running.id]
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [stopped, running]),
            torrentEngine: engine
        )
        try await viewModel.refreshActiveTorrentStatuses()

        viewModel.selectedTorrentID = stopped.id
        await viewModel.startSelectedTorrent()

        #expect(viewModel.addLinkErrorMessage == nil)
        #expect(viewModel.transferActionStatusMessage == nil)
        #expect(viewModel.transferActionErrorMessage == String(describing: TorrentEngineError.rejected(.missingTorrent(stopped.id))))

        viewModel.selectedTorrentID = running.id
        await viewModel.pauseSelectedTorrent()

        #expect(viewModel.addLinkErrorMessage == nil)
        #expect(viewModel.transferActionStatusMessage == nil)
        #expect(viewModel.transferActionErrorMessage == String(describing: TorrentEngineError.rejected(.missingTorrent(running.id))))
    }

    @Test func removeUsesVisibleMultiSelectionAndKeepsNextSelection() async throws {
        let first = makeSnapshot(id: "first", name: "First", state: .downloading)
        let second = makeSnapshot(id: "second", name: "Second", state: .downloading)
        let third = makeSnapshot(id: "third", name: "Third", state: .downloading)
        let engine = RecordingMainWindowTorrentEngine(
            initialSnapshots: [first, second, third],
            refreshedSnapshots: [first, second, third]
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first, second, third]),
            torrentEngine: engine
        )
        try await viewModel.refreshActiveTorrentStatuses()
        viewModel.selectedTorrentIDs = [first.id, second.id]

        await viewModel.removeSelectedTorrent(deletingFiles: false)

        #expect(viewModel.torrents.map(\.id) == [third.id])
        #expect(viewModel.selectedTorrentID == third.id)
        #expect(await engine.recordedRemovalRequests() == [
            RemovalRequest(id: first.id, deletingFiles: false),
            RemovalRequest(id: second.id, deletingFiles: false)
        ])
    }

    @Test func multiQueueMoveKeepsViewModelAndReorderingEngineOrderAligned() async throws {
        let first = makeSnapshot(id: "first", name: "First")
        let second = makeSnapshot(id: "second", name: "Second")
        let third = makeSnapshot(id: "third", name: "Third")
        let engine = FakeTorrentEngine(initialSnapshots: [first, second, third])
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first, second, third]),
            torrentEngine: engine
        )
        try await viewModel.refreshActiveTorrentStatuses()
        viewModel.selectedTorrentIDs = [second.id, third.id]

        await viewModel.moveSelectedTorrentsInQueue(.top)

        let expectedIDs = [second.id, third.id, first.id]
        #expect(viewModel.torrents.map(\.id) == expectedIDs)
        #expect(await engine.snapshots().map(\.id) == expectedIDs)
    }

    @Test func limitAndShareRuleFallbacksApplyToVisibleSelection() async {
        let first = makeSnapshot(id: "first", name: "First")
        let second = makeSnapshot(id: "second", name: "Second")
        let hidden = makeSnapshot(id: "hidden", name: "Hidden")
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first, second, hidden])
        )
        viewModel.selectedTorrentIDs = [first.id, second.id, hidden.id]
        viewModel.searchText = "First"

        await viewModel.setLimitsForSelectedTorrents(download: 1_024, upload: 2_048)
        await viewModel.setShareRulesForSelectedTorrents(ratioLimit: 2.5, seedingTimeLimit: 3_600, stopCondition: .pause)

        #expect(viewModel.torrents.first { $0.id == first.id }?.limits.downloadLimitBytesPerSecond == 1_024)
        #expect(viewModel.torrents.first { $0.id == first.id }?.limits.uploadLimitBytesPerSecond == 2_048)
        #expect(viewModel.torrents.first { $0.id == first.id }?.shareRules.ratioLimit == 2.5)
        #expect(viewModel.torrents.first { $0.id == first.id }?.shareRules.seedingTimeLimit == 3_600)
        #expect(viewModel.torrents.first { $0.id == first.id }?.shareRules.stopCondition == .pause)
        #expect(viewModel.torrents.first { $0.id == second.id }?.limits == .unlimited)
        #expect(viewModel.torrents.first { $0.id == hidden.id }?.shareRules == .defaults)
    }

    @Test func engineBackedLimitAndShareRuleClearsDoNotRestoreOldValues() async throws {
        var first = makeSnapshot(id: "first", name: "First")
        first.limits = TorrentLimitsSnapshot(downloadLimitBytesPerSecond: 1_024, uploadLimitBytesPerSecond: 2_048)
        first.shareRules = TorrentShareRuleSnapshot(ratioLimit: 2, seedingTimeLimit: 3_600, stopCondition: .pause)
        let engine = RecordingMainWindowTorrentEngine(
            initialSnapshots: [first],
            refreshedSnapshots: [first]
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first]),
            torrentEngine: engine
        )
        try await viewModel.refreshActiveTorrentStatuses()
        viewModel.selectedTorrentID = first.id

        await viewModel.setLimitsForSelectedTorrents(download: nil, upload: nil)
        await viewModel.setShareRulesForSelectedTorrents(ratioLimit: nil, seedingTimeLimit: nil, stopCondition: .none)

        let updated = try #require(viewModel.torrents.first)
        #expect(updated.limits == .unlimited)
        #expect(updated.shareRules == .defaults)
    }

    @Test func forceStartFallbackAppliesToVisibleSelection() async {
        let first = makeSnapshot(id: "first", name: "First", state: .stoppedDownloading)
        let second = makeSnapshot(id: "second", name: "Second", state: .stoppedDownloading)
        let hidden = makeSnapshot(id: "hidden", name: "Hidden", state: .stoppedDownloading)
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first, second, hidden])
        )
        viewModel.selectedTorrentIDs = [first.id, second.id, hidden.id]
        viewModel.searchText = "First"

        await viewModel.forceStartSelectedTorrents()

        #expect(viewModel.torrents.first { $0.id == first.id }?.state == .forcedDownloading)
        #expect(viewModel.torrents.first { $0.id == first.id }?.queue.isForcedStart == true)
        #expect(viewModel.torrents.first { $0.id == second.id }?.state == .stoppedDownloading)
        #expect(viewModel.torrents.first { $0.id == hidden.id }?.queue.isForcedStart == false)
        #expect(viewModel.transferActionStatusMessage == "Forced start requested.")
    }

    @Test func forceStartFallbackUsesCompletionStateWhenRawProgressIsMalformed() async {
        let completed = TorrentSnapshot(
            id: TorrentID(rawValue: "btih:completed-nan"),
            name: "Completed",
            progress: .nan,
            state: .stoppedUploading,
            sizeBytes: 4_096,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            category: "",
            tags: [],
            trackers: []
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [completed])
        )
        viewModel.selectedTorrentID = completed.id

        await viewModel.forceStartSelectedTorrents()
        await viewModel.recheckSelectedTorrents()

        #expect(viewModel.torrents.first?.state == .checkingUploading)
        #expect(viewModel.torrents.first?.queue.isForcedStart == true)
    }

    @Test func speedLimitSheetSeedsFromSelectionAndAppliesKiBValues() async {
        var first = makeSnapshot(id: "first", name: "First")
        first.limits = TorrentLimitsSnapshot(
            downloadLimitBytesPerSecond: 4_096,
            uploadLimitBytesPerSecond: nil
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first])
        )
        viewModel.selectedTorrentID = first.id

        viewModel.presentSpeedLimitsForSelectedTorrents()

        #expect(viewModel.isSpeedLimitsSheetPresented)
        #expect(viewModel.pendingDownloadLimitKiB == "4")
        #expect(viewModel.pendingUploadLimitKiB == "")

        viewModel.pendingDownloadLimitKiB = "8"
        viewModel.pendingUploadLimitKiB = "0"
        await viewModel.applyPendingSpeedLimits()

        let updated = viewModel.torrents.first { $0.id == first.id }
        #expect(viewModel.isSpeedLimitsSheetPresented == false)
        #expect(updated?.limits.downloadLimitBytesPerSecond == 8_192)
        #expect(updated?.limits.uploadLimitBytesPerSecond == nil)
    }

    @Test func shareLimitSheetSeedsFromSelectionAndAppliesRules() async {
        var first = makeSnapshot(id: "first", name: "First")
        first.shareRules = TorrentShareRuleSnapshot(
            ratioLimit: 2,
            seedingTimeLimit: 3_600,
            stopCondition: .pause
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first])
        )
        viewModel.selectedTorrentID = first.id

        viewModel.presentShareRulesForSelectedTorrents()

        #expect(viewModel.isShareLimitsSheetPresented)
        #expect(viewModel.pendingShareRatioLimit == "2.00")
        #expect(viewModel.pendingSeedingTimeLimitMinutes == "60")
        #expect(viewModel.pendingStopCondition == .pause)

        viewModel.pendingShareRatioLimit = "3.5"
        viewModel.pendingSeedingTimeLimitMinutes = "120"
        viewModel.pendingStopCondition = .remove
        await viewModel.applyPendingShareRules()

        let updated = viewModel.torrents.first { $0.id == first.id }
        #expect(viewModel.isShareLimitsSheetPresented == false)
        #expect(updated?.shareRules.ratioLimit == 3.5)
        #expect(updated?.shareRules.seedingTimeLimit == 7_200)
        #expect(updated?.shareRules.stopCondition == .remove)
    }

    @Test func shareLimitSheetHandlesNonFinitePersistedSeedingTime() async {
        var first = makeSnapshot(id: "first", name: "First")
        first.shareRules = TorrentShareRuleSnapshot(
            ratioLimit: nil,
            seedingTimeLimit: .infinity,
            stopCondition: .pause
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first])
        )
        viewModel.selectedTorrentID = first.id

        viewModel.presentShareRulesForSelectedTorrents()

        #expect(viewModel.pendingSeedingTimeLimitMinutes == "")
        #expect(viewModel.pendingStopCondition == .pause)
    }

    @Test func invalidTransferRuleSheetInputKeepsSheetOpenAndDoesNotMutate() async {
        let first = makeSnapshot(id: "first", name: "First")
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first])
        )
        viewModel.selectedTorrentID = first.id

        viewModel.presentSpeedLimitsForSelectedTorrents()
        viewModel.pendingDownloadLimitKiB = "fast"
        await viewModel.applyPendingSpeedLimits()

        #expect(viewModel.isSpeedLimitsSheetPresented)
        #expect(viewModel.transferActionErrorMessage == "Download limit must be zero, blank, or a positive number.")
        #expect(viewModel.torrents.first { $0.id == first.id }?.limits == .unlimited)
    }

    @Test func oversizedAndNonFiniteTransferRuleInputIsRejectedWithoutMutation() async {
        let first = makeSnapshot(id: "first", name: "First")
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first])
        )
        viewModel.selectedTorrentID = first.id

        viewModel.presentSpeedLimitsForSelectedTorrents()
        viewModel.pendingDownloadLimitKiB = "\(Int64.max)"
        await viewModel.applyPendingSpeedLimits()

        #expect(viewModel.isSpeedLimitsSheetPresented)
        #expect(viewModel.transferActionErrorMessage == "Download limit must be zero, blank, or a positive number.")
        #expect(viewModel.torrents.first { $0.id == first.id }?.limits == .unlimited)

        viewModel.pendingDownloadLimitKiB = "2097152"
        await viewModel.applyPendingSpeedLimits()

        #expect(viewModel.isSpeedLimitsSheetPresented)
        #expect(viewModel.transferActionErrorMessage == "Download limit must be zero, blank, or a positive number.")
        #expect(viewModel.torrents.first { $0.id == first.id }?.limits == .unlimited)

        viewModel.isSpeedLimitsSheetPresented = false
        viewModel.presentShareRulesForSelectedTorrents()
        viewModel.pendingShareRatioLimit = "1e309"
        await viewModel.applyPendingShareRules()

        #expect(viewModel.isShareLimitsSheetPresented)
        #expect(viewModel.transferActionErrorMessage == "Share ratio limit must be zero, blank, or a positive number.")
        #expect(viewModel.torrents.first { $0.id == first.id }?.shareRules == .defaults)

        viewModel.pendingShareRatioLimit = ""
        viewModel.pendingSeedingTimeLimitMinutes = "\(Int.max)"
        await viewModel.applyPendingShareRules()

        #expect(viewModel.isShareLimitsSheetPresented)
        #expect(viewModel.transferActionErrorMessage == "Seeding time limit must be zero, blank, or a positive number.")
        #expect(viewModel.torrents.first { $0.id == first.id }?.shareRules == .defaults)
    }

    @Test func defaultSortUsesLocalizedTorrentNameOrder() {
        let service = InMemoryTorrentListService(snapshots: [
            makeSnapshot(id: "torrent-10", name: "torrent 10"),
            makeSnapshot(id: "torrent-2", name: "Torrent 2"),
            makeSnapshot(id: "alpha", name: "alpha")
        ])
        let viewModel = MainWindowViewModel(torrentListService: service)

        #expect(viewModel.filteredTorrents.map(\.name) == ["alpha", "Torrent 2", "torrent 10"])
    }

    @Test func numericSortComposesWithSearchAndStatusFilterWithoutLosingSelection() {
        let smaller = makeSnapshot(id: "smaller", name: "Linux Small", state: .downloading, sizeBytes: 500)
        let larger = makeSnapshot(id: "larger", name: "Linux Large", state: .downloading, sizeBytes: 2_000)
        let hiddenBySearch = makeSnapshot(id: "hidden", name: "BSD Large", state: .downloading, sizeBytes: 4_000)
        let hiddenByStatus = makeSnapshot(id: "uploading", name: "Linux Uploading", state: .uploading, sizeBytes: 6_000)
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [
                smaller,
                larger,
                hiddenBySearch,
                hiddenByStatus
            ])
        )

        viewModel.selectedTorrentID = smaller.id
        viewModel.searchText = "Linux"
        viewModel.selectedFilterID = .downloading
        viewModel.sortOrder = [KeyPathComparator(\TorrentSnapshot.sizeBytes, order: .reverse)]

        #expect(viewModel.filteredTorrents.map(\.id) == [larger.id, smaller.id])
        #expect(viewModel.selectedTorrentID == smaller.id)
    }

    @Test func etaSortPlacesUnknownEtaAfterFiniteEta() {
        let unknown = makeSnapshot(id: "unknown", name: "Unknown ETA", eta: nil)
        let longer = makeSnapshot(id: "longer", name: "Long ETA", eta: 120)
        let shorter = makeSnapshot(id: "shorter", name: "Short ETA", eta: 30)
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [
                unknown,
                longer,
                shorter
            ])
        )

        viewModel.sortOrder = [KeyPathComparator(\TorrentSnapshot.etaSortValue, order: .forward)]

        #expect(viewModel.filteredTorrents.map(\.id) == [shorter.id, longer.id, unknown.id])
    }

    @Test func sidebarIncludesSpecificStalledFiltersAndErrorCountParity() {
        let stalledUploading = makeSnapshot(id: "stalled-uploading", name: "Stalled Up", state: .stalledUploading)
        let stalledDownloading = makeSnapshot(id: "stalled-downloading", name: "Stalled Down", state: .stalledDownloading)
        let missingFiles = makeSnapshot(id: "missing", name: "Missing", state: .missingFiles)
        let error = makeSnapshot(id: "error", name: "Error", state: .error)
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [
                stalledUploading,
                stalledDownloading,
                missingFiles,
                error
            ])
        )

        let counts = Dictionary(uniqueKeysWithValues: viewModel.sidebarFilters.map { ($0.kind, $0.count) })
        #expect(counts[.stalledUploading] == 1)
        #expect(counts[.stalledDownloading] == 1)
        #expect(counts[.errored] == 2)

        viewModel.selectedFilterID = .stalledUploading
        #expect(viewModel.filteredTorrents.map(\.id) == [stalledUploading.id])

        viewModel.selectedFilterID = .stalledDownloading
        #expect(viewModel.filteredTorrents.map(\.id) == [stalledDownloading.id])
    }

    @Test func selectedTorrentDetailsExposeGeneralRowsTrackersAndSavePath() throws {
        let snapshot = TorrentSnapshot.previewTorrents[0]
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [snapshot])
        )
        viewModel.selectedTorrentID = snapshot.id

        let details = try #require(viewModel.selectedTorrentDetails)
        let rows = Dictionary(uniqueKeysWithValues: details.generalRows.map { ($0.label, $0.value) })

        #expect(details.title == snapshot.name)
        #expect(details.progress == snapshot.progress)
        #expect(rows["Status"] == snapshot.state.displayName)
        #expect(rows["Progress"] == TransferFormatters.progress(snapshot.progress))
        #expect(rows["Save Path"] == snapshot.savePath)
        #expect(rows["Queue Position"] == "1")
        #expect(rows["Upload Limit"] == TransferFormatters.rate(1_000_000))
        #expect(rows["Share Ratio Limit"] == TransferFormatters.ratio(2))
        #expect(details.trackers.map(\.url) == snapshot.trackers.map(\.url))
        #expect(details.files.map(\.path) == snapshot.files.map(\.path))
        #expect(details.peers.map(\.address) == snapshot.peers.map(\.address))
        #expect(details.webSeeds.map(\.url) == snapshot.webSeeds.map(\.url))
        #expect(details.pieceAvailability?.availablePieces == "812 / 1024")
    }

    @Test func selectedTorrentDetailsExposeSessionSpeedSamples() throws {
        let snapshot = makeSnapshot(
            id: "speed-details",
            name: "Speed Details",
            downloadRateBytesPerSecond: 4_096,
            uploadRateBytesPerSecond: 512
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [snapshot])
        )
        viewModel.selectedTorrentID = snapshot.id

        let details = try #require(viewModel.selectedTorrentDetails)
        #expect(details.speedSamples.map(\.downloadRateBytesPerSecond) == [4_096])
        #expect(details.speedSamples.map(\.uploadRateBytesPerSecond) == [512])
    }

    @Test func selectedTorrentDetailsExposeSessionWideSpeedSamples() throws {
        let first = makeSnapshot(
            id: "speed-session-a",
            name: "Session Speed A",
            downloadRateBytesPerSecond: 1_024,
            uploadRateBytesPerSecond: 256
        )
        let second = makeSnapshot(
            id: "speed-session-b",
            name: "Session Speed B",
            downloadRateBytesPerSecond: 2_048,
            uploadRateBytesPerSecond: 512
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first, second])
        )
        viewModel.selectedTorrentID = first.id

        let details = try #require(viewModel.selectedTorrentDetails)
        #expect(details.speedSamples.map(\.downloadRateBytesPerSecond) == [3_072])
        #expect(details.speedSamples.map(\.uploadRateBytesPerSecond) == [768])
    }

    @Test func selectedTorrentDetailsHideWhenSelectionIsFilteredOut() {
        let snapshots = TorrentSnapshot.previewTorrents
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: snapshots)
        )
        viewModel.selectedTorrentID = snapshots[1].id
        viewModel.searchText = "Ubuntu"

        #expect(viewModel.selectedTorrentDetails == nil)
    }

    @Test func runningAndActiveFiltersUseStoppedStateAndTransferRatesSeparately() {
        let active = makeSnapshot(id: "active", name: "Active", state: .downloading, downloadRateBytesPerSecond: 10)
        let stalled = makeSnapshot(id: "stalled", name: "Stalled", state: .stalledDownloading)
        let checking = makeSnapshot(id: "checking", name: "Checking", state: .checkingDownloading)
        let stopped = makeSnapshot(id: "stopped", name: "Stopped", state: .stoppedDownloading)
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [
                active,
                stalled,
                checking,
                stopped
            ])
        )

        let counts = Dictionary(uniqueKeysWithValues: viewModel.sidebarFilters.map { ($0.kind, $0.count) })
        #expect(counts[.running] == 3)
        #expect(counts[.active] == 1)
        #expect(counts[.inactive] == 3)
        #expect(viewModel.summary.activeCount == 1)

        viewModel.selectedFilterID = .running
        #expect(Set(viewModel.filteredTorrents.map(\.id)) == Set([active.id, stalled.id, checking.id]))

        viewModel.selectedFilterID = .active
        #expect(viewModel.filteredTorrents.map(\.id) == [active.id])
    }

    @Test func liveStatusRefreshAppliesEngineSnapshots() async throws {
        let snapshot = makeSnapshot(
            id: "btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            name: "Zero Rate Download",
            progress: 0.5,
            state: .stalledDownloading
        )
        let engine = RecordingMainWindowTorrentEngine(refreshedSnapshots: [snapshot])
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine
        )

        try await viewModel.refreshActiveTorrentStatuses()

        let torrent = try #require(viewModel.torrents.first)
        #expect(torrent.state == .stalledDownloading)
        #expect(viewModel.sidebarFilters.first { $0.kind == .stalledDownloading }?.count == 1)

        viewModel.selectedTorrentID = torrent.id
        #expect(viewModel.canPauseSelectedTorrent)
    }

    @Test func liveStatusRefreshPersistsMergedSnapshotMetadata() async throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        var persisted = makeSnapshot(
            id: "btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbc",
            name: "Persisted",
            savePath: "/Downloads/Preserved",
            category: "Linux",
            tags: ["iso", "nightly"]
        )
        persisted.files = [
            TorrentFileSnapshot(path: "images/install.iso", sizeBytes: 1_024, progress: 0.25, priority: .normal)
        ]
        try store.upsert(persisted, magnetURI: nil, savePath: "/Downloads/Preserved")

        let live = makeSnapshot(
            id: persisted.id.rawValue,
            name: "Live Name",
            progress: 0.5,
            state: .downloading,
            savePath: nil
        )
        let engine = RecordingMainWindowTorrentEngine(refreshedSnapshots: [live])
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [persisted]),
            torrentEngine: engine,
            downloadRecordStore: store
        )

        try await viewModel.refreshActiveTorrentStatuses()

        let restored = try #require(try store.fetchSnapshots().first)
        #expect(restored.name == "Live Name")
        #expect(restored.savePath == "/Downloads/Preserved")
        #expect(restored.category == "Linux")
        #expect(restored.tags == ["iso", "nightly"])
        #expect(restored.files.map(\.path) == ["images/install.iso"])
    }

    @Test func liveStatusRefreshClearsForcedQueueStateForStoppedSnapshots() async throws {
        var forced = makeSnapshot(
            id: "btih:abababababababababababababababababababab",
            name: "Forced Before Pause",
            state: .forcedDownloading
        )
        forced.queue = TorrentQueueSnapshot(position: nil, isForcedStart: true)
        var stopped = makeSnapshot(
            id: forced.id.rawValue,
            name: "Forced Before Pause",
            state: .stoppedDownloading
        )
        stopped.queue = .none
        let engine = RecordingMainWindowTorrentEngine(
            initialSnapshots: [forced],
            refreshedSnapshots: [stopped]
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [forced]),
            torrentEngine: engine
        )

        try await viewModel.refreshActiveTorrentStatuses()

        let torrent = try #require(viewModel.torrents.first)
        #expect(torrent.state == .stoppedDownloading)
        #expect(torrent.queue.isForcedStart == false)
    }

    @Test func liveStatusRefreshUpdatesSidebarCountsFromEngineSnapshots() async throws {
        let uploading = makeSnapshot(
            id: "btih:cccccccccccccccccccccccccccccccccccccccc",
            name: "Uploading Seed",
            progress: 1,
            state: .uploading,
            uploadRateBytesPerSecond: 512
        )
        let stalled = makeSnapshot(
            id: "btih:dddddddddddddddddddddddddddddddddddddddd",
            name: "Stalled Seed",
            progress: 1,
            state: .stalledUploading
        )
        let engine = RecordingMainWindowTorrentEngine(refreshedSnapshots: [uploading, stalled])
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine
        )

        try await viewModel.refreshActiveTorrentStatuses()

        let statesByID = Dictionary(uniqueKeysWithValues: viewModel.torrents.map { ($0.id.rawValue, $0.state) })
        #expect(statesByID[uploading.id.rawValue] == .uploading)
        #expect(statesByID[stalled.id.rawValue] == .stalledUploading)
        #expect(viewModel.sidebarFilters.first { $0.kind == .active }?.count == 1)
        #expect(viewModel.sidebarFilters.first { $0.kind == .stalledUploading }?.count == 1)
    }

    @Test func liveStatusRefreshAppendsAndTrimsSpeedSamples() async throws {
        let id = "speed-history"
        let engine = RecordingMainWindowTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine
        )
        let refreshCount = MainWindowViewModel.maximumSpeedSampleCount + 5

        for index in 0..<refreshCount {
            let snapshot = makeSnapshot(
                id: id,
                name: "Speed History",
                downloadRateBytesPerSecond: Int64(index),
                uploadRateBytesPerSecond: Int64(index * 2)
            )
            await engine.setRefreshedSnapshots([snapshot])
            try await viewModel.refreshActiveTorrentStatuses()
        }

        viewModel.selectedTorrentID = TorrentID(rawValue: id)
        let details = try #require(viewModel.selectedTorrentDetails)

        #expect(details.speedSamples.count == MainWindowViewModel.maximumSpeedSampleCount)
        #expect(details.speedSamples.first?.downloadRateBytesPerSecond == Int64(refreshCount - MainWindowViewModel.maximumSpeedSampleCount))
        #expect(details.speedSamples.last?.downloadRateBytesPerSecond == Int64(refreshCount - 1))
        #expect(details.speedSamples.last?.uploadRateBytesPerSecond == Int64((refreshCount - 1) * 2))
    }

    @Test func liveStatusRefreshRecordsOneAggregateSpeedSamplePerPoll() async throws {
        let first = makeSnapshot(
            id: "aggregate-a",
            name: "Aggregate A",
            downloadRateBytesPerSecond: 10,
            uploadRateBytesPerSecond: 1
        )
        let second = makeSnapshot(
            id: "aggregate-b",
            name: "Aggregate B",
            downloadRateBytesPerSecond: 20,
            uploadRateBytesPerSecond: 2
        )
        let updatedFirst = makeSnapshot(
            id: first.id.rawValue,
            name: "Aggregate A",
            downloadRateBytesPerSecond: 30,
            uploadRateBytesPerSecond: 3
        )
        let updatedSecond = makeSnapshot(
            id: second.id.rawValue,
            name: "Aggregate B",
            downloadRateBytesPerSecond: 40,
            uploadRateBytesPerSecond: 4
        )
        let engine = RecordingMainWindowTorrentEngine(refreshedSnapshots: [updatedFirst, updatedSecond])
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [first, second]),
            torrentEngine: engine
        )
        viewModel.selectedTorrentID = first.id

        let initialDetails = try #require(viewModel.selectedTorrentDetails)
        #expect(initialDetails.speedSamples.count == 1)
        #expect(initialDetails.speedSamples.last?.downloadRateBytesPerSecond == 30)
        #expect(initialDetails.speedSamples.last?.uploadRateBytesPerSecond == 3)

        try await viewModel.refreshActiveTorrentStatuses()

        let details = try #require(viewModel.selectedTorrentDetails)
        #expect(details.speedSamples.count == 2)
        #expect(details.speedSamples.last?.downloadRateBytesPerSecond == 70)
        #expect(details.speedSamples.last?.uploadRateBytesPerSecond == 7)
    }

    @Test func localWorkflowMutationsDoNotAdvanceSpeedHistory() async throws {
        let snapshot = makeSnapshot(
            id: "rename-speed",
            name: "Rename Speed",
            downloadRateBytesPerSecond: 512,
            uploadRateBytesPerSecond: 128
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [snapshot])
        )
        viewModel.selectedTorrentID = snapshot.id

        let initialDetails = try #require(viewModel.selectedTorrentDetails)
        #expect(initialDetails.speedSamples.count == 1)

        await viewModel.renameSelectedTorrent(to: "Renamed Speed")

        let details = try #require(viewModel.selectedTorrentDetails)
        #expect(details.title == "Renamed Speed")
        #expect(details.speedSamples.count == 1)
    }

    @Test func mergeWithLiveSnapshotPreservesRestoredSavePath() throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let persisted = makeSnapshot(
            id: "btih:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee",
            name: "Restored",
            savePath: "/Restored/Downloads"
        )
        let live = makeSnapshot(
            id: persisted.id.rawValue,
            name: "Live",
            savePath: nil
        )
        try store.upsert(persisted, magnetURI: nil, savePath: "/Restored/Downloads")

        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [live]),
            downloadRecordStore: store
        )
        viewModel.selectedTorrentID = live.id

        let details = try #require(viewModel.selectedTorrentDetails)
        let rows = Dictionary(uniqueKeysWithValues: details.generalRows.map { ($0.label, $0.value) })
        #expect(viewModel.torrents.map(\.name) == ["Live"])
        #expect(rows["Save Path"] == "/Restored/Downloads")
    }

    @Test func startupAndRefreshDoNotRestoreForcedQueueForStoppedServiceSnapshot() throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        var persisted = makeSnapshot(
            id: "btih:5757575757575757575757575757575757575757",
            name: "Persisted Forced",
            state: .forcedDownloading,
            savePath: "/Restored/Forced"
        )
        persisted.queue = TorrentQueueSnapshot(position: nil, isForcedStart: true)
        var stopped = makeSnapshot(
            id: persisted.id.rawValue,
            name: "Stopped From Service",
            state: .stoppedDownloading,
            savePath: nil
        )
        stopped.queue = .none
        try store.upsert(persisted, magnetURI: nil, savePath: "/Restored/Forced")
        let service = InMemoryTorrentListService(snapshots: [stopped])

        let viewModel = MainWindowViewModel(
            torrentListService: service,
            downloadRecordStore: store
        )
        #expect(viewModel.torrents.first?.state == .stoppedDownloading)
        #expect(viewModel.torrents.first?.queue.isForcedStart == false)
        #expect(viewModel.torrents.first?.savePath == "/Restored/Forced")

        viewModel.refresh()

        #expect(viewModel.torrents.first?.state == .stoppedDownloading)
        #expect(viewModel.torrents.first?.queue.isForcedStart == false)
        #expect(viewModel.torrents.first?.savePath == "/Restored/Forced")
    }

    @Test func restorePersistedTorrentSessionsReattachesStoppedRowsToEngine() async throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let magnetURI = "magnet:?xt=urn:btih:6868686868686868686868686868686868686868&dn=Restored"
        let persisted = makeSnapshot(
            id: "btih:6868686868686868686868686868686868686868",
            name: "Restored",
            progress: 0.45,
            state: .stoppedDownloading,
            sizeBytes: 1_000,
            savePath: "/Restored/Downloads"
        )
        let resumeData = Data("restored-resume".utf8)
        var persistedWithResumeData = persisted
        persistedWithResumeData.resumeData = resumeData
        try store.upsert(persistedWithResumeData, magnetURI: magnetURI, savePath: "/Restored/Downloads")
        let engine = RecordingMainWindowTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            downloadRecordStore: store
        )
        viewModel.selectedTorrentID = persisted.id
        #expect(viewModel.canStartSelectedTorrent == false)

        await viewModel.restorePersistedTorrentSessions()

        let request = try #require(await engine.recordedMagnetRequests().first)
        #expect(request.magnetURI == magnetURI)
        #expect(request.saveDirectory.path == "/Restored/Downloads")
        #expect(request.displayName == "Restored")
        #expect(request.startImmediately == false)
        #expect(request.resumeData == resumeData)
        #expect(viewModel.canStartSelectedTorrent)

        await viewModel.startSelectedTorrent()

        #expect(await engine.recordedStartRequests() == [persisted.id])
    }

    @Test func removeSelectedTorrentUpdatesListSummarySelectionAndEngine() async {
        let snapshots = TorrentSnapshot.previewTorrents
        let engine = RecordingMainWindowTorrentEngine(
            initialSnapshots: snapshots,
            refreshedSnapshots: snapshots
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: snapshots),
            torrentEngine: engine
        )
        viewModel.selectedTorrentID = snapshots[0].id
        try? await viewModel.refreshActiveTorrentStatuses()

        await viewModel.removeSelectedTorrent(deletingFiles: true)

        #expect(viewModel.torrents.map(\.id) == [snapshots[1].id])
        #expect(viewModel.summary.torrentCount == 1)
        #expect(viewModel.selectedTorrentID == snapshots[1].id)
        #expect(viewModel.isRemoveConfirmationPresented == false)

        let requests = await engine.recordedRemovalRequests()
        #expect(requests == [
            RemovalRequest(id: snapshots[0].id, deletingFiles: true)
        ])
    }

    @Test func removePersistedTorrentDeletesRecordWithoutEngineHandle() async throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let snapshots = TorrentSnapshot.previewTorrents
        try store.upsert(snapshots[0], magnetURI: nil, savePath: "/Downloads")
        try store.upsert(snapshots[1], magnetURI: nil, savePath: "/Downloads")

        let engine = RecordingMainWindowTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            downloadRecordStore: store
        )
        viewModel.selectedTorrentID = snapshots[0].id

        await viewModel.removeSelectedTorrent(deletingFiles: false)

        #expect(viewModel.torrents.map(\.id) == [snapshots[1].id])
        #expect(try store.fetchSnapshots().map(\.id) == [snapshots[1].id])
        #expect(viewModel.selectedTorrentID == snapshots[1].id)

        let requests = await engine.recordedRemovalRequests()
        #expect(requests.isEmpty)
    }

    @Test func removePersistedTorrentDeletingFilesRemovesDownloadedFileURLs() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let saveDirectory = root.appending(path: "Downloads", directoryHint: .isDirectory)
        let albumDirectory = saveDirectory.appending(path: "Album", directoryHint: .isDirectory)
        let downloadedFile = albumDirectory.appending(path: "track.flac")
        try FileManager.default.createDirectory(at: albumDirectory, withIntermediateDirectories: true)
        try Data("audio".utf8).write(to: downloadedFile)
        defer { try? FileManager.default.removeItem(at: root) }

        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let finished = TorrentSnapshot(
            id: TorrentID(rawValue: "btih:1212121212121212121212121212121212121212"),
            name: "Finished Album",
            progress: 1,
            state: .stoppedUploading,
            sizeBytes: 5,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            savePath: saveDirectory.path,
            category: "",
            tags: [],
            trackers: [],
            files: [
                TorrentFileSnapshot(
                    path: "Album/track.flac",
                    sizeBytes: 5,
                    progress: 1,
                    priority: .normal
                )
            ]
        )
        try store.upsert(finished, magnetURI: nil, savePath: saveDirectory.path)

        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: RecordingMainWindowTorrentEngine(),
            downloadRecordStore: store
        )
        viewModel.selectedTorrentID = finished.id

        await viewModel.removeSelectedTorrent(deletingFiles: true)

        #expect(FileManager.default.fileExists(atPath: downloadedFile.path) == false)
        #expect(try store.fetchSnapshots().isEmpty)
        #expect(viewModel.torrents.isEmpty)
    }

    @Test func rowDoubleClickSelectsAndTogglesStartPause() async throws {
        let stopped = makeSnapshot(
            id: "btih:3434343434343434343434343434343434343434",
            name: "Stopped",
            progress: 0.5,
            state: .stoppedDownloading
        )
        let running = makeSnapshot(
            id: "btih:5656565656565656565656565656565656565656",
            name: "Running",
            progress: 0.25,
            state: .downloading
        )
        let engine = RecordingMainWindowTorrentEngine(
            initialSnapshots: [stopped, running],
            refreshedSnapshots: [stopped, running]
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [stopped, running]),
            torrentEngine: engine
        )
        try await viewModel.refreshActiveTorrentStatuses()

        await viewModel.toggleStartPauseFromRowDoubleClick(stopped.id)
        await viewModel.toggleStartPauseFromRowDoubleClick(running.id)

        #expect(await engine.recordedStartRequests() == [stopped.id])
        #expect(await engine.recordedStopRequests() == [running.id])
        #expect(viewModel.selectedTorrentID == running.id)
    }

    @Test func removeFinishedTorrentFallsBackToLocalDeleteWhenEngineHandleIsMissing() async throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let finished = makeSnapshot(
            id: "btih:ffffffffffffffffffffffffffffffffffffffff",
            name: "Finished Torrent",
            progress: 1,
            state: .stoppedUploading,
            savePath: "/Downloads/Finished"
        )
        try store.upsert(finished, magnetURI: nil, savePath: "/Downloads/Finished")

        let engine = RecordingMainWindowTorrentEngine(
            refreshedSnapshots: [finished],
            missingRemovalIDs: [finished.id]
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            downloadRecordStore: store
        )
        try await viewModel.refreshActiveTorrentStatuses()
        viewModel.selectedTorrentID = finished.id

        await viewModel.removeSelectedTorrent(deletingFiles: false)

        #expect(viewModel.torrents.isEmpty)
        #expect(try store.fetchSnapshots().isEmpty)
        #expect(viewModel.selectedTorrentID == nil)
        #expect(viewModel.removeTorrentErrorMessage == nil)

        let requests = await engine.recordedRemovalRequests()
        #expect(requests == [
            RemovalRequest(id: finished.id, deletingFiles: false)
        ])
    }

    @Test func removeSelectedTorrentCleansLocalStateWhenRecordDeleteFails() async {
        let snapshots = TorrentSnapshot.previewTorrents
        let engine = RecordingMainWindowTorrentEngine(
            initialSnapshots: snapshots,
            refreshedSnapshots: snapshots
        )
        let failingStore = FailingDeleteDownloadRecordStore(snapshots: [])
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: snapshots),
            torrentEngine: engine,
            downloadRecordStore: failingStore
        )
        viewModel.selectedTorrentID = snapshots[0].id
        try? await viewModel.refreshActiveTorrentStatuses()

        await viewModel.removeSelectedTorrent(deletingFiles: false)

        #expect(viewModel.torrents.map(\.id) == [snapshots[1].id])
        #expect(viewModel.summary.torrentCount == 1)
        #expect(viewModel.selectedTorrentID == snapshots[1].id)
        #expect(viewModel.isRemoveConfirmationPresented == false)
        #expect(viewModel.removeTorrentErrorMessage != nil)

        let requests = await engine.recordedRemovalRequests()
        #expect(requests == [
            RemovalRequest(id: snapshots[0].id, deletingFiles: false)
        ])
    }

    @Test func removeSelectedTorrentFinalizesEarlierSuccessWhenLaterEngineRemovalFails() async {
        let snapshots = TorrentSnapshot.previewTorrents
        let engine = RecordingMainWindowTorrentEngine(
            initialSnapshots: snapshots,
            refreshedSnapshots: snapshots,
            failingRemovalIDs: [snapshots[0].id]
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: snapshots),
            torrentEngine: engine
        )
        viewModel.selectedTorrentIDs = Set(snapshots.map(\.id))
        try? await viewModel.refreshActiveTorrentStatuses()

        await viewModel.removeSelectedTorrent(deletingFiles: false)

        #expect(viewModel.torrents.map(\.id) == [snapshots[0].id])
        #expect(viewModel.summary.torrentCount == 1)
        #expect(viewModel.removeTorrentErrorMessage != nil)
        #expect(await engine.recordedRemovalRequests() == [
            RemovalRequest(id: snapshots[1].id, deletingFiles: false),
            RemovalRequest(id: snapshots[0].id, deletingFiles: false)
        ])
    }

    @Test func staleStatusEventAfterRemovalDoesNotReinsertOrPersistTorrent() async throws {
        let context = try makeContext()
        let store = DownloadRecordStore(modelContext: context)
        let infoHash = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let snapshot = TorrentSnapshot(
            id: TorrentID(rawValue: "btih:\(infoHash)"),
            name: "Removed Test",
            progress: 0.2,
            state: .downloading,
            sizeBytes: 1_000,
            downloadRateBytesPerSecond: 512,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            category: "",
            tags: [],
            trackers: []
        )
        let staleSnapshot = makeSnapshot(
            id: snapshot.id.rawValue,
            name: snapshot.name,
            progress: 0.82,
            state: .downloading,
            downloadRateBytesPerSecond: 4_096,
            uploadRateBytesPerSecond: 128,
            savePath: "/tmp/QBTSwiftRemoved"
        )
        let engine = RecordingMainWindowTorrentEngine(
            initialSnapshots: [snapshot],
            refreshedSnapshots: [snapshot]
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [snapshot]),
            torrentEngine: engine,
            downloadRecordStore: store
        )
        viewModel.selectedTorrentID = snapshot.id
        try await viewModel.refreshActiveTorrentStatuses()
        await engine.setRefreshedSnapshots([staleSnapshot])

        await viewModel.removeSelectedTorrent(deletingFiles: false)
        try await viewModel.refreshActiveTorrentStatuses()

        #expect(viewModel.torrents.isEmpty)
        #expect(try store.fetchSnapshots().isEmpty)
    }

    @Test func removeIgnoresSelectedTorrentHiddenBySearchFilter() async {
        let snapshots = TorrentSnapshot.previewTorrents
        let engine = RecordingMainWindowTorrentEngine(initialSnapshots: snapshots)
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: snapshots),
            torrentEngine: engine
        )
        viewModel.selectedTorrentID = snapshots[1].id
        viewModel.searchText = "Ubuntu"

        #expect(viewModel.filteredTorrents.map(\.id) == [snapshots[0].id])
        #expect(viewModel.canRemoveSelectedTorrent == false)

        viewModel.presentRemoveSelectedTorrentConfirmation()
        await viewModel.removeSelectedTorrent(deletingFiles: true)

        #expect(viewModel.isRemoveConfirmationPresented == false)
        #expect(viewModel.torrents.map(\.id) == snapshots.map(\.id))

        let requests = await engine.recordedRemovalRequests()
        #expect(requests.isEmpty)
    }

    @Test func startPauseAndRemoveRespectVisibilityAndConfirmationPreferences() async {
        let snapshots = TorrentSnapshot.previewTorrents
        var preferences = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        preferences.confirmations.confirmTorrentRemoval = false
        let engine = RecordingMainWindowTorrentEngine(initialSnapshots: snapshots, refreshedSnapshots: snapshots)
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: snapshots),
            torrentEngine: engine,
            preferences: preferences
        )
        viewModel.selectedTorrentID = snapshots[1].id
        viewModel.searchText = "Ubuntu"

        #expect(viewModel.canStartSelectedTorrent == false)
        #expect(viewModel.canPauseSelectedTorrent == false)

        viewModel.searchText = ""
        try? await viewModel.refreshActiveTorrentStatuses()
        await viewModel.removeSelectedTorrentRespectingPreferences()

        #expect(viewModel.isRemoveConfirmationPresented == false)
        #expect(viewModel.torrents.map(\.id) == [snapshots[0].id])
    }

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceConfiguration.makeModelContainer(configuration: .inMemory)
        return ModelContext(container)
    }

    private func makeSnapshot(
        id: String,
        name: String,
        progress: Double = 0,
        state: TorrentState = .downloading,
        sizeBytes: Int64 = 1_000,
        downloadRateBytesPerSecond: Int64 = 0,
        uploadRateBytesPerSecond: Int64 = 0,
        ratio: Double = 0,
        eta: TimeInterval? = 60,
        savePath: String? = nil,
        category: String = "",
        tags: Set<String> = []
    ) -> TorrentSnapshot {
        TorrentSnapshot(
            id: TorrentID(rawValue: id),
            name: name,
            progress: progress,
            state: state,
            sizeBytes: sizeBytes,
            downloadRateBytesPerSecond: downloadRateBytesPerSecond,
            uploadRateBytesPerSecond: uploadRateBytesPerSecond,
            ratio: ratio,
            eta: eta,
            savePath: savePath,
            category: category,
            tags: tags,
            trackers: []
        )
    }

    private func waitForPlatformNotifications(
        _ platformIntegrationService: RecordingMacOSPlatformIntegrationService,
        count: Int
    ) async throws {
        for _ in 0..<20 {
            if await platformIntegrationService.deliveredNotifications().count >= count {
                return
            }

            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }
}

private struct RemovalRequest: Equatable, Sendable {
    var id: TorrentID
    var deletingFiles: Bool
}

private enum WorkflowCommand: Equatable, Sendable {
    case rename(TorrentID, String)
    case setLocation(TorrentID, String)
    case recheck(TorrentID)
    case reannounce(TorrentID)
    case moveQueue(TorrentID, TorrentQueueMove)
    case forceStart(TorrentID)
    case setLimits(TorrentID, TorrentLimitsSnapshot)
    case setShareRules(TorrentID, TorrentShareRuleSnapshot)
}

private actor RecordingMainWindowTorrentEngine: TorrentEngineServicing {
    private var snapshotsByID: [TorrentID: TorrentSnapshot]
    private var refreshedSnapshots: [TorrentSnapshot]
    private var missingRemovalIDs: Set<TorrentID>
    private var failingRemovalIDs: Set<TorrentID>
    private var failingStartIDs: Set<TorrentID>
    private var failingStopIDs: Set<TorrentID>
    private var removalRequests: [RemovalRequest] = []
    private var startRequests: [TorrentID] = []
    private var stopRequests: [TorrentID] = []
    private var magnetRequests: [AddMagnetRequest] = []
    private var torrentFileRequests: [AddTorrentFileEngineRequest] = []
    private var startedTorrentFileAddCount = 0
    private let torrentFileAddDelaysNanoseconds: [UInt64]
    private let gatedTorrentFileAddIndices: Set<Int>
    private var releasedTorrentFileAddIndices = Set<Int>()
    private var torrentFileAddWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]
    private var workflowCommands: [WorkflowCommand] = []

    init(
        initialSnapshots: [TorrentSnapshot] = [],
        refreshedSnapshots: [TorrentSnapshot] = [],
        missingRemovalIDs: Set<TorrentID> = [],
        failingRemovalIDs: Set<TorrentID> = [],
        failingStartIDs: Set<TorrentID> = [],
        failingStopIDs: Set<TorrentID> = [],
        torrentFileAddDelaysNanoseconds: [UInt64] = [],
        gatedTorrentFileAddIndices: Set<Int> = []
    ) {
        snapshotsByID = Dictionary(uniqueKeysWithValues: initialSnapshots.map { ($0.id, $0) })
        self.refreshedSnapshots = refreshedSnapshots
        self.missingRemovalIDs = missingRemovalIDs
        self.failingRemovalIDs = failingRemovalIDs
        self.failingStartIDs = failingStartIDs
        self.failingStopIDs = failingStopIDs
        self.torrentFileAddDelaysNanoseconds = torrentFileAddDelaysNanoseconds
        self.gatedTorrentFileAddIndices = gatedTorrentFileAddIndices
    }

    func addMagnet(_ request: AddMagnetRequest) async throws -> TorrentSnapshot {
        magnetRequests.append(request)
        let id = Self.torrentID(from: request.magnetURI)
        if snapshotsByID[id] != nil {
            throw TorrentEngineError.rejected(.duplicate(id))
        }

        let snapshot = TorrentSnapshot(
            id: id,
            name: request.displayName ?? Self.displayName(from: request.magnetURI) ?? "Magnet Download",
            progress: 0,
            state: request.startImmediately ? .downloadingMetadata : .stoppedDownloading,
            sizeBytes: 0,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            savePath: request.saveDirectory.path,
            category: request.category,
            tags: request.tags,
            trackers: []
        )
        snapshotsByID[id] = snapshot
        return snapshot
    }

    func addTorrentFile(_ request: AddTorrentFileEngineRequest) async throws -> TorrentSnapshot {
        let addIndex = startedTorrentFileAddCount
        startedTorrentFileAddCount += 1
        if gatedTorrentFileAddIndices.contains(addIndex) {
            await waitForTorrentFileAddRelease(addIndex)
        }
        if addIndex < torrentFileAddDelaysNanoseconds.count {
            try await Task.sleep(nanoseconds: torrentFileAddDelaysNanoseconds[addIndex])
        }
        torrentFileRequests.append(request)
        let id = TorrentID(rawValue: "file:\(request.fileURL.standardizedFileURL.path)")
        if snapshotsByID[id] != nil {
            throw TorrentEngineError.rejected(.duplicate(id))
        }

        let snapshot = TorrentSnapshot(
            id: id,
            name: request.displayName ?? request.fileURL.deletingPathExtension().lastPathComponent,
            progress: 0,
            state: request.startImmediately ? .downloadingMetadata : .stoppedDownloading,
            sizeBytes: 0,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            savePath: request.saveDirectory.path,
            category: request.category,
            tags: request.tags,
            trackers: []
        )
        snapshotsByID[id] = snapshot
        return snapshot
    }

    func startTorrent(id: TorrentID) async throws {
        startRequests.append(id)
        if failingStartIDs.contains(id) {
            throw TorrentEngineError.rejected(.missingTorrent(id))
        }

        _ = try updateSnapshot(id: id) { snapshot in
            snapshot.state = snapshot.isDone ? .uploading : .downloading
            snapshot.queue.isForcedStart = false
        }
    }

    func stopTorrent(id: TorrentID) async throws {
        stopRequests.append(id)
        if failingStopIDs.contains(id) {
            throw TorrentEngineError.rejected(.missingTorrent(id))
        }

        _ = try updateSnapshot(id: id) { snapshot in
            snapshot.state = snapshot.isDone ? .stoppedUploading : .stoppedDownloading
            snapshot.downloadRateBytesPerSecond = 0
            snapshot.uploadRateBytesPerSecond = 0
            snapshot.queue.isForcedStart = false
        }
    }

    func forceStartTorrent(id: TorrentID) async throws -> TorrentSnapshot {
        workflowCommands.append(.forceStart(id))
        return try updateSnapshot(id: id) { snapshot in
            snapshot.state = snapshot.isDone ? .forcedUploading : .forcedDownloading
            snapshot.queue.isForcedStart = true
        }
    }

    func removeTorrent(id: TorrentID, deletingFiles: Bool) async throws {
        removalRequests.append(RemovalRequest(id: id, deletingFiles: deletingFiles))
        if missingRemovalIDs.contains(id) {
            throw TorrentEngineError.rejected(.missingTorrent(id))
        }
        if failingRemovalIDs.contains(id) {
            throw TorrentEngineError.unimplemented
        }

        snapshotsByID[id] = nil
    }

    func renameTorrent(id: TorrentID, to name: String) async throws -> TorrentSnapshot {
        workflowCommands.append(.rename(id, name))
        return try updateSnapshot(id: id) { snapshot in
            snapshot.name = name
        }
    }

    func setTorrentLocation(id: TorrentID, to directory: URL) async throws -> TorrentSnapshot {
        workflowCommands.append(.setLocation(id, directory.path))
        return try updateSnapshot(id: id) { snapshot in
            snapshot.savePath = directory.path
        }
    }

    func forceRecheckTorrent(id: TorrentID) async throws -> TorrentSnapshot {
        workflowCommands.append(.recheck(id))
        return try updateSnapshot(id: id) { snapshot in
            snapshot.state = snapshot.isDone ? .checkingUploading : .checkingDownloading
            snapshot.downloadRateBytesPerSecond = 0
            snapshot.uploadRateBytesPerSecond = 0
        }
    }

    func forceReannounceTorrent(id: TorrentID) async throws -> TorrentSnapshot {
        workflowCommands.append(.reannounce(id))
        return try updateSnapshot(id: id) { snapshot in
            snapshot.trackers = snapshot.trackers.map { tracker in
                TrackerSnapshot(
                    url: tracker.url,
                    tier: tracker.tier,
                    status: .updating,
                    message: tracker.message,
                    seeds: tracker.seeds,
                    peers: tracker.peers,
                    leeches: tracker.leeches
                )
            }
        }
    }

    func moveTorrentInQueue(id: TorrentID, move: TorrentQueueMove) async throws -> TorrentSnapshot {
        workflowCommands.append(.moveQueue(id, move))
        return try updateSnapshot(id: id) { snapshot in
            snapshot.queue = TorrentQueueSnapshot(
                position: snapshot.queue.position,
                isForcedStart: snapshot.queue.isForcedStart
            )
        }
    }

    func setTorrentLimits(id: TorrentID, limits: TorrentLimitsSnapshot) async throws -> TorrentSnapshot {
        workflowCommands.append(.setLimits(id, limits))
        return try updateSnapshot(id: id) { snapshot in
            snapshot.limits = limits
        }
    }

    func setTorrentShareRules(id: TorrentID, shareRules: TorrentShareRuleSnapshot) async throws -> TorrentSnapshot {
        workflowCommands.append(.setShareRules(id, shareRules))
        return try updateSnapshot(id: id) { snapshot in
            snapshot.shareRules = shareRules
        }
    }

    func snapshot(for id: TorrentID) async throws -> TorrentSnapshot {
        guard let snapshot = snapshotsByID[id] else {
            throw TorrentEngineError.rejected(.missingTorrent(id))
        }

        return snapshot
    }

    func snapshots() async -> [TorrentSnapshot] {
        Array(snapshotsByID.values)
    }

    func refreshSnapshots() async throws -> [TorrentSnapshot] {
        for snapshot in refreshedSnapshots {
            snapshotsByID[snapshot.id] = snapshot
        }

        return refreshedSnapshots
    }

    func events() async -> AsyncStream<TorrentEngineEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: TorrentEngineEvent.self)
        continuation.finish()
        return stream
    }

    func recordedRemovalRequests() -> [RemovalRequest] {
        removalRequests
    }

    func recordedStartRequests() -> [TorrentID] {
        startRequests
    }

    func recordedStopRequests() -> [TorrentID] {
        stopRequests
    }

    func recordedMagnetRequests() -> [AddMagnetRequest] {
        magnetRequests
    }

    func recordedTorrentFileRequests() -> [AddTorrentFileEngineRequest] {
        torrentFileRequests
    }

    func waitForStartedTorrentFileAddCount(_ count: Int) async throws {
        for _ in 0..<200 {
            if startedTorrentFileAddCount >= count {
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        throw RecordingTorrentSessionSettingsApplierError.notApplied
    }

    func releaseTorrentFileAdd(at index: Int) {
        releasedTorrentFileAddIndices.insert(index)
        let waiters = torrentFileAddWaiters.removeValue(forKey: index) ?? []
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForTorrentFileAddRelease(_ index: Int) async {
        await withCheckedContinuation { continuation in
            if releasedTorrentFileAddIndices.contains(index) {
                continuation.resume()
            } else {
                torrentFileAddWaiters[index, default: []].append(continuation)
            }
        }
    }

    func recordedWorkflowCommands() -> [WorkflowCommand] {
        workflowCommands
    }

    func setRefreshedSnapshots(_ snapshots: [TorrentSnapshot]) {
        refreshedSnapshots = snapshots
    }

    private static func torrentID(from magnetURI: String) -> TorrentID {
        let infoHash = URLComponents(string: magnetURI)?
            .queryItems?
            .first { $0.name == "xt" }?
            .value?
            .replacingOccurrences(of: "urn:btih:", with: "", options: [.caseInsensitive])
            ?? magnetURI
        return TorrentID(rawValue: "btih:\(infoHash.lowercased())")
    }

    private static func displayName(from magnetURI: String) -> String? {
        URLComponents(string: magnetURI)?
            .queryItems?
            .first { $0.name == "dn" }?
            .value
    }

    private func updateSnapshot(id: TorrentID, _ update: (inout TorrentSnapshot) -> Void) throws -> TorrentSnapshot {
        guard var snapshot = snapshotsByID[id] else {
            throw TorrentEngineError.rejected(.missingTorrent(id))
        }

        update(&snapshot)
        snapshotsByID[id] = snapshot
        return snapshot
    }
}

private final class FailingDeleteDownloadRecordStore: DownloadRecordStoring {
    private var snapshots: [TorrentSnapshot]

    init(snapshots: [TorrentSnapshot]) {
        self.snapshots = snapshots
    }

    func fetchSnapshots() throws -> [TorrentSnapshot] {
        snapshots
    }

    func upsert(_ snapshot: TorrentSnapshot, magnetURI: String?, savePath: String) throws {
        snapshots.removeAll { $0.id == snapshot.id }
        snapshots.append(snapshot)
    }

    func delete(id: TorrentID) throws {
        throw DeletionError()
    }

    private struct DeletionError: Error {}
}

@MainActor
private final class RecordingTorrentWorkflowPlatformService: TorrentWorkflowPlatformServicing {
    private(set) var copiedStrings: [String] = []
    private(set) var openedURLs: [URL] = []

    func copyToPasteboard(_ text: String) {
        copiedStrings.append(text)
    }

    func openFileURL(_ url: URL) {
        openedURLs.append(url)
    }
}

private struct PlatformApplyRequest: Equatable, Sendable {
    var input: MacOSPlatformApplyInput
    var preferences: MacOSIntegrationPreferences

    var summary: SessionSummary {
        input.summary
    }
}

private actor RecordingMacOSPlatformIntegrationService: MacOSPlatformIntegrating {
    private var applied: [PlatformApplyRequest] = []
    private var notificationStorage: [MacOSPlatformNotification] = []
    private var openedURLStorage: [URL] = []
    private var runtimeState = MacOSPlatformRuntimeState.empty

    var state: MacOSPlatformRuntimeState {
        runtimeState
    }

    var notifications: [String] {
        notificationStorage.map(\.displayText)
    }

    var dockBadge: DockBadgeState {
        runtimeState.dockBadge
    }

    var menuBarSpeed: MenuBarSpeedState {
        runtimeState.menuBarSpeed
    }

    var isSleepInhibited: Bool {
        runtimeState.isSleepInhibited
    }

    var openedURLs: [URL] {
        openedURLStorage
    }

    func apply(summary: SessionSummary, preferences: MacOSIntegrationPreferences) async {
        applied.append(PlatformApplyRequest(input: MacOSPlatformApplyInput(summary: summary), preferences: preferences))
    }

    func apply(input: MacOSPlatformApplyInput, preferences: MacOSIntegrationPreferences) async {
        applied.append(PlatformApplyRequest(input: input, preferences: preferences))
    }

    func notify(title: String, body: String, preferences: MacOSIntegrationPreferences) async {
        guard preferences.notificationsEnabled else {
            return
        }

        let notification = MacOSPlatformNotification(title: title, body: body)
        notificationStorage.append(notification)
        runtimeState.notifications = notificationStorage
    }

    func openExternalURL(_ url: URL) async {
        openedURLStorage.append(url)
        runtimeState.openedURLs = openedURLStorage
    }

    func appliedRequests() -> [PlatformApplyRequest] {
        applied
    }

    func deliveredNotifications() -> [MacOSPlatformNotification] {
        notificationStorage
    }
}

private actor RecordingTorrentSessionSettingsApplier: TorrentSessionSettingsApplying {
    private var applied: [TorrentSessionSettings] = []

    func apply(_ settings: TorrentSessionSettings) async throws {
        applied.append(settings)
    }

    func waitForLastApplied() async throws -> TorrentSessionSettings {
        for _ in 0..<100 {
            if let last = applied.last {
                return last
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        throw RecordingTorrentSessionSettingsApplierError.notApplied
    }

    func waitForAppliedCount(_ count: Int) async throws -> [TorrentSessionSettings] {
        for _ in 0..<200 {
            if applied.count >= count {
                return applied
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        throw RecordingTorrentSessionSettingsApplierError.notApplied
    }
}

private enum RecordingTorrentSessionSettingsApplierError: Error {
    case notApplied
}

private actor FailingTorrentSessionSettingsApplier: TorrentSessionSettingsApplying {
    private var count = 0

    func apply(_ settings: TorrentSessionSettings) async throws {
        count += 1
        throw FailingTorrentSessionSettingsApplyError.rejected
    }

    func appliedCount() -> Int {
        count
    }
}

private enum FailingTorrentSessionSettingsApplyError: LocalizedError {
    case rejected

    var errorDescription: String? {
        "session rejected"
    }
}

private actor DelayedTorrentSessionSettingsApplier: TorrentSessionSettingsApplying {
    private var startedCount = 0
    private var applied: [TorrentSessionSettings] = []
    private let applyDelaysNanoseconds: [UInt64]
    private let gatedApplyIndices: Set<Int>
    private let failingApplyIndices: Set<Int>
    private var releasedApplyIndices = Set<Int>()
    private var applyWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    init(firstApplyDelayNanoseconds: UInt64 = 100_000_000) {
        self.applyDelaysNanoseconds = [firstApplyDelayNanoseconds]
        self.gatedApplyIndices = []
        self.failingApplyIndices = []
    }

    init(
        applyDelaysNanoseconds: [UInt64] = [],
        gatedApplyIndices: Set<Int> = [],
        failingApplyIndices: Set<Int> = []
    ) {
        self.applyDelaysNanoseconds = applyDelaysNanoseconds
        self.gatedApplyIndices = gatedApplyIndices
        self.failingApplyIndices = failingApplyIndices
    }

    func apply(_ settings: TorrentSessionSettings) async throws {
        let applyIndex = startedCount
        startedCount += 1
        if gatedApplyIndices.contains(applyIndex) {
            await waitForApplyRelease(applyIndex)
        }
        if applyIndex < applyDelaysNanoseconds.count {
            try await Task.sleep(nanoseconds: applyDelaysNanoseconds[applyIndex])
        }
        if failingApplyIndices.contains(applyIndex) {
            throw FailingTorrentSessionSettingsApplyError.rejected
        }
        applied.append(settings)
    }

    func waitForLatestListenPort(_ listenPort: Int) async throws -> [TorrentSessionSettings] {
        for _ in 0..<200 {
            if applied.last?.connection.listenPort == listenPort {
                return applied
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        throw RecordingTorrentSessionSettingsApplierError.notApplied
    }

    func waitForStartedCount(_ count: Int) async throws {
        for _ in 0..<200 {
            if startedCount >= count {
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        throw RecordingTorrentSessionSettingsApplierError.notApplied
    }

    func appliedSettings() -> [TorrentSessionSettings] {
        applied
    }

    func releaseApply(at index: Int) {
        releasedApplyIndices.insert(index)
        let waiters = applyWaiters.removeValue(forKey: index) ?? []
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForApplyRelease(_ index: Int) async {
        await withCheckedContinuation { continuation in
            if releasedApplyIndices.contains(index) {
                continuation.resume()
            } else {
                applyWaiters[index, default: []].append(continuation)
            }
        }
    }
}

private actor DelayedWatchedTorrentFolderService: WatchedTorrentFolderServicing {
    private let backing = WatchedTorrentFolderService()
    private let scanDelaysNanoseconds: [UInt64]
    private let gatedScanIndices: Set<Int>
    private var startedScanCount = 0
    private var completedScanCount = 0
    private var releasedScanIndices = Set<Int>()
    private var scanWaiters: [Int: [CheckedContinuation<Void, Never>]] = [:]

    init(scanDelaysNanoseconds: [UInt64] = [], gatedScanIndices: Set<Int> = []) {
        self.scanDelaysNanoseconds = scanDelaysNanoseconds
        self.gatedScanIndices = gatedScanIndices
    }

    func scanCandidates(_ rule: WatchedFolderRule) async throws -> [WatchedTorrentCandidate] {
        let scanIndex = startedScanCount
        startedScanCount += 1
        if gatedScanIndices.contains(scanIndex) {
            await waitForScanRelease(scanIndex)
        }
        if scanIndex < scanDelaysNanoseconds.count {
            try await Task.sleep(nanoseconds: scanDelaysNanoseconds[scanIndex])
        }
        let candidates = try await backing.scanCandidates(rule)
        completedScanCount += 1
        return candidates
    }

    func reserveCandidateForImport(_ candidate: WatchedTorrentCandidate) async -> Bool {
        await backing.reserveCandidateForImport(candidate)
    }

    func markCandidateImportSucceeded(_ candidate: WatchedTorrentCandidate) async {
        await backing.markCandidateImportSucceeded(candidate)
    }

    func markCandidateImportFailed(_ candidate: WatchedTorrentCandidate) async {
        await backing.markCandidateImportFailed(candidate)
    }

    func waitForStartedScanCount(_ count: Int) async throws {
        for _ in 0..<200 {
            if startedScanCount >= count {
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        throw RecordingTorrentSessionSettingsApplierError.notApplied
    }

    func waitForCompletedScanCount(_ count: Int) async throws {
        for _ in 0..<200 {
            if completedScanCount >= count {
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }

        throw RecordingTorrentSessionSettingsApplierError.notApplied
    }

    func releaseScan(at index: Int) {
        releasedScanIndices.insert(index)
        let waiters = scanWaiters.removeValue(forKey: index) ?? []
        for waiter in waiters {
            waiter.resume()
        }
    }

    private func waitForScanRelease(_ index: Int) async {
        await withCheckedContinuation { continuation in
            if releasedScanIndices.contains(index) {
                continuation.resume()
            } else {
                scanWaiters[index, default: []].append(continuation)
            }
        }
    }
}
