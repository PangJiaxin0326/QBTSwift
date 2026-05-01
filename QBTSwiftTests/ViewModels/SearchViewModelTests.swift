import Foundation
import Testing
@testable import QBTSwift

@MainActor
struct SearchViewModelTests {
    @Test func searchLoadsPluginsRunsJobPersistsHistoryAndAddsSelectedResult() async throws {
        let suiteName = "QBTSwiftSearchViewModel-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let provider = StaticSearchProvider(
            plugin: SearchPlugin(id: "local", name: "Local", supportedCategories: [SearchCategory.all, "software"], isEnabled: true),
            results: [
                result(id: "slow", title: "Ubuntu Minimal ISO", seeders: 5),
                result(id: "fast", title: "Ubuntu Desktop ISO", seeders: 50),
                result(id: "other", title: "Fedora Workstation ISO", seeders: 100)
            ]
        )
        let repository = SearchRepository(userDefaults: defaults)
        let recorder = SearchResultRecorder()
        let viewModel = SearchViewModel(
            service: SearchService(providers: [provider]),
            repository: repository,
            onAddResultToTransfers: { searchResult, downloadSource in
                await recorder.record(searchResult, downloadSource: downloadSource)
            }
        )

        await viewModel.load()
        viewModel.query = "ubuntu"
        viewModel.selectedCategory = "software"
        await viewModel.startSearch()
        #expect(viewModel.statusMessage == "Search returned 2 results.")

        await viewModel.addSelectedResultToTransfers()

        let stored = await repository.load()
        let records = await recorder.records()

        #expect(viewModel.plugins.map(\.id) == ["local"])
        #expect(viewModel.compatibilitySummary == "Swift-native search")
        #expect(viewModel.jobs.count == 1)
        #expect(viewModel.selectedResult?.id == "fast")
        #expect(viewModel.statusMessage == "Added search result to transfers.")
        #expect(stored.history == ["ubuntu"])
        #expect(stored.jobs.first?.results.map(\.id) == ["fast", "slow"])
        #expect(records.map(\.result.id) == ["fast"])
        #expect(records.first?.downloadSource == .magnet("magnet:?xt=urn:btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb&dn=fast"))
    }

    @Test func loadSanitizesStaleAndNovaPluginSelection() async throws {
        let suiteName = "QBTSwiftSearchViewModel-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let restoredJob = SearchJobSnapshot(
            request: SearchRequest(query: "ubuntu", category: "software", pluginIDs: ["missing", "nova"]),
            status: .finished,
            createdAt: Date(timeIntervalSince1970: 100)
        )
        let repository = SearchRepository(userDefaults: defaults)
        await repository.save(SearchSessionSnapshot(history: ["ubuntu"], jobs: [restoredJob], selectedJobID: restoredJob.id))
        let viewModel = SearchViewModel(
            service: SearchService(
                providers: [
                    StaticSearchProvider(
                        plugin: SearchPlugin(id: "local", name: "Local", supportedCategories: [SearchCategory.all, "software"], isEnabled: true),
                        results: [result(id: "local", title: "Ubuntu Local", seeders: 10)]
                    ),
                    StaticSearchProvider(
                        plugin: SearchPlugin(
                            id: "nova",
                            name: "Nova",
                            supportedCategories: [SearchCategory.all, "software"],
                            isEnabled: true,
                            source: .novaPython
                        ),
                        results: [
                            SearchResult(
                                id: "nova",
                                title: "Ubuntu Nova",
                                sizeBytes: 1_000,
                                seeders: 100,
                                leechers: 0,
                                downloadURL: URL(string: "magnet:?xt=urn:btih:cccccccccccccccccccccccccccccccccccccccc&dn=nova")!,
                                pluginID: "nova"
                            )
                        ]
                    )
                ],
                compatibilityPolicy: .current
            ),
            repository: repository
        )

        await viewModel.load()

        #expect(viewModel.plugins.map(\.id) == ["local"])
        #expect(viewModel.selectedPluginIDs == ["local"])
        #expect(viewModel.selectedPluginSummary == "Local")
        #expect(viewModel.selectedCategory == "software")

        await viewModel.startSearch()

        #expect(viewModel.selectedPluginIDs == ["local"])
        #expect(viewModel.selectedJob?.request.pluginIDs == ["local"])
        #expect(viewModel.visibleResults.map(\.id) == ["local"])
    }

    @Test func loadSanitizesDisabledPluginSelectionToEnabledSwiftNativeFallback() async throws {
        let suiteName = "QBTSwiftSearchViewModel-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let restoredJob = SearchJobSnapshot(
            request: SearchRequest(query: "ubuntu", category: "software", pluginIDs: ["disabled"]),
            status: .finished,
            createdAt: Date(timeIntervalSince1970: 100)
        )
        let repository = SearchRepository(userDefaults: defaults)
        await repository.save(SearchSessionSnapshot(history: ["ubuntu"], jobs: [restoredJob], selectedJobID: restoredJob.id))
        let viewModel = SearchViewModel(
            service: SearchService(
                providers: [
                    StaticSearchProvider(
                        plugin: SearchPlugin(id: "disabled", name: "Disabled", supportedCategories: [SearchCategory.all, "software"], isEnabled: false),
                        results: [result(id: "disabled", title: "Ubuntu Disabled", seeders: 100)]
                    ),
                    StaticSearchProvider(
                        plugin: SearchPlugin(id: "local", name: "Local", supportedCategories: [SearchCategory.all, "software"], isEnabled: true),
                        results: [result(id: "local", title: "Ubuntu Local", seeders: 10)]
                    )
                ]
            ),
            repository: repository
        )

        await viewModel.load()

        #expect(viewModel.selectedPluginIDs == ["local"])
        #expect(viewModel.selectedPluginSummary == "Local")
        #expect(viewModel.selectedCategory == "software")

        await viewModel.startSearch()

        #expect(viewModel.selectedPluginIDs == ["local"])
        #expect(viewModel.selectedJob?.request.pluginIDs == ["local"])
        #expect(viewModel.visibleResults.map(\.id) == ["local"])
    }

    @Test func addSearchResultUsesMainWindowTorrentDefaultsAndDisplayName() async throws {
        var preferences = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        preferences.downloads.defaultCategory = "Linux"
        preferences.downloads.defaultTags = ["search", "iso"]
        preferences.downloads.startTransfersAfterAdding = false
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: FakeTorrentEngine(),
            preferences: preferences
        )
        let searchResult = SearchResult(
            id: "ubuntu-desktop",
            title: "Ubuntu Desktop Search Result",
            sizeBytes: 5_800_000_000,
            seeders: 240,
            leechers: 18,
            downloadURL: URL(string: "magnet:?xt=urn:btih:dddddddddddddddddddddddddddddddddddddddd&dn=Ignored%20Magnet%20Name")!,
            pluginID: "local",
            pluginName: "Local"
        )

        try await viewModel.addSearchResultToTransfers(searchResult)

        let added = try #require(viewModel.torrents.first)
        #expect(added.name == "Ubuntu Desktop Search Result")
        #expect(added.savePath == "/Downloads")
        #expect(added.category == "Linux")
        #expect(added.tags == ["iso", "search"])
        #expect(added.state == .stoppedDownloading)
        #expect(viewModel.selectedSection == .transfers)
        #expect(viewModel.transferActionStatusMessage == "Added search result to transfers.")
    }

    @Test func categoriesFollowSelectedEnabledPlugins() async throws {
        let viewModel = SearchViewModel(
            service: SearchService(
                providers: [
                    StaticSearchProvider(
                        plugin: SearchPlugin(id: "audio", name: "Audio", supportedCategories: [SearchCategory.all, "audio"], isEnabled: true),
                        results: []
                    ),
                    StaticSearchProvider(
                        plugin: SearchPlugin(id: "video", name: "Video", supportedCategories: [SearchCategory.all, "video"], isEnabled: true),
                        results: []
                    ),
                    StaticSearchProvider(
                        plugin: SearchPlugin(id: "disabled", name: "Disabled", supportedCategories: [SearchCategory.all, "books"], isEnabled: false),
                        results: []
                    )
                ]
            )
        )

        await viewModel.load()
        #expect(viewModel.categories == [SearchCategory.all, "audio", "video"])

        viewModel.selectedCategory = "audio"
        viewModel.togglePlugin("audio")

        #expect(viewModel.selectedPluginIDs == ["video"])
        #expect(viewModel.categories == [SearchCategory.all, "video"])
        #expect(viewModel.selectedCategory == SearchCategory.all)
    }

    @Test func numericFilterTextRejectsHugeNegativeAndNonNumericMiBWithoutCrashing() async throws {
        let viewModel = SearchViewModel(
            service: SearchService(
                providers: [
                    StaticSearchProvider(
                        plugin: SearchPlugin(id: "local", name: "Local", isEnabled: true),
                        results: [
                            result(id: "ubuntu", title: "Ubuntu ISO", seeders: 10)
                        ]
                    )
                ]
            )
        )

        await viewModel.load()
        viewModel.query = "ubuntu"
        await viewModel.startSearch()

        viewModel.minimumSizeMiBText = "9000000000000"
        viewModel.maximumSizeMiBText = "-5"
        #expect(viewModel.visibleResults.map(\.id) == ["ubuntu"])

        viewModel.minimumSizeMiBText = "not a number"
        viewModel.maximumSizeMiBText = "also no"
        #expect(viewModel.visibleResults.map(\.id) == ["ubuntu"])
    }

    @Test func runningAndCancelledJobsAreVisibleImmediately() async throws {
        let viewModel = SearchViewModel(
            service: SearchService(
                providers: [
                    DelayedSearchProvider(
                        plugin: SearchPlugin(id: "slow", name: "Slow", isEnabled: true),
                        delayNanoseconds: 5_000_000_000,
                        results: [result(id: "ubuntu", title: "Ubuntu ISO", seeders: 10)]
                    )
                ]
            )
        )

        await viewModel.load()
        viewModel.query = "ubuntu"
        let task = Task {
            await viewModel.startSearch()
        }
        await Task.yield()

        #expect(viewModel.selectedJob?.status == .running)
        #expect(viewModel.visibleResults.isEmpty)

        viewModel.stopSearch()
        await task.value

        #expect(viewModel.selectedJob?.status == .cancelled)
        #expect(viewModel.visibleResults.isEmpty)
        #expect(viewModel.statusMessage == "Search cancelled.")
    }
}

private actor SearchResultRecorder {
    private var recordedResults: [(result: SearchResult, downloadSource: SearchDownloadSource)] = []

    func record(_ result: SearchResult, downloadSource: SearchDownloadSource) {
        recordedResults.append((result: result, downloadSource: downloadSource))
    }

    func records() -> [(result: SearchResult, downloadSource: SearchDownloadSource)] {
        recordedResults
    }
}

private func result(id: String, title: String, seeders: Int) -> SearchResult {
    SearchResult(
        id: id,
        title: title,
        sizeBytes: 1_000,
        seeders: seeders,
        leechers: 0,
        downloadURL: URL(string: "magnet:?xt=urn:btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb&dn=\(id)")!,
        pluginID: "local"
    )
}

private struct DelayedSearchProvider: SearchProviding {
    var plugin: SearchPlugin
    var delayNanoseconds: UInt64
    var results: [SearchResult]

    func search(request: SearchRequest) async throws -> [SearchResult] {
        try await Task.sleep(nanoseconds: delayNanoseconds)
        return results
    }
}
