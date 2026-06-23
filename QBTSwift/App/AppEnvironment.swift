import Foundation
import TorrentKit

@MainActor
struct AppEnvironment {
    let torrentListService: any TorrentListServicing
    let persistenceConfiguration: PersistenceConfiguration
    let torrentEngine: any TorrentEngineServicing
    let networkDownloader: any NetworkDownloading
    let watchedFolderService: WatchedTorrentFolderService
    let preferencesRepository: PreferencesRepository
    let logService: AppLogService
    let platformIntegrationService: any MacOSPlatformIntegrating
    let sessionSettingsApplier: any TorrentSessionSettingsApplying
    let initialPreferences: AppPreferences

    static let live: AppEnvironment = {
        let torrentEngine = TorrentKitTorrentEngine(configuration: .default)
        let platformRuntime: any MacOSPlatformRuntimeAdapting = {
            #if os(macOS)
            LiveMacOSPlatformRuntimeAdapter()
            #else
            LiveIOSPlatformRuntimeAdapter()
            #endif
        }()
        return AppEnvironment(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            persistenceConfiguration: .appDefault,
            torrentEngine: torrentEngine,
            networkDownloader: NetworkDownloadService(),
            watchedFolderService: WatchedTorrentFolderService(),
            preferencesRepository: PreferencesRepository(userDefaults: .standard),
            logService: AppLogService(),
            platformIntegrationService: MacOSPlatformIntegrationService(runtime: platformRuntime),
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
        preferencesRepository: PreferencesRepository(),
        logService: AppLogService(),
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
            downloadRecordStore: downloadRecordStore,
            downloadsDirectoryProvider: AppDirectories.defaultDownloadsDirectory,
            preferencesRepository: preferencesRepository,
            logService: logService,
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
