import Foundation
import Testing
@testable import QBTSwift

struct SearchResultFilterTests {
    @Test func textRangeAndSortFiltersMatchQBittorrentSearchTableBehavior() {
        let results = [
            searchResult(id: "unknown", title: "Ubuntu Mystery ISO", sizeBytes: -1, seeders: -1, leechers: -1),
            searchResult(id: "slow", title: "Ubuntu Minimal ISO", sizeBytes: 1_400_000_000, seeders: 8, leechers: 2),
            searchResult(id: "fast", title: "Ubuntu Desktop ISO", sizeBytes: 5_800_000_000, seeders: 200, leechers: 18),
            searchResult(id: "other", title: "Fedora Workstation ISO", sizeBytes: 2_300_000_000, seeders: 120, leechers: 10)
        ]

        let exactPhrase = SearchResultFilter(text: #""Ubuntu Desktop""#).apply(to: results)
        let sized = SearchResultFilter(
            text: "ubuntu iso",
            minimumSizeBytes: 1_000_000_000,
            maximumSizeBytes: 2_000_000_000,
            minimumSeeders: 5,
            maximumSeeders: 20
        ).apply(to: results)
        let whitespaceSeparated = SearchResultFilter(text: "ubuntu\tminimal\niso").apply(to: results)
        let seedAscending = SearchResultFilter().apply(to: results, sort: .seeders, ascending: true)
        let sizeDescending = SearchResultFilter().apply(to: results, sort: .size, ascending: false)

        #expect(exactPhrase.map(\.id) == ["fast"])
        #expect(sized.map(\.id) == ["slow"])
        #expect(whitespaceSeparated.map(\.id) == ["slow"])
        #expect(seedAscending.map(\.id) == ["slow", "other", "fast", "unknown"])
        #expect(sizeDescending.map(\.id) == ["fast", "other", "slow", "unknown"])
    }
}

struct SearchServiceTests {
    @Test func defaultLiveUsesCurrentPolicyAndOnlyExposesSwiftNativeProviders() async throws {
        let service = SearchService.defaultLive(policy: .current)
        let policy = await service.policy()
        let plugins = await service.plugins()

        #expect(policy == .current)
        #expect(plugins.isEmpty == false)
        #expect(plugins.allSatisfy { $0.source == .swiftNative })
    }

    @Test func jobUsesEnabledPluginsCategoriesAndRecordsSessionHistory() async throws {
        let linuxProvider = StaticSearchProvider(
            plugin: SearchPlugin(id: "linux", name: "Linux", supportedCategories: [SearchCategory.all, "software"], isEnabled: true),
            results: [
                searchResult(id: "fast", title: "Ubuntu Desktop ISO", seeders: 50, pluginID: "linux", pluginName: ""),
                searchResult(id: "slow", title: "Ubuntu Minimal ISO", seeders: 5, pluginID: "linux", pluginName: "")
            ]
        )
        let disabledProvider = StaticSearchProvider(
            plugin: SearchPlugin(id: "disabled", name: "Disabled", supportedCategories: ["software"], isEnabled: false),
            results: [
                searchResult(id: "disabled", title: "Ubuntu Disabled ISO", seeders: 500, pluginID: "disabled")
            ]
        )
        let videoProvider = StaticSearchProvider(
            plugin: SearchPlugin(id: "video", name: "Video", supportedCategories: ["video"], isEnabled: true),
            results: [
                searchResult(id: "video", title: "Ubuntu Video", seeders: 400, pluginID: "video")
            ]
        )
        let service = SearchService(
            providers: [linuxProvider, disabledProvider, videoProvider],
            now: { Date(timeIntervalSince1970: 100) }
        )

        let job = await service.startSearch(
            SearchRequest(
                query: " ubuntu ",
                category: "software",
                pluginIDs: ["linux", "disabled", "video"]
            )
        )
        let snapshot = await service.sessionSnapshot(selectedJobID: job.id)

        #expect(job.status == .finished)
        #expect(job.request.query == "ubuntu")
        #expect(job.results.map(\.id) == ["fast", "slow"])
        #expect(job.results.map(\.pluginName) == ["Linux", "Linux"])
        #expect(await service.recentQueries() == ["ubuntu"])
        #expect(snapshot.history == ["ubuntu"])
        #expect(snapshot.jobs.map(\.id) == [job.id])
        #expect(snapshot.selectedJobID == job.id)
    }

    @Test func jobStampsProviderIdentityOnReturnedResults() async throws {
        let provider = StaticSearchProvider(
            plugin: SearchPlugin(id: "provider", name: "Provider", isEnabled: true),
            results: [
                searchResult(id: "stale", title: "Ubuntu Stale", pluginID: "stale", pluginName: "")
            ]
        )
        let service = SearchService(providers: [provider])

        let job = await service.startSearch(SearchRequest(query: "ubuntu"))
        let result = try #require(job.results.first)
        let source = try await service.resolveDownload(for: result)

        #expect(result.pluginID == "provider")
        #expect(result.pluginName == "Provider")
        #expect(source == .magnet(result.downloadURL.absoluteString))
    }

    @Test func failedProvidersOnlyFailTheJobWhenEverySelectedProviderFails() async throws {
        let successfulProvider = StaticSearchProvider(
            plugin: SearchPlugin(id: "ok", name: "OK", isEnabled: true),
            results: [searchResult(id: "ok", title: "Ubuntu OK", seeders: 10, pluginID: "ok")]
        )
        let failingProvider = ThrowingSearchProvider(pluginID: "fail")
        let partialService = SearchService(providers: [successfulProvider, failingProvider])
        let failedService = SearchService(providers: [failingProvider])

        let partialJob = await partialService.startSearch(SearchRequest(query: "ubuntu"))
        let failedJob = await failedService.startSearch(SearchRequest(query: "ubuntu"))

        #expect(partialJob.status == .finished)
        #expect(partialJob.results.map(\.id) == ["ok"])
        #expect(failedJob.status == .failed)
        #expect(failedJob.errorMessage == SearchServiceError.failed("Provider failed.").localizedDescription)
    }

    @Test func searchQueryThrowsCancellationErrorWhenJobIsCancelled() async throws {
        let probe = CancellableSearchProbe()
        let service = SearchService(
            providers: [
                CancellableSearchProvider(
                    plugin: SearchPlugin(id: "slow", name: "Slow", isEnabled: true),
                    probe: probe
                )
            ]
        )
        let task = Task {
            try await service.search(query: "ubuntu")
        }

        await probe.waitUntilStarted()
        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
        #expect(await service.sessionSnapshot().jobs.first?.status == .cancelled)
    }

    @Test func cancellationBeforeNextProviderSkipsRemainingProviders() async throws {
        let probe = SequentialCancellationProbe()
        let service = SearchService(
            providers: [
                ReleaseGatedSearchProvider(
                    plugin: SearchPlugin(id: "first", name: "First", isEnabled: true),
                    probe: probe
                ),
                InvocationRecordingSearchProvider(
                    plugin: SearchPlugin(id: "second", name: "Second", isEnabled: true),
                    probe: probe
                )
            ]
        )
        let task = Task {
            await service.startSearch(SearchRequest(query: "ubuntu"))
        }

        await probe.waitUntilFirstProviderStarted()
        task.cancel()
        await probe.releaseFirstProvider()
        let job = await task.value

        #expect(job.status == .cancelled)
        #expect(await probe.wasSecondProviderInvoked() == false)
    }

    @Test func categoryWithoutEnabledProvidersFailsWithUserFacingMessage() async throws {
        let service = SearchService(
            providers: [
                StaticSearchProvider(
                    plugin: SearchPlugin(id: "music", name: "Music", supportedCategories: ["audio"], isEnabled: true),
                    results: [searchResult(id: "song", title: "Ubuntu Song", pluginID: "music")]
                )
            ]
        )

        let job = await service.startSearch(SearchRequest(query: "ubuntu", category: "software"))

        #expect(job.status == .failed)
        #expect(job.errorMessage == SearchServiceError.noEnabledPlugins.localizedDescription)
    }

    @Test func externalProvidersAreDeniedByCurrentPolicy() async throws {
        let externalProvider = StaticSearchProvider(
            plugin: SearchPlugin(
                id: "external",
                name: "External",
                supportedCategories: [SearchCategory.all, "software"],
                isEnabled: true,
                source: .external
            ),
            results: [searchResult(id: "external", title: "Ubuntu External", pluginID: "external")]
        )
        let service = SearchService(providers: [externalProvider], compatibilityPolicy: .current)

        let job = await service.startSearch(SearchRequest(query: "ubuntu"))

        #expect(await service.plugins().isEmpty)
        #expect(job.status == .failed)
        #expect(job.errorMessage == SearchServiceError.noEnabledPlugins.localizedDescription)
        await #expect(throws: SearchServiceError.pluginUnavailable("external")) {
            try await service.resolveDownload(for: searchResult(id: "external", title: "Ubuntu External", pluginID: "external"))
        }
    }

    @Test func policyDisabledNovaProvidersAreNotListedOrUsed() async throws {
        let novaProvider = StaticSearchProvider(
            plugin: SearchPlugin(
                id: "nova",
                name: "Nova",
                supportedCategories: [SearchCategory.all, "software"],
                isEnabled: true,
                source: .novaPython
            ),
            results: [searchResult(id: "nova", title: "Ubuntu Nova", pluginID: "nova")]
        )
        let service = SearchService(providers: [novaProvider], compatibilityPolicy: .current)

        let job = await service.startSearch(SearchRequest(query: "ubuntu"))

        #expect(await service.plugins().isEmpty)
        #expect(job.status == .failed)
        #expect(job.errorMessage == SearchServiceError.noEnabledPlugins.localizedDescription)
        await #expect(throws: SearchServiceError.pluginUnavailable("nova")) {
            try await service.resolveDownload(for: searchResult(id: "nova", title: "Ubuntu Nova", pluginID: "nova"))
        }
    }

    @Test func providersResolveSearchDownloadSourcesBeforeAddFlow() async throws {
        let magnetResult = searchResult(
            id: "magnet",
            title: "Ubuntu Magnet",
            downloadURL: URL(string: "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&dn=Ubuntu")!
        )
        let remoteResult = searchResult(
            id: "remote",
            title: "Ubuntu Remote",
            downloadURL: URL(string: "https://example.invalid/ubuntu.torrent")!
        )
        let fileResult = searchResult(
            id: "file",
            title: "Ubuntu File",
            downloadURL: URL(fileURLWithPath: "/tmp/ubuntu.torrent")
        )
        let service = SearchService(
            providers: [
                StaticSearchProvider(
                    plugin: SearchPlugin(id: "local", name: "Local", isEnabled: true),
                    results: [magnetResult, remoteResult, fileResult]
                )
            ]
        )

        let magnetSource = try await service.resolveDownload(for: magnetResult)
        let remoteSource = try await service.resolveDownload(for: remoteResult)
        let fileSource = try await service.resolveDownload(for: fileResult)

        #expect(magnetSource == .magnet("magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&dn=Ubuntu"))
        #expect(remoteSource == .remoteURL(URL(string: "https://example.invalid/ubuntu.torrent")!))
        #expect(fileSource == .torrentFile(URL(fileURLWithPath: "/tmp/ubuntu.torrent")))
    }

    @Test func eventStreamUsesSameJobIDForStartedAndTerminalEvents() async throws {
        let service = SearchService(
            providers: [
                StaticSearchProvider(
                    plugin: SearchPlugin(id: "local", name: "Local", isEnabled: true),
                    results: [searchResult(id: "ubuntu", title: "Ubuntu ISO")]
                )
            ]
        )

        let stream = await service.events(for: SearchRequest(query: "ubuntu"))
        var events: [SearchJobEvent] = []
        for await event in stream {
            events.append(event)
        }

        let started = try #require(events.first)
        let finished = try #require(events.last)
        #expect(started.jobID == finished.jobID)
        #expect(started.jobID != nil)
    }
}

@MainActor
struct SearchRepositoryTests {
    @Test func persistedSessionRoundTripsThroughUserDefaultsStore() async throws {
        let suiteName = "QBTSwiftSearch-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
        }
        let job = SearchJobSnapshot(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            request: SearchRequest(query: "ubuntu", category: "software", pluginIDs: ["local"]),
            status: .finished,
            createdAt: Date(timeIntervalSince1970: 100),
            completedAt: Date(timeIntervalSince1970: 101),
            results: [searchResult(id: "fast", title: "Ubuntu Desktop ISO")]
        )
        let snapshot = SearchSessionSnapshot(history: ["ubuntu"], jobs: [job], selectedJobID: job.id)
        let repository = SearchRepository(userDefaults: defaults)

        await repository.save(snapshot)
        let restored = await SearchRepository(userDefaults: defaults).load()
        let reset = await repository.reset()

        #expect(restored == snapshot)
        #expect(reset == .empty)
        #expect(await repository.load() == .empty)
    }
}

private struct ThrowingSearchProvider: SearchProviding {
    var plugin: SearchPlugin

    init(pluginID: String) {
        plugin = SearchPlugin(id: pluginID, name: pluginID.capitalized, isEnabled: true)
    }

    func search(request: SearchRequest) async throws -> [SearchResult] {
        throw SearchServiceError.failed("Provider failed.")
    }
}

private struct CancellableSearchProvider: SearchProviding {
    var plugin: SearchPlugin
    var probe: CancellableSearchProbe

    func search(request: SearchRequest) async throws -> [SearchResult] {
        await probe.markStarted()
        try await Task.sleep(nanoseconds: 5_000_000_000)
        return [searchResult(id: "slow", title: "Ubuntu Slow", pluginID: plugin.id)]
    }
}

private struct ReleaseGatedSearchProvider: SearchProviding {
    var plugin: SearchPlugin
    var probe: SequentialCancellationProbe

    func search(request: SearchRequest) async throws -> [SearchResult] {
        await probe.markFirstProviderStartedAndWaitForRelease()
        return [searchResult(id: "first", title: "Ubuntu First", pluginID: plugin.id)]
    }
}

private struct InvocationRecordingSearchProvider: SearchProviding {
    var plugin: SearchPlugin
    var probe: SequentialCancellationProbe

    func search(request: SearchRequest) async throws -> [SearchResult] {
        await probe.markSecondProviderInvoked()
        return [searchResult(id: "second", title: "Ubuntu Second", pluginID: plugin.id)]
    }
}

private actor CancellableSearchProbe {
    private var isStarted = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func markStarted() {
        isStarted = true
        for waiter in waiters {
            waiter.resume()
        }
        waiters.removeAll()
    }

    func waitUntilStarted() async {
        if isStarted {
            return
        }

        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }
}

private actor SequentialCancellationProbe {
    private var isFirstProviderStarted = false
    private var isFirstProviderReleased = false
    private var isSecondProviderInvoked = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    func markFirstProviderStartedAndWaitForRelease() async {
        isFirstProviderStarted = true
        for waiter in startWaiters {
            waiter.resume()
        }
        startWaiters.removeAll()

        guard isFirstProviderReleased == false else {
            return
        }

        await withCheckedContinuation { continuation in
            releaseWaiters.append(continuation)
        }
    }

    func waitUntilFirstProviderStarted() async {
        if isFirstProviderStarted {
            return
        }

        await withCheckedContinuation { continuation in
            startWaiters.append(continuation)
        }
    }

    func releaseFirstProvider() {
        isFirstProviderReleased = true
        for waiter in releaseWaiters {
            waiter.resume()
        }
        releaseWaiters.removeAll()
    }

    func markSecondProviderInvoked() {
        isSecondProviderInvoked = true
    }

    func wasSecondProviderInvoked() -> Bool {
        isSecondProviderInvoked
    }
}

private func searchResult(
    id: String,
    title: String,
    sizeBytes: Int64 = 1_000,
    seeders: Int = 1,
    leechers: Int = 0,
    pluginID: String = "local",
    pluginName: String = "Local",
    downloadURL: URL? = nil
) -> SearchResult {
    SearchResult(
        id: id,
        title: title,
        sizeBytes: sizeBytes,
        seeders: seeders,
        leechers: leechers,
        downloadURL: downloadURL ?? URL(string: "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&dn=\(id)")!,
        pluginID: pluginID,
        pluginName: pluginName
    )
}

private extension SearchJobEvent {
    var jobID: SearchJobSnapshot.ID? {
        switch self {
        case let .started(job), let .finished(job), let .failed(job), let .cancelled(job):
            job.id
        }
    }
}
