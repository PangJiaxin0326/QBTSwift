import Foundation
import Testing
@testable import QBTSwift

@MainActor
struct PreferencesViewModelTests {
    @Test func stagedEditsApplyCancelAndResetThroughRepository() async {
        let defaults = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        let repository = PreferencesRepository(defaultsProvider: { defaults })
        let viewModel = PreferencesViewModel(repository: repository, initialPreferences: defaults)

        await viewModel.load()
        viewModel.draft.downloads.defaultSavePath = "/Volumes/Torrents"
        viewModel.draft.downloads.startTransfersAfterAdding = false
        viewModel.defaultTagsText = "linux, iso"

        #expect(viewModel.hasChanges)

        await viewModel.apply()

        #expect(viewModel.hasChanges == false)
        #expect(viewModel.current.downloads.defaultSavePath == "/Volumes/Torrents")
        #expect(viewModel.current.downloads.startTransfersAfterAdding == false)
        #expect(viewModel.current.downloads.defaultTags == ["iso", "linux"])

        viewModel.draft.network.useProxy = true
        viewModel.draft.network.proxyHost = "127.0.0.1"
        viewModel.draft.network.proxyPort = 0
        await viewModel.apply()

        #expect(viewModel.validationMessage == "Proxy port must be between 1 and 65535.")
        #expect(viewModel.hasChanges)

        viewModel.cancel()

        #expect(viewModel.validationMessage == nil)
        #expect(viewModel.hasChanges == false)

        await viewModel.resetToDefaults()

        #expect(viewModel.current == defaults)
        #expect(viewModel.draft == defaults)
    }

    @Test func transferColumnVisibilityIsStagedUntilApply() async {
        let defaults = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        let repository = PreferencesRepository(defaultsProvider: { defaults })
        let viewModel = PreferencesViewModel(repository: repository, initialPreferences: defaults)

        await viewModel.load()
        viewModel.setTransferColumn(.category, isVisible: true)

        #expect(viewModel.draft.transferList.visibleColumns.contains(.category))
        #expect(viewModel.current.transferList.visibleColumns.contains(.category) == false)

        await viewModel.apply()
        let reloaded = await repository.load()

        #expect(reloaded.transferList.visibleColumns.contains(.category))
    }

    @Test func applySnapshotsDraftAndIgnoresConcurrentApplyOrReset() async throws {
        let defaults = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        let repository = DelayedPreferencesRepository(defaults: defaults)
        let viewModel = PreferencesViewModel(repository: repository, initialPreferences: defaults)
        var appliedPreferences: [AppPreferences] = []
        viewModel.onPreferencesApplied = { preferences in
            appliedPreferences.append(preferences)
        }
        viewModel.draft.downloads.defaultSavePath = "/Saved"

        let applyTask = Task {
            await viewModel.apply()
        }
        for _ in 0..<100 where viewModel.isApplying == false {
            await Task.yield()
        }
        #expect(viewModel.isApplying)

        viewModel.draft.downloads.defaultSavePath = "/Edited While Saving"
        let ignoredApplyTask = Task {
            await viewModel.apply()
        }
        let ignoredResetTask = Task {
            await viewModel.resetToDefaults()
        }

        await ignoredApplyTask.value
        await ignoredResetTask.value
        await applyTask.value

        #expect(repository.savedPreferences().map(\.downloads.defaultSavePath) == ["/Saved"])
        #expect(repository.resetCount() == 0)
        #expect(appliedPreferences.map(\.downloads.defaultSavePath) == ["/Saved"])
        #expect(viewModel.current.downloads.defaultSavePath == "/Saved")
        #expect(viewModel.draft.downloads.defaultSavePath == "/Edited While Saving")
        #expect(viewModel.hasChanges)
        #expect(viewModel.isApplying == false)
    }

    @Test func watchedFolderRulesPersistAndValidateConfiguredPaths() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let defaults = AppPreferences.defaults(downloadsDirectory: saveDirectory)
        let repository = PreferencesRepository(defaultsProvider: { defaults })
        let viewModel = PreferencesViewModel(repository: repository, initialPreferences: defaults)

        await viewModel.load()
        viewModel.addWatchedFolderRule()
        let ruleID = try #require(viewModel.draft.downloads.watchedFolders.first?.id)
        viewModel.draft.downloads.watchedFolders[0].folderURL = watchedFolder
        viewModel.draft.downloads.watchedFolders[0].saveDirectory = saveDirectory
        viewModel.draft.downloads.watchedFolders[0].category = "Auto"
        viewModel.draft.downloads.watchedFolders[0].isRecursive = true
        viewModel.draft.downloads.watchedFolders[0].startImmediately = false
        viewModel.setWatchedFolderTags("rss, linux", for: ruleID)

        await viewModel.apply()
        let reloaded = await repository.load()
        let reloadedRule = try #require(reloaded.downloads.watchedFolders.first)

        #expect(reloadedRule.folderURL == watchedFolder)
        #expect(reloadedRule.saveDirectory == saveDirectory)
        #expect(reloadedRule.category == "Auto")
        #expect(reloadedRule.tags == ["linux", "rss"])
        #expect(reloadedRule.isRecursive)
        #expect(reloadedRule.startImmediately == false)

        viewModel.draft.downloads.watchedFolders.append(reloadedRule)
        await viewModel.apply()

        #expect(viewModel.validationMessage == "Watched folder is already configured: \(watchedFolder.path).")
        viewModel.removeWatchedFolderRule(id: reloadedRule.id)
        #expect(viewModel.draft.downloads.watchedFolders.isEmpty)

        viewModel.draft.downloads.watchedFolders = [
            reloadedRule,
            WatchedFolderRule(
                folderURL: directory.appending(path: "Missing", directoryHint: .isDirectory),
                saveDirectory: saveDirectory,
                isEnabled: false
            )
        ]
        await viewModel.apply()

        #expect(viewModel.validationMessage == nil)
        #expect(viewModel.current.downloads.watchedFolders.count == 2)
    }

    @Test func repositoryCanPersistThroughUserDefaultsSuite() async throws {
        let suiteName = "QBTSwiftPreferencesTests-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }

        let defaults = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        let firstRepository = PreferencesRepository(userDefaults: userDefaults, defaultsProvider: { defaults })
        var preferences = defaults
        preferences.downloads.defaultSavePath = "/Persisted"
        preferences.transferList.visibleColumns.insert(.tags)
        preferences.network.listenPort = 51_514
        preferences.network.portMappingEnabled = false
        preferences.network.maximumConnectionsPerTorrent = 77
        preferences.network.proxyKind = .socks5
        preferences.network.proxyHost = "127.0.0.1"
        preferences.network.proxyPort = 9_050
        preferences.network.useProxyForBitTorrent = true
        preferences.network.useProxyForRSS = false
        preferences.network.useProxyForGeneralRequests = true
        preferences.network.proxyPeerConnections = true
        preferences.speed.downloadLimitKiBPerSecond = 1_024
        preferences.speed.uploadLimitKiBPerSecond = 256
        preferences.speed.alternativeDownloadLimitKiBPerSecond = 64
        preferences.speed.alternativeUploadLimitKiBPerSecond = 32
        preferences.speed.isAlternativeLimitEnabled = true
        preferences.speed.scheduler = SpeedSchedulerPreferences(
            isEnabled: true,
            startMinuteOfDay: 9 * 60,
            endMinuteOfDay: 17 * 60,
            days: .weekdays
        )
        preferences.speed.limitUTPRate = false
        preferences.speed.includeProtocolOverhead = true
        preferences.speed.limitLocalPeerRates = false
        preferences.advanced.maximumConnections = 600
        preferences.advanced.enableDHT = false
        preferences.advanced.enablePeX = false
        preferences.advanced.enableLSD = false
        preferences.advanced.connectionSpeed = 45
        preferences.advanced.requestQueueSize = 900
        preferences.advanced.dhtBootstrapNodes = "node.example:6881"

        await firstRepository.save(preferences)

        let secondRepository = PreferencesRepository(userDefaults: userDefaults, defaultsProvider: { defaults })
        let reloaded = await secondRepository.load()

        #expect(reloaded.downloads.defaultSavePath == "/Persisted")
        #expect(reloaded.transferList.visibleColumns.contains(.tags))
        #expect(reloaded.network.listenPort == 51_514)
        #expect(reloaded.network.portMappingEnabled == false)
        #expect(reloaded.network.maximumConnectionsPerTorrent == 77)
        #expect(reloaded.network.proxyKind == .socks5)
        #expect(reloaded.network.proxyHost == "127.0.0.1")
        #expect(reloaded.network.proxyPort == 9_050)
        #expect(reloaded.network.useProxyForBitTorrent)
        #expect(reloaded.network.useProxyForRSS == false)
        #expect(reloaded.network.useProxyForGeneralRequests)
        #expect(reloaded.network.proxyPeerConnections)
        #expect(reloaded.speed.downloadLimitKiBPerSecond == 1_024)
        #expect(reloaded.speed.uploadLimitKiBPerSecond == 256)
        #expect(reloaded.speed.alternativeDownloadLimitKiBPerSecond == 64)
        #expect(reloaded.speed.alternativeUploadLimitKiBPerSecond == 32)
        #expect(reloaded.speed.isAlternativeLimitEnabled)
        #expect(reloaded.speed.scheduler.days == .weekdays)
        #expect(reloaded.speed.scheduler.startMinuteOfDay == 9 * 60)
        #expect(reloaded.speed.scheduler.endMinuteOfDay == 17 * 60)
        #expect(reloaded.speed.limitUTPRate == false)
        #expect(reloaded.speed.includeProtocolOverhead)
        #expect(reloaded.speed.limitLocalPeerRates == false)
        #expect(reloaded.advanced.maximumConnections == 600)
        #expect(reloaded.advanced.enableDHT == false)
        #expect(reloaded.advanced.enablePeX == false)
        #expect(reloaded.advanced.enableLSD == false)
        #expect(reloaded.advanced.connectionSpeed == 45)
        #expect(reloaded.advanced.requestQueueSize == 900)
        #expect(reloaded.advanced.dhtBootstrapNodes == "node.example:6881")
    }

    @Test func validatesAdvancedSessionSettingsBeforeApply() async {
        let defaults = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        let repository = PreferencesRepository(defaultsProvider: { defaults })
        let viewModel = PreferencesViewModel(repository: repository, initialPreferences: defaults)

        await viewModel.load()
        viewModel.draft.network.listenPort = 0
        await viewModel.apply()
        #expect(viewModel.validationMessage == "Listen port must be between 1 and 65535.")

        viewModel.draft.network.listenPort = defaults.network.listenPort
        viewModel.draft.network.proxyKind = .http
        viewModel.draft.network.proxyHost = ""
        await viewModel.apply()
        #expect(viewModel.validationMessage == "Proxy host is required when a proxy is selected.")

        viewModel.draft.network.proxyKind = .none
        viewModel.draft.speed.scheduler.startMinuteOfDay = 480
        viewModel.draft.speed.scheduler.endMinuteOfDay = 480
        await viewModel.apply()
        #expect(viewModel.validationMessage == "Scheduler start and end times must be different.")

        viewModel.draft.speed.scheduler.endMinuteOfDay = 481
        viewModel.draft.advanced.requestQueueSize = 0
        await viewModel.apply()
        #expect(viewModel.validationMessage == "Request queue size must be greater than zero.")
    }

    @Test func applyCallbackPushesPreferencesToMainWindowViewModel() async {
        let defaults = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        let repository = PreferencesRepository(defaultsProvider: { defaults })
        let preferencesViewModel = PreferencesViewModel(repository: repository, initialPreferences: defaults)
        let mainWindowViewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            preferences: defaults
        )
        preferencesViewModel.onPreferencesApplied = { preferences in
            _ = mainWindowViewModel.applyPreferences(preferences)
        }

        await preferencesViewModel.load()
        preferencesViewModel.draft.downloads.defaultSavePath = "/Applied"
        preferencesViewModel.draft.transferList.visibleColumns.insert(.category)
        await preferencesViewModel.apply()

        #expect(mainWindowViewModel.preferences.downloads.defaultSavePath == "/Applied")
        #expect(mainWindowViewModel.pendingSavePath == "/Applied")
        #expect(mainWindowViewModel.visibleTransferColumns.contains(.category))
    }
}

@MainActor
private final class DelayedPreferencesRepository: PreferencesPersisting {
    private var current: AppPreferences
    private let defaults: AppPreferences
    private var saved: [AppPreferences] = []
    private var resets = 0
    private let delayNanoseconds: UInt64

    init(defaults: AppPreferences, delayNanoseconds: UInt64 = 100_000_000) {
        self.current = defaults
        self.defaults = defaults
        self.delayNanoseconds = delayNanoseconds
    }

    func load() async -> AppPreferences {
        current
    }

    func save(_ preferences: AppPreferences) async {
        try? await Task.sleep(nanoseconds: delayNanoseconds)
        current = preferences
        saved.append(preferences)
    }

    func reset() async -> AppPreferences {
        resets += 1
        try? await Task.sleep(nanoseconds: delayNanoseconds)
        current = defaults
        saved.append(defaults)
        return defaults
    }

    func savedPreferences() -> [AppPreferences] {
        saved
    }

    func resetCount() -> Int {
        resets
    }
}
