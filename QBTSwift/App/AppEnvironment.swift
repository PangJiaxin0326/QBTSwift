import Foundation

@MainActor
struct AppEnvironment {
    let torrentListService: any TorrentListServicing
    let persistenceConfiguration: PersistenceConfiguration
    let torrentEngine: any TorrentEngineServicing
    let networkDownloader: any NetworkDownloading
    let watchedFolderService: WatchedTorrentFolderService
    let rssRepository: RSSRepository
    let rssRefreshService: any RSSFeedRefreshing
    let searchService: SearchService
    let searchRepository: SearchRepository
    let preferencesRepository: PreferencesRepository
    let logService: AppLogService
    let statisticsService: SessionStatisticsService
    let platformIntegrationService: any MacOSPlatformIntegrating
    let sessionSettingsApplier: any TorrentSessionSettingsApplying
    let initialPreferences: AppPreferences

    static let live: AppEnvironment = {
        let torrentEngine = LibtorrentTorrentEngine(downloader: LibtorrentDownloader())
        return AppEnvironment(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            persistenceConfiguration: .appDefault,
            torrentEngine: torrentEngine,
            networkDownloader: NetworkDownloadService(),
            watchedFolderService: WatchedTorrentFolderService(),
            rssRepository: RSSRepository(userDefaults: .standard),
            rssRefreshService: RSSFeedRefreshService(downloader: NetworkDownloadService()),
            searchService: .defaultLive(policy: .current),
            searchRepository: SearchRepository(userDefaults: .standard),
            preferencesRepository: PreferencesRepository(userDefaults: .standard),
            logService: AppLogService(),
            statisticsService: SessionStatisticsService(),
            platformIntegrationService: MacOSPlatformIntegrationService(runtime: LiveMacOSPlatformRuntimeAdapter()),
            sessionSettingsApplier: torrentEngine,
            initialPreferences: AppPreferences.defaults(downloadsDirectory: AppDirectories.defaultDownloadsDirectoryOrTemporary())
        )
    }()

    static let preview = AppEnvironment(
        torrentListService: InMemoryTorrentListService(snapshots: TorrentSnapshot.previewTorrents),
        persistenceConfiguration: .inMemory,
        torrentEngine: FakeTorrentEngine(),
        networkDownloader: NetworkDownloadService(),
        watchedFolderService: WatchedTorrentFolderService(),
        rssRepository: RSSRepository(),
        rssRefreshService: RSSFeedRefreshService(downloader: NetworkDownloadService()),
        searchService: .defaultLive(policy: .current),
        searchRepository: SearchRepository(),
        preferencesRepository: PreferencesRepository(),
        logService: AppLogService(),
        statisticsService: SessionStatisticsService(),
        platformIntegrationService: MacOSPlatformIntegrationService(),
        sessionSettingsApplier: NoopTorrentSessionSettingsApplier(),
        initialPreferences: AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Users/example/Downloads", isDirectory: true))
    )

    func makeMainWindowViewModel(downloadRecordStore: DownloadRecordStore? = nil) -> MainWindowViewModel {
        MainWindowViewModel(
            torrentListService: torrentListService,
            torrentEngine: torrentEngine,
            networkDownloader: networkDownloader,
            watchedFolderService: watchedFolderService,
            rssRepository: rssRepository,
            rssRefreshService: rssRefreshService,
            searchService: searchService,
            searchRepository: searchRepository,
            downloadRecordStore: downloadRecordStore,
            downloadsDirectoryProvider: AppDirectories.defaultDownloadsDirectory,
            preferencesRepository: preferencesRepository,
            logService: logService,
            statisticsService: statisticsService,
            platformIntegrationService: platformIntegrationService,
            sessionSettingsApplier: sessionSettingsApplier,
            preferences: initialPreferences
        )
    }

    func makePreferencesViewModel() -> PreferencesViewModel {
        PreferencesViewModel(
            repository: preferencesRepository,
            initialPreferences: initialPreferences
        )
    }
}

private extension AppDirectories {
    static func defaultDownloadsDirectoryOrTemporary() -> URL {
        (try? defaultDownloadsDirectory()) ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }
}
