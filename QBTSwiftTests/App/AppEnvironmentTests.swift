import Testing
@testable import QBTSwift

@MainActor
struct AppEnvironmentTests {
    @Test func liveEnvironmentStartsWithEmptyLibrary() {
        let viewModel = AppEnvironment.live.makeMainWindowViewModel()

        #expect(viewModel.hasTorrents == false)
        #expect(viewModel.summary == .empty)
        #expect(viewModel.sidebarFilters.first?.count == 0)
    }

    @Test func previewEnvironmentProvidesFixtureTorrents() {
        let viewModel = AppEnvironment.preview.makeMainWindowViewModel()

        #expect(viewModel.hasTorrents)
        #expect(viewModel.summary.torrentCount == 2)
        #expect(viewModel.sidebarFilters.first?.count == 2)
    }

    @Test func liveEnvironmentUsesSwiftNativeSearchPolicy() async {
        let viewModel = AppEnvironment.live.makeMainWindowViewModel()

        await viewModel.searchViewModel.load()

        #expect(viewModel.searchViewModel.compatibilityPolicy == .current)
        #expect(viewModel.searchViewModel.compatibilitySummary == "Swift-native search")
        #expect(viewModel.searchViewModel.plugins.isEmpty == false)
        #expect(viewModel.searchViewModel.plugins.allSatisfy { $0.source == .swiftNative })
    }

    @Test func environmentWiresLogsAndStatisticsViewModelToSharedServices() async {
        let logService = AppLogService()
        let statisticsService = SessionStatisticsService()
        let environment = AppEnvironment(
            torrentListService: InMemoryTorrentListService(snapshots: TorrentSnapshot.previewTorrents),
            persistenceConfiguration: .inMemory,
            torrentEngine: FakeTorrentEngine(),
            networkDownloader: NetworkDownloadService(),
            watchedFolderService: WatchedTorrentFolderService(),
            rssRepository: RSSRepository(),
            rssRefreshService: RSSFeedRefreshService(downloader: NetworkDownloadService()),
            searchService: .defaultLive(),
            searchRepository: SearchRepository(),
            preferencesRepository: PreferencesRepository(),
            logService: logService,
            statisticsService: statisticsService,
            platformIntegrationService: MacOSPlatformIntegrationService(),
            sessionSettingsApplier: NoopTorrentSessionSettingsApplier(),
            initialPreferences: AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        )
        let viewModel = environment.makeMainWindowViewModel()

        _ = await logService.append("Diagnostics ready", level: .notice, subsystem: "App")
        await statisticsService.record(summary: viewModel.summary, at: .now)
        await viewModel.logsAndStatisticsViewModel.refresh(summary: viewModel.summary)

        #expect(viewModel.logsAndStatisticsViewModel.logEntries.contains { entry in
            entry.level == .notice
                && entry.subsystem == "App"
                && entry.message == "Diagnostics ready"
        })
        #expect(viewModel.logsAndStatisticsViewModel.statisticsSnapshot.summary == viewModel.summary)
    }

    @Test func environmentWiresMacOSPlatformIntegrationService() async {
        let platformIntegrationService = MacOSPlatformIntegrationService()
        let environment = AppEnvironment(
            torrentListService: InMemoryTorrentListService(snapshots: TorrentSnapshot.previewTorrents),
            persistenceConfiguration: .inMemory,
            torrentEngine: FakeTorrentEngine(),
            networkDownloader: NetworkDownloadService(),
            watchedFolderService: WatchedTorrentFolderService(),
            rssRepository: RSSRepository(),
            rssRefreshService: RSSFeedRefreshService(downloader: NetworkDownloadService()),
            searchService: .defaultLive(),
            searchRepository: SearchRepository(),
            preferencesRepository: PreferencesRepository(),
            logService: AppLogService(),
            statisticsService: SessionStatisticsService(),
            platformIntegrationService: platformIntegrationService,
            sessionSettingsApplier: NoopTorrentSessionSettingsApplier(),
            initialPreferences: AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        )
        let viewModel = environment.makeMainWindowViewModel()

        await viewModel.applyMacOSPlatformIntegration()

        #expect(await platformIntegrationService.dockBadge.title == "\(TransferFormatters.rate(viewModel.summary.downloadRateBytesPerSecond)) / \(TransferFormatters.rate(viewModel.summary.uploadRateBytesPerSecond))")
    }
}
