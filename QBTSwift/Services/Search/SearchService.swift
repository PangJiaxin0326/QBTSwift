import Foundation

enum SearchPluginSource: String, Codable, Equatable, Sendable {
    case swiftNative
    case novaPython
    case external

    var runtime: SearchProviderRuntime? {
        switch self {
        case .swiftNative:
            .swiftNative
        case .novaPython:
            .novaPython
        case .external:
            nil
        }
    }
}

struct SearchPlugin: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var version: String
    var siteURL: URL?
    var supportedCategories: [String]
    var isEnabled: Bool
    var source: SearchPluginSource

    init(
        id: String,
        name: String,
        version: String = "",
        siteURL: URL? = nil,
        supportedCategories: [String] = ["all"],
        isEnabled: Bool,
        source: SearchPluginSource = .swiftNative
    ) {
        self.id = id
        self.name = name
        self.version = version
        self.siteURL = siteURL
        self.supportedCategories = supportedCategories
        self.isEnabled = isEnabled
        self.source = source
    }
}

struct SearchResult: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: String
    var title: String
    var sizeBytes: Int64
    var seeders: Int
    var leechers: Int
    var downloadURL: URL
    var pluginID: String
    var pluginName: String
    var siteURL: URL?
    var descriptionURL: URL?
    var publishedAt: Date?

    init(
        id: String,
        title: String,
        sizeBytes: Int64,
        seeders: Int,
        leechers: Int,
        downloadURL: URL,
        pluginID: String,
        pluginName: String = "",
        siteURL: URL? = nil,
        descriptionURL: URL? = nil,
        publishedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.sizeBytes = sizeBytes
        self.seeders = seeders
        self.leechers = leechers
        self.downloadURL = downloadURL
        self.pluginID = pluginID
        self.pluginName = pluginName
        self.siteURL = siteURL
        self.descriptionURL = descriptionURL
        self.publishedAt = publishedAt
    }
}

struct SearchRequest: Codable, Equatable, Sendable {
    var query: String
    var category: String
    var pluginIDs: Set<SearchPlugin.ID>

    init(query: String, category: String = SearchCategory.all, pluginIDs: Set<SearchPlugin.ID> = []) {
        self.query = query
        self.category = category
        self.pluginIDs = pluginIDs
    }

    var normalizedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum SearchCategory {
    static let all = "all"
}

enum SearchJobStatus: String, Codable, Equatable, Sendable {
    case queued
    case running
    case finished
    case failed
    case cancelled
}

struct SearchJobSnapshot: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var request: SearchRequest
    var status: SearchJobStatus
    var createdAt: Date
    var completedAt: Date?
    var results: [SearchResult]
    var errorMessage: String?

    init(
        id: UUID = UUID(),
        request: SearchRequest,
        status: SearchJobStatus = .queued,
        createdAt: Date = Date(),
        completedAt: Date? = nil,
        results: [SearchResult] = [],
        errorMessage: String? = nil
    ) {
        self.id = id
        self.request = request
        self.status = status
        self.createdAt = createdAt
        self.completedAt = completedAt
        self.results = results
        self.errorMessage = errorMessage
    }
}

struct SearchSessionSnapshot: Codable, Equatable, Sendable {
    var history: [String]
    var jobs: [SearchJobSnapshot]
    var selectedJobID: SearchJobSnapshot.ID?

    static let empty = SearchSessionSnapshot(history: [], jobs: [], selectedJobID: nil)
}

enum SearchDownloadSource: Codable, Equatable, Sendable {
    case magnet(String)
    case remoteURL(URL)
    case torrentFile(URL)

    init(url: URL) {
        if url.scheme?.localizedCaseInsensitiveCompare("magnet") == .orderedSame {
            self = .magnet(url.absoluteString)
        } else if url.isFileURL {
            self = .torrentFile(url)
        } else {
            self = .remoteURL(url)
        }
    }
}

enum SearchJobEvent: Equatable, Sendable {
    case started(SearchJobSnapshot)
    case finished(SearchJobSnapshot)
    case failed(SearchJobSnapshot)
    case cancelled(SearchJobSnapshot)
}

enum SearchServiceError: Error, Equatable, LocalizedError, Sendable {
    case noEnabledPlugins
    case pluginUnavailable(String)
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .noEnabledPlugins:
            "No enabled search plugins are available."
        case let .pluginUnavailable(pluginID):
            "The search plugin \"\(pluginID)\" is not available under the current compatibility policy."
        case let .failed(message):
            message
        }
    }
}

enum SearchResultSort: String, CaseIterable, Codable, Identifiable, Sendable {
    case relevance
    case title
    case size
    case seeders
    case leechers
    case plugin
    case published

    var id: String { rawValue }

    var title: String {
        switch self {
        case .relevance:
            "Relevance"
        case .title:
            "Name"
        case .size:
            "Size"
        case .seeders:
            "Seeders"
        case .leechers:
            "Leechers"
        case .plugin:
            "Plugin"
        case .published:
            "Published"
        }
    }
}

struct SearchResultFilter: Equatable, Sendable {
    var text = ""
    var minimumSizeBytes: Int64?
    var maximumSizeBytes: Int64?
    var minimumSeeders: Int?
    var maximumSeeders: Int?
    var minimumLeechers: Int?
    var maximumLeechers: Int?

    func apply(
        to results: [SearchResult],
        sort: SearchResultSort = .relevance,
        ascending: Bool = false
    ) -> [SearchResult] {
        results
            .filter(matches)
            .sorted { lhs, rhs in
                comparison(lhs, rhs, sort: sort, ascending: ascending)
            }
    }

    private func matches(_ result: SearchResult) -> Bool {
        if matchesText(result.title) == false {
            return false
        }

        if let minimumSizeBytes, result.sizeBytes < minimumSizeBytes {
            return false
        }

        if let maximumSizeBytes, result.sizeBytes > maximumSizeBytes {
            return false
        }

        if let minimumSeeders, result.seeders >= 0, result.seeders < minimumSeeders {
            return false
        }

        if let maximumSeeders, result.seeders >= 0, result.seeders > maximumSeeders {
            return false
        }

        if let minimumLeechers, result.leechers >= 0, result.leechers < minimumLeechers {
            return false
        }

        if let maximumLeechers, result.leechers >= 0, result.leechers > maximumLeechers {
            return false
        }

        return true
    }

    private func matchesText(_ title: String) -> Bool {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedText.isEmpty == false else {
            return true
        }

        let words: [String]
        if trimmedText.count > 2, trimmedText.hasPrefix("\""), trimmedText.hasSuffix("\"") {
            words = [String(trimmedText.dropFirst().dropLast())]
        } else {
            words = trimmedText.split(whereSeparator: \.isWhitespace).map(String.init)
        }

        return words.allSatisfy { title.localizedCaseInsensitiveContains($0) }
    }

    private func comparison(_ lhs: SearchResult, _ rhs: SearchResult, sort: SearchResultSort, ascending: Bool) -> Bool {
        let result: ComparisonResult
        switch sort {
        case .relevance, .seeders:
            result = compareNumbers(lhs.seeders, rhs.seeders, ascending: ascending)
        case .title:
            result = compareStrings(lhs.title, rhs.title, ascending: ascending)
        case .size:
            result = compareNumbers(lhs.sizeBytes, rhs.sizeBytes, ascending: ascending)
        case .leechers:
            result = compareNumbers(lhs.leechers, rhs.leechers, ascending: ascending)
        case .plugin:
            result = compareStrings(lhs.pluginName, rhs.pluginName, ascending: ascending)
        case .published:
            result = compareDates(lhs.publishedAt, rhs.publishedAt, ascending: ascending)
        }

        if result == .orderedSame {
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }

        return result == .orderedAscending
    }

    private func compareStrings(_ lhs: String, _ rhs: String, ascending: Bool) -> ComparisonResult {
        let result = lhs.localizedStandardCompare(rhs)
        guard result != .orderedSame else {
            return .orderedSame
        }

        if ascending {
            return result
        }

        return result == .orderedAscending ? .orderedDescending : .orderedAscending
    }

    private func compareNumbers<T: BinaryInteger>(_ lhs: T, _ rhs: T, ascending: Bool) -> ComparisonResult {
        let lhsIsUnknown = lhs < 0
        let rhsIsUnknown = rhs < 0
        if lhsIsUnknown || rhsIsUnknown {
            if lhsIsUnknown == rhsIsUnknown { return .orderedSame }
            return lhsIsUnknown ? .orderedDescending : .orderedAscending
        }

        if lhs == rhs { return .orderedSame }
        if ascending {
            return lhs < rhs ? .orderedAscending : .orderedDescending
        }
        return lhs > rhs ? .orderedAscending : .orderedDescending
    }

    private func compareDates(_ lhs: Date?, _ rhs: Date?, ascending: Bool) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil):
            return .orderedSame
        case (nil, _):
            return .orderedDescending
        case (_, nil):
            return .orderedAscending
        case let (lhs?, rhs?):
            if lhs == rhs { return .orderedSame }
            if ascending {
                return lhs < rhs ? .orderedAscending : .orderedDescending
            }
            return lhs > rhs ? .orderedAscending : .orderedDescending
        }
    }
}

protocol SearchProviding: Sendable {
    var plugin: SearchPlugin { get }
    func search(request: SearchRequest) async throws -> [SearchResult]
    func resolveDownload(for result: SearchResult) async throws -> SearchDownloadSource
}

extension SearchProviding {
    func resolveDownload(for result: SearchResult) async throws -> SearchDownloadSource {
        SearchDownloadSource(url: result.downloadURL)
    }
}

actor SearchService {
    private var providers: [any SearchProviding]
    private var history: [String]
    private var jobs: [SearchJobSnapshot]
    private let compatibilityPolicy: SearchCompatibilityPolicy
    private let historyLimit: Int
    private let now: @Sendable () -> Date

    init(
        providers: [any SearchProviding],
        compatibilityPolicy: SearchCompatibilityPolicy = .current,
        history: [String] = [],
        jobs: [SearchJobSnapshot] = [],
        historyLimit: Int = 50,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.providers = providers
        self.history = Array(history.prefix(max(0, historyLimit)))
        self.jobs = jobs.sorted { $0.createdAt > $1.createdAt }
        self.compatibilityPolicy = compatibilityPolicy
        self.historyLimit = max(0, historyLimit)
        self.now = now
    }

    static func defaultLive(policy: SearchCompatibilityPolicy = .current) -> SearchService {
        SearchService(providers: [StaticSearchProvider.sample], compatibilityPolicy: policy)
    }

    func plugins() -> [SearchPlugin] {
        providers
            .map(\.plugin)
            .filter(isRuntimeAllowed)
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func policy() -> SearchCompatibilityPolicy {
        compatibilityPolicy
    }

    func startSearch(_ request: SearchRequest, id: SearchJobSnapshot.ID = UUID()) async -> SearchJobSnapshot {
        let normalizedRequest = SearchRequest(
            query: request.normalizedQuery,
            category: request.category,
            pluginIDs: request.pluginIDs
        )
        var job = SearchJobSnapshot(id: id, request: normalizedRequest, status: .running, createdAt: now())
        jobs.insert(job, at: 0)

        guard normalizedRequest.normalizedQuery.isEmpty == false else {
            job.status = .finished
            job.completedAt = now()
            replace(job)
            return job
        }

        recordHistory(normalizedRequest.normalizedQuery)

        let selectedProviders = providersForRequest(normalizedRequest)
        guard selectedProviders.isEmpty == false else {
            job.status = .failed
            job.completedAt = now()
            job.errorMessage = SearchServiceError.noEnabledPlugins.localizedDescription
            replace(job)
            return job
        }

        do {
            try Task.checkCancellation()
            var collectedResults: [SearchResult] = []
            var failures: [String] = []
            for provider in selectedProviders {
                do {
                    try Task.checkCancellation()
                    let plugin = provider.plugin
                    let providerResults = try await provider.search(request: normalizedRequest)
                    collectedResults.append(contentsOf: providerResults.map { result in
                        var result = result
                        result.pluginID = plugin.id
                        if result.pluginName.isEmpty {
                            result.pluginName = plugin.name
                        }
                        return result
                    })
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    failures.append(error.localizedDescription)
                }
            }

            try Task.checkCancellation()
            let filtered = SearchResultFilter(text: normalizedRequest.normalizedQuery)
                .apply(to: collectedResults, sort: .relevance, ascending: false)

            job.status = failures.count == selectedProviders.count ? .failed : .finished
            job.completedAt = now()
            job.results = filtered
            job.errorMessage = job.status == .failed ? (failures.first ?? SearchServiceError.failed("Search failed.").localizedDescription) : nil
        } catch is CancellationError {
            job.status = .cancelled
            job.completedAt = now()
        } catch {
            job.status = .failed
            job.completedAt = now()
            job.errorMessage = error.localizedDescription
        }

        replace(job)
        return job
    }

    func events(for request: SearchRequest) -> AsyncStream<SearchJobEvent> {
        AsyncStream { continuation in
            let task = Task {
                let jobID = UUID()
                let normalizedRequest = SearchRequest(
                    query: request.normalizedQuery,
                    category: request.category,
                    pluginIDs: request.pluginIDs
                )
                let runningJob = SearchJobSnapshot(id: jobID, request: normalizedRequest, status: .running, createdAt: now())
                continuation.yield(.started(runningJob))
                let finishedJob = await startSearch(normalizedRequest, id: jobID)
                switch finishedJob.status {
                case .finished:
                    continuation.yield(.finished(finishedJob))
                case .failed:
                    continuation.yield(.failed(finishedJob))
                case .cancelled:
                    continuation.yield(.cancelled(finishedJob))
                case .queued, .running:
                    continuation.yield(.finished(finishedJob))
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    func search(query: String) async throws -> [SearchResult] {
        let job = await startSearch(SearchRequest(query: query))
        if job.status == .cancelled {
            throw CancellationError()
        } else if job.status == .failed {
            throw SearchServiceError.failed(job.errorMessage ?? "Search failed.")
        }

        return job.results
    }

    func resolveDownload(for result: SearchResult) async throws -> SearchDownloadSource {
        guard
            let provider = providers.first(where: { $0.plugin.id == result.pluginID }),
            isRuntimeAllowed(provider.plugin)
        else {
            throw SearchServiceError.pluginUnavailable(result.pluginID)
        }

        return try await provider.resolveDownload(for: result)
    }

    func recentQueries() -> [String] {
        history
    }

    func sessionSnapshot(selectedJobID: SearchJobSnapshot.ID? = nil) -> SearchSessionSnapshot {
        SearchSessionSnapshot(history: history, jobs: jobs, selectedJobID: selectedJobID)
    }

    func restore(_ session: SearchSessionSnapshot) {
        history = Array(session.history.prefix(historyLimit))
        jobs = session.jobs.sorted { $0.createdAt > $1.createdAt }
    }

    private func providersForRequest(_ request: SearchRequest) -> [any SearchProviding] {
        providers.filter { provider in
            let plugin = provider.plugin
            guard isRuntimeAllowed(plugin) else {
                return false
            }

            guard plugin.isEnabled else {
                return false
            }

            if request.pluginIDs.isEmpty == false, request.pluginIDs.contains(plugin.id) == false {
                return false
            }

            if request.category != SearchCategory.all, plugin.supportedCategories.contains(request.category) == false {
                return false
            }

            return true
        }
    }

    private func isRuntimeAllowed(_ plugin: SearchPlugin) -> Bool {
        guard let runtime = plugin.source.runtime else {
            return false
        }

        return compatibilityPolicy.allows(runtime)
    }

    private func recordHistory(_ query: String) {
        history.removeAll { $0.caseInsensitiveCompare(query) == .orderedSame }
        history.insert(query, at: 0)
        if history.count > historyLimit {
            history.removeLast(history.count - historyLimit)
        }
    }

    private func replace(_ job: SearchJobSnapshot) {
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.insert(job, at: 0)
        }
    }
}

struct StaticSearchProvider: SearchProviding {
    var plugin: SearchPlugin
    var results: [SearchResult]

    static let sample = StaticSearchProvider(
        plugin: SearchPlugin(
            id: "swift-sample",
            name: "Swift Sample",
            version: "1.0",
            siteURL: URL(string: "https://example.invalid/search"),
            supportedCategories: [SearchCategory.all, "software", "video", "audio"],
            isEnabled: true
        ),
        results: [
            SearchResult(
                id: "ubuntu-desktop",
                title: "Ubuntu Desktop ISO",
                sizeBytes: 5_800_000_000,
                seeders: 240,
                leechers: 18,
                downloadURL: URL(string: "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&dn=Ubuntu%20Desktop%20ISO")!,
                pluginID: "swift-sample",
                pluginName: "Swift Sample"
            ),
            SearchResult(
                id: "ubuntu-minimal",
                title: "Ubuntu Minimal ISO",
                sizeBytes: 1_400_000_000,
                seeders: 80,
                leechers: 6,
                downloadURL: URL(string: "magnet:?xt=urn:btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb&dn=Ubuntu%20Minimal%20ISO")!,
                pluginID: "swift-sample",
                pluginName: "Swift Sample"
            ),
            SearchResult(
                id: "fedora-workstation",
                title: "Fedora Workstation ISO",
                sizeBytes: 2_300_000_000,
                seeders: 120,
                leechers: 10,
                downloadURL: URL(string: "magnet:?xt=urn:btih:cccccccccccccccccccccccccccccccccccccccc&dn=Fedora%20Workstation%20ISO")!,
                pluginID: "swift-sample",
                pluginName: "Swift Sample"
            )
        ]
    )

    func search(request: SearchRequest) async throws -> [SearchResult] {
        results
    }
}
