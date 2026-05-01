import Foundation
import Observation

@MainActor
@Observable
final class SearchViewModel {
    typealias AddResultAction = @MainActor (SearchResult, SearchDownloadSource) async throws -> Void

    @ObservationIgnored private let service: SearchService
    @ObservationIgnored private let repository: SearchRepository
    @ObservationIgnored private var searchTask: Task<SearchJobSnapshot, Never>?
    @ObservationIgnored private var searchGeneration = UUID()
    @ObservationIgnored var onAddResultToTransfers: AddResultAction?

    var query = ""
    var selectedCategory = SearchCategory.all
    var selectedPluginIDs: Set<SearchPlugin.ID> = []
    var resultFilterText = ""
    var minimumSeedersText = ""
    var maximumSeedersText = ""
    var minimumSizeMiBText = ""
    var maximumSizeMiBText = ""
    var sort: SearchResultSort = .relevance
    var isSortAscending = false
    var plugins: [SearchPlugin] = []
    var jobs: [SearchJobSnapshot] = []
    var selectedJobID: SearchJobSnapshot.ID?
    var selectedResultID: SearchResult.ID?
    var statusMessage: String?
    var errorMessage: String?
    private(set) var compatibilityPolicy = SearchCompatibilityPolicy.current
    private(set) var isSearching = false
    private(set) var hasLoaded = false

    init(
        service: SearchService = .defaultLive(),
        repository: SearchRepository = SearchRepository(),
        onAddResultToTransfers: AddResultAction? = nil
    ) {
        self.service = service
        self.repository = repository
        self.onAddResultToTransfers = onAddResultToTransfers
    }

    var categories: [String] {
        let categorySet = Set(categorySourcePlugins.flatMap(\.supportedCategories))
        return [SearchCategory.all] + categorySet
            .filter { $0 != SearchCategory.all }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    var selectedJob: SearchJobSnapshot? {
        guard let selectedJobID else {
            return jobs.first
        }

        return jobs.first { $0.id == selectedJobID }
    }

    var selectedResult: SearchResult? {
        guard let selectedResultID else {
            return visibleResults.first
        }

        return visibleResults.first { $0.id == selectedResultID }
    }

    var visibleResults: [SearchResult] {
        guard let selectedJob else {
            return []
        }

        return resultFilter.apply(
            to: selectedJob.results,
            sort: sort,
            ascending: isSortAscending
        )
    }

    var canAddSelectedResult: Bool {
        selectedResult != nil && isSearching == false
    }

    var selectedPluginSummary: String {
        if selectedPluginIDs.isEmpty {
            return "Enabled plugins"
        }

        let names = plugins.filter { selectedPluginIDs.contains($0.id) }.map(\.name).sorted()
        return names.isEmpty ? "Enabled plugins" : names.joined(separator: ", ")
    }

    var compatibilitySummary: String {
        compatibilityPolicy.allowsNovaPythonExecution ? "Nova/Python enabled" : "Swift-native search"
    }

    func load() async {
        compatibilityPolicy = await service.policy()
        plugins = await service.plugins()
        let snapshot = await repository.load()
        await service.restore(snapshot)
        apply(snapshot)
        hasLoaded = true
    }

    func startSearch() async {
        let normalizedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard normalizedQuery.isEmpty == false else {
            errorMessage = "Enter a search term."
            statusMessage = nil
            return
        }

        searchTask?.cancel()
        sanitizeSelectedPluginIDs()
        isSearching = true
        errorMessage = nil
        statusMessage = "Searching..."
        let request = SearchRequest(
            query: normalizedQuery,
            category: selectedCategory,
            pluginIDs: selectedPluginIDs
        )
        let jobID = UUID()
        let runningJob = SearchJobSnapshot(id: jobID, request: request, status: .running, createdAt: Date())
        upsert(runningJob)
        selectedJobID = jobID
        selectedResultID = nil

        let generation = UUID()
        searchGeneration = generation
        let task = Task { [service] in
            await service.startSearch(request, id: jobID)
        }
        searchTask = task

        let job = await task.value
        guard searchGeneration == generation else {
            return
        }

        upsert(job)
        selectedJobID = job.id
        selectedResultID = visibleResults.first?.id
        isSearching = false
        searchTask = nil
        updateMessages(for: job)
        await persistDisplayedSession()
    }

    func stopSearch() {
        searchGeneration = UUID()
        searchTask?.cancel()
        searchTask = nil
        markSelectedRunningJobCancelled()
        isSearching = false
        statusMessage = "Search cancelled."
        Task {
            await persistDisplayedSession()
        }
    }

    func refreshSelectedJob() async {
        guard let selectedJob else {
            return
        }

        query = selectedJob.request.query
        selectedCategory = selectedJob.request.category
        selectedPluginIDs = selectedJob.request.pluginIDs
        await startSearch()
    }

    func addSelectedResultToTransfers() async {
        guard let selectedResult, let onAddResultToTransfers else {
            errorMessage = "No search result is selected."
            statusMessage = nil
            return
        }

        do {
            let downloadSource = try await service.resolveDownload(for: selectedResult)
            try await onAddResultToTransfers(selectedResult, downloadSource)
            statusMessage = "Added search result to transfers."
            errorMessage = nil
        } catch {
            errorMessage = Self.userFacingError(error)
            statusMessage = nil
        }
    }

    func selectHistoryQuery(_ historyQuery: String) {
        query = historyQuery
    }

    func togglePlugin(_ pluginID: SearchPlugin.ID) {
        if selectedPluginIDs.contains(pluginID) {
            selectedPluginIDs.remove(pluginID)
        } else {
            selectedPluginIDs.insert(pluginID)
        }

        if categories.contains(selectedCategory) == false {
            selectedCategory = SearchCategory.all
        }
    }

    func persistSession() async {
        let snapshot = await service.sessionSnapshot(selectedJobID: selectedJobID)
        await repository.save(snapshot)
    }

    func persistDisplayedSession() async {
        let history = await service.recentQueries()
        await repository.save(SearchSessionSnapshot(history: history, jobs: jobs, selectedJobID: selectedJobID))
    }

    private var resultFilter: SearchResultFilter {
        SearchResultFilter(
            text: resultFilterText,
            minimumSizeBytes: Self.mebibytes(from: minimumSizeMiBText),
            maximumSizeBytes: Self.mebibytes(from: maximumSizeMiBText),
            minimumSeeders: Self.int(from: minimumSeedersText),
            maximumSeeders: Self.int(from: maximumSeedersText)
        )
    }

    private func apply(_ snapshot: SearchSessionSnapshot) {
        jobs = snapshot.jobs
        selectedJobID = snapshot.selectedJobID ?? snapshot.jobs.first?.id
        if let selectedJob {
            query = selectedJob.request.query
            selectedCategory = selectedJob.request.category
            selectedPluginIDs = selectedJob.request.pluginIDs
        }
        sanitizeSelectedPluginIDs()
    }

    private func upsert(_ job: SearchJobSnapshot) {
        if let index = jobs.firstIndex(where: { $0.id == job.id }) {
            jobs[index] = job
        } else {
            jobs.insert(job, at: 0)
        }
    }

    private func markSelectedRunningJobCancelled() {
        guard let selectedJobID, let index = jobs.firstIndex(where: { $0.id == selectedJobID && $0.status == .running }) else {
            return
        }

        jobs[index].status = .cancelled
        jobs[index].completedAt = Date()
        jobs[index].errorMessage = nil
    }

    private func updateMessages(for job: SearchJobSnapshot) {
        switch job.status {
        case .finished:
            errorMessage = nil
            statusMessage = job.results.count == 1 ? "Search returned 1 result." : "Search returned \(job.results.count) results."
        case .failed:
            errorMessage = job.errorMessage ?? "Search failed."
            statusMessage = nil
        case .cancelled:
            errorMessage = nil
            statusMessage = "Search cancelled."
        case .queued, .running:
            errorMessage = nil
            statusMessage = "Searching..."
        }
    }

    private static func int(from text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else {
            return nil
        }

        return Int(trimmed)
    }

    private static func mebibytes(from text: String) -> Int64? {
        guard let value = int(from: text) else {
            return nil
        }

        guard value >= 0, value <= Int(Int64.max / 1_048_576) else {
            return nil
        }

        return Int64(value) * 1_048_576
    }

    private static func userFacingError(_ error: Error) -> String {
        if let localizedError = error as? LocalizedError,
           let description = localizedError.errorDescription {
            return description
        }

        return String(describing: error)
    }

    private var categorySourcePlugins: [SearchPlugin] {
        let enabledPlugins = plugins.filter(\.isEnabled)
        guard selectedPluginIDs.isEmpty == false else {
            return enabledPlugins
        }

        return enabledPlugins.filter { selectedPluginIDs.contains($0.id) }
    }

    private func sanitizeSelectedPluginIDs() {
        let allowedPluginIDs = Set(plugins.filter(\.isEnabled).map(\.id))
        selectedPluginIDs = selectedPluginIDs.intersection(allowedPluginIDs)

        if selectedPluginIDs.isEmpty {
            selectedPluginIDs = Set(
                plugins
                    .filter { $0.isEnabled && $0.source.runtime == .swiftNative }
                    .map(\.id)
            )
        }

        if categories.contains(selectedCategory) == false {
            selectedCategory = SearchCategory.all
        }
    }
}
