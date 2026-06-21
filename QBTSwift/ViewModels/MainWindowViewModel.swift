import Foundation
import Observation

private enum AddTorrentLinkError: Error, LocalizedError {
    case unsupportedSource
    case emptyDownload

    var errorDescription: String? {
        switch self {
        case .unsupportedSource:
            "Enter a magnet link or a supported torrent URL."
        case .emptyDownload:
            "The downloaded URL did not contain a torrent file or magnet redirect."
        }
    }
}

private struct AddTorrentLinkSubmission: Sendable {
    var source: String
    var saveDirectory: URL
    var displayName: String?
    var category: String
    var tags: Set<String>
    var startImmediately: Bool
    var proxyConfiguration: NetworkProxyConfiguration?
}

@MainActor
@Observable
final class MainWindowViewModel {
    @ObservationIgnored private let torrentListService: any TorrentListServicing
    @ObservationIgnored private let torrentEngine: any TorrentEngineServicing
    @ObservationIgnored private let networkDownloader: any NetworkDownloading
    @ObservationIgnored private let watchedFolderService: any WatchedTorrentFolderServicing
    @ObservationIgnored private let downloadRecordStore: (any DownloadRecordStoring)?
    @ObservationIgnored private let downloadsDirectoryProvider: @Sendable () throws -> URL
    @ObservationIgnored private let preferencesRepository: PreferencesRepository?
    @ObservationIgnored private let platformService: any TorrentWorkflowPlatformServicing
    @ObservationIgnored private let logService: AppLogService
    @ObservationIgnored private let statisticsService: SessionStatisticsService
    @ObservationIgnored private let platformIntegrationService: any MacOSPlatformIntegrating
    @ObservationIgnored private let sessionSettingsApplier: any TorrentSessionSettingsApplying
    @ObservationIgnored private let externalOpenRouter = ExternalTorrentOpenRouter()
    @ObservationIgnored private var magnetURIsByTorrentID: [TorrentID: String] = [:]
    @ObservationIgnored private var savePathsByTorrentID: [TorrentID: String] = [:]
    @ObservationIgnored private var downloadedFileMetadataByTorrentID: [TorrentID: [DownloadedFileMetadata]] = [:]
    @ObservationIgnored private var notifiedCompletedTorrentIDs = Set<TorrentID>()
    @ObservationIgnored private var persistedTorrentIDs = Set<TorrentID>()
    @ObservationIgnored private var engineActionableTorrentIDs = Set<TorrentID>()
    @ObservationIgnored private var removingTorrentIDs = Set<TorrentID>()
    @ObservationIgnored private var removedTorrentIDs = Set<TorrentID>()
    @ObservationIgnored private var pendingRecordDeletionIDs = Set<TorrentID>()
    @ObservationIgnored private var speedSamples: [SessionSpeedSampleState] = []
    @ObservationIgnored private var addLinkTask: Task<Void, Never>?
    @ObservationIgnored private var sessionSettingsApplyGeneration = 0
    @ObservationIgnored private var sessionSettingsApplyChainRevision = 0
    @ObservationIgnored private var sessionSettingsApplyChain: Task<Bool, Never>?
    @ObservationIgnored private var sessionSettingsEngineOperationChain: Task<Void, Never>?
    @ObservationIgnored private var lastSuccessfullyAppliedSessionSettings: TorrentSessionSettings?
    @ObservationIgnored private var sessionSettingsSchedulerTask: Task<Void, Never>?
    @ObservationIgnored private let sessionSettingsSchedulerIntervalNanoseconds: UInt64?
    @ObservationIgnored private var isCompletingAddLink = false
    @ObservationIgnored private var hasLoadedInitialPreferences = false
    @ObservationIgnored private var queuedExternalOpenURLs: [URL] = []

    static let maximumSpeedSampleCount = 120
    private static let maximumTorrentLimitBytesPerSecond = Int64(Int32.max)
    private static let torrentFileByteLimit = 100 * 1024 * 1024

    var searchText = ""
    var selectedSection: MainWindowSection = .transfers
    var sortOrder: [KeyPathComparator<TorrentSnapshot>] = MainWindowViewModel.defaultSortOrder
    var selectedFilterID: SidebarFilter.ID = .all
    var selectedTorrentIDs: Set<TorrentID> = []
    var isAddLinkSheetPresented = false
    var isTorrentFileImporterPresented = false
    var isRemoveConfirmationPresented = false
    var deleteDownloadedFilesOnRemoval = false
    var pendingMagnetURI = ""
    var pendingSavePath = ""
    var pendingStartPaused = false
    var pendingCategory = ""
    var pendingTagsText = ""
    var pendingTorrentName = ""
    var pendingLocationPath = ""
    var pendingDownloadLimitKiB = ""
    var pendingUploadLimitKiB = ""
    var pendingShareRatioLimit = ""
    var pendingSeedingTimeLimitMinutes = ""
    var pendingStopCondition: TorrentStopCondition = .none
    var addLinkStatusMessage: String?
    var addLinkErrorMessage: String?
    var removeTorrentErrorMessage: String?
    var transferActionStatusMessage: String?
    var transferActionErrorMessage: String?
    var isRenameSheetPresented = false
    var isSetLocationSheetPresented = false
    var isSpeedLimitsSheetPresented = false
    var isShareLimitsSheetPresented = false
    private(set) var isAddingMagnet = false
    private(set) var isRemovingTorrent = false

    private(set) var torrents: [TorrentSnapshot]
    private(set) var summary: SessionSummary
    private(set) var preferences: AppPreferences
    let logsAndStatisticsViewModel: LogsAndStatisticsViewModel

    init(
        torrentListService: any TorrentListServicing,
        torrentEngine: any TorrentEngineServicing = UnimplementedTorrentEngine(),
        networkDownloader: any NetworkDownloading = NetworkDownloadService(),
        watchedFolderService: any WatchedTorrentFolderServicing = WatchedTorrentFolderService(),
        downloadRecordStore: (any DownloadRecordStoring)? = nil,
        downloadsDirectoryProvider: @escaping @Sendable () throws -> URL = AppDirectories.defaultDownloadsDirectory,
        preferencesRepository: PreferencesRepository? = nil,
        platformService: any TorrentWorkflowPlatformServicing = MacTorrentWorkflowPlatformService(),
        logService: AppLogService = AppLogService(),
        statisticsService: SessionStatisticsService = SessionStatisticsService(),
        platformIntegrationService: any MacOSPlatformIntegrating = MacOSPlatformIntegrationService(),
        sessionSettingsApplier: (any TorrentSessionSettingsApplying)? = nil,
        sessionSettingsSchedulerIntervalNanoseconds: UInt64? = nil,
        preferences: AppPreferences? = nil
    ) {
        self.torrentListService = torrentListService
        self.torrentEngine = torrentEngine
        self.networkDownloader = networkDownloader
        self.watchedFolderService = watchedFolderService
        self.downloadRecordStore = downloadRecordStore
        self.downloadsDirectoryProvider = downloadsDirectoryProvider
        self.preferencesRepository = preferencesRepository
        self.platformService = platformService
        self.logService = logService
        self.statisticsService = statisticsService
        self.platformIntegrationService = platformIntegrationService
        self.sessionSettingsApplier = sessionSettingsApplier ?? (torrentEngine as? any TorrentSessionSettingsApplying) ?? NoopTorrentSessionSettingsApplier()
        self.sessionSettingsSchedulerIntervalNanoseconds = sessionSettingsSchedulerIntervalNanoseconds
        self.hasLoadedInitialPreferences = preferencesRepository == nil

        let defaultPreferences = preferences ?? AppPreferences.defaults(
            downloadsDirectory: (try? downloadsDirectoryProvider()) ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        )
        self.logsAndStatisticsViewModel = LogsAndStatisticsViewModel(
            logService: logService,
            statisticsService: statisticsService
        )
        self.preferences = defaultPreferences

        let persistedRecords = Self.fetchRestorableRecords(from: downloadRecordStore)
        let persistedTorrents = persistedRecords.map(\.snapshot)
        persistedTorrentIDs = Set(persistedTorrents.map(\.id))

        let initialTorrents = Self.mergedSnapshots(primary: torrentListService.torrents, secondary: persistedTorrents)
        torrents = initialTorrents
        summary = SessionSummary(torrents: initialTorrents)
        applyRestorableRecordMetadata(persistedRecords)
        updateKnownSavePaths(from: initialTorrents)
        recordSpeedSample(summary: summary)
        appendLog("Main window initialized.", level: .info, subsystem: "App")
        resetPendingAddOptionsFromPreferences()
    }

    deinit {
        addLinkTask?.cancel()
        sessionSettingsApplyChain?.cancel()
        sessionSettingsSchedulerTask?.cancel()
    }

    var selectedTorrentID: TorrentID? {
        get {
            primarySelectedTorrentID
        }
        set {
            if let newValue {
                selectedTorrentIDs = [newValue]
            } else {
                selectedTorrentIDs = []
            }
        }
    }

    var hasTorrents: Bool {
        torrents.isEmpty == false
    }

    var macOSPlatformIntegrationInput: MacOSPlatformApplyInput {
        MacOSPlatformApplyInput(torrents: torrents)
    }

    var filteredTorrents: [TorrentSnapshot] {
        let filtered = torrents.filter { torrent in
            matchesSelectedFilter(torrent) && matchesSearch(torrent)
        }

        return filtered.sorted(using: activeSortOrder)
    }

    var selectedTorrentDetails: TorrentDetailsState? {
        guard let visibleSelectedTorrent else {
            return nil
        }

        return TorrentDetailsState(
            snapshot: visibleSelectedTorrent,
            fallbackSavePath: savePathsByTorrentID[visibleSelectedTorrent.id],
            speedSamples: speedSamples
        )
    }

    var canStartSelectedTorrent: Bool {
        visibleSelectedTorrents.contains { torrent in
            torrent.state.isStopped && canControlTorrentInEngine(torrent)
        }
    }

    var canForceStartSelectedTorrent: Bool {
        hasVisibleSelection
    }

    var canPauseSelectedTorrent: Bool {
        visibleSelectedTorrents.contains { torrent in
            torrent.isRunning && canControlTorrentInEngine(torrent)
        }
    }

    var canRemoveSelectedTorrent: Bool {
        hasVisibleSelection && isRemovingTorrent == false
    }

    var hasVisibleSelection: Bool {
        visibleSelectedTorrents.isEmpty == false
    }

    var canRenameSelectedTorrent: Bool {
        visibleSelectedTorrents.count == 1
    }

    var canSetLocationForSelectedTorrents: Bool {
        hasVisibleSelection
    }

    var canQueueSelectedTorrents: Bool {
        hasVisibleSelection
    }

    var canApplyTransferRulesToSelectedTorrents: Bool {
        hasVisibleSelection
    }

    var selectedTorrentRemovalMessage: String {
        let selectedTorrents = visibleSelectedTorrents
        if selectedTorrents.count == 1 {
            return "Remove \"\(selectedTorrents[0].name)\" from the transfer list?"
        }

        return "Remove \(selectedTorrents.count) selected torrents from the transfer list?"
    }

    var sidebarFilters: [SidebarFilter] {
        var filters = [
            SidebarFilter(kind: .all, title: "All", systemImage: "tray.full", count: torrents.count),
            SidebarFilter(kind: .downloading, title: "Downloading", systemImage: TorrentState.downloading.systemImage, count: torrents.filter(\.state.isDownloading).count),
            SidebarFilter(kind: .seeding, title: "Uploading", systemImage: TorrentState.uploading.systemImage, count: torrents.filter(\.state.isUploading).count),
            SidebarFilter(kind: .completed, title: "Completed", systemImage: "checkmark.circle", count: torrents.filter(\.state.isCompleted).count),
            SidebarFilter(kind: .running, title: "Running", systemImage: "play.circle", count: torrents.filter(\.isRunning).count),
            SidebarFilter(kind: .stopped, title: "Stopped", systemImage: "pause.circle", count: torrents.filter(\.state.isStopped).count),
            SidebarFilter(kind: .active, title: "Active", systemImage: "bolt.circle", count: torrents.filter(\.hasTransferActivity).count),
            SidebarFilter(kind: .inactive, title: "Inactive", systemImage: "moon.circle", count: torrents.filter { $0.hasTransferActivity == false }.count),
            SidebarFilter(kind: .stalled, title: "Stalled", systemImage: "hourglass", count: torrents.filter(\.state.isStalled).count),
            SidebarFilter(kind: .stalledUploading, title: "Stalled Uploading", systemImage: TorrentState.stalledUploading.systemImage, count: count(.stalledUploading)),
            SidebarFilter(kind: .stalledDownloading, title: "Stalled Downloading", systemImage: TorrentState.stalledDownloading.systemImage, count: count(.stalledDownloading)),
            SidebarFilter(kind: .checking, title: "Checking", systemImage: "checkmark.seal", count: torrents.filter(\.state.isChecking).count),
            SidebarFilter(kind: .moving, title: "Moving", systemImage: "folder.badge.gearshape", count: count(.moving)),
            SidebarFilter(kind: .errored, title: "Errors", systemImage: TorrentState.error.systemImage, count: torrents.filter { $0.state == .error || $0.state == .missingFiles }.count)
        ]

        if preferences.transferList.showCategoriesAndTagsInSidebar {
            filters.append(contentsOf: categoryFilters)
            filters.append(contentsOf: tagFilters)
        }

        return filters
    }

    var visibleTransferColumns: Set<TransferListColumn> {
        preferences.transferList.visibleColumns
    }

    func showTransfers() {
        selectedSection = .transfers
    }

    func showLogsAndStatistics() {
        selectedSection = .logsAndStatistics
    }

    @discardableResult
    func loadPreferences() async -> Bool {
        guard let preferencesRepository else {
            markInitialPreferencesLoaded()
            return true
        }

        let sessionSettingsApplyTask = applyPreferences(
            await preferencesRepository.load(),
            forceSessionSettingsApply: true,
            updatesStatus: false,
            scansWatchedFolders: false
        )
        markInitialPreferencesLoaded()
        if let sessionSettingsApplyTask {
            return await sessionSettingsApplyTask.value
        }
        return true
    }

    @discardableResult
    func applyPreferences(
        _ preferences: AppPreferences,
        forceSessionSettingsApply: Bool = false,
        updatesStatus: Bool = true,
        scansWatchedFolders: Bool = true
    ) -> Task<Bool, Never>? {
        let generation = nextSessionSettingsApplyGeneration()
        self.preferences = preferences
        if isAddLinkSheetPresented == false && isTorrentFileImporterPresented == false {
            resetPendingAddOptionsFromPreferences()
        }
        let sessionSettingsApplyTask = enqueueTorrentSessionSettingsApply(
            to: preferences,
            generation: generation,
            force: forceSessionSettingsApply,
            updatesStatus: updatesStatus
        )
        restartSessionSettingsScheduler(for: preferences, generation: generation)
        if scansWatchedFolders {
            Task { [weak self] in
                await self?.scanAndImportWatchedFolders()
            }
        }
        return sessionSettingsApplyTask
    }

    func applyMacOSPlatformIntegration() async {
        await platformIntegrationService.apply(
            input: macOSPlatformIntegrationInput,
            preferences: preferences.macOSIntegration
        )
    }

    private func nextSessionSettingsApplyGeneration() -> Int {
        sessionSettingsApplyGeneration += 1
        return sessionSettingsApplyGeneration
    }

    @discardableResult
    private func enqueueTorrentSessionSettingsApply(
        to newPreferences: AppPreferences,
        generation: Int,
        force: Bool = false,
        updatesStatus: Bool = true
    ) -> Task<Bool, Never> {
        let previousTask = sessionSettingsApplyChain
        let previousEngineOperation = sessionSettingsEngineOperationChain
        sessionSettingsApplyChainRevision += 1
        let task = Task { [weak self] in
            _ = await previousTask?.result
            _ = await previousEngineOperation?.result
            return await self?.applyTorrentSessionSettings(
                to: newPreferences,
                generation: generation,
                force: force,
                updatesStatus: updatesStatus
            ) ?? false
        }
        sessionSettingsApplyChain = task
        sessionSettingsEngineOperationChain = Task {
            _ = await task.result
        }
        return task
    }

    private func restartSessionSettingsScheduler(for preferences: AppPreferences, generation: Int) {
        sessionSettingsSchedulerTask?.cancel()
        guard preferences.speed.scheduler.isEnabled else {
            return
        }

        sessionSettingsSchedulerTask = Task { [weak self] in
            while Task.isCancelled == false {
                let delay = self?.sessionSettingsSchedulerIntervalNanoseconds ?? Self.nanosecondsUntilNextMinute()
                do {
                    try await Task.sleep(nanoseconds: delay)
                } catch {
                    return
                }
                self?.enqueueScheduledSessionSettingsApply(preferences: preferences, generation: generation)
            }
        }
    }

    private func enqueueScheduledSessionSettingsApply(preferences: AppPreferences, generation: Int) {
        guard generation == sessionSettingsApplyGeneration else {
            return
        }

        enqueueTorrentSessionSettingsApply(
            to: preferences,
            generation: generation,
            force: true,
            updatesStatus: false
        )
    }

    private static func nanosecondsUntilNextMinute(date: Date = Date(), calendar: Calendar = .current) -> UInt64 {
        let nextMinute = calendar.nextDate(
            after: date,
            matching: DateComponents(second: 0, nanosecond: 0),
            matchingPolicy: .nextTime,
            repeatedTimePolicy: .first,
            direction: .forward
        ) ?? date.addingTimeInterval(60)
        let interval = max(0.001, nextMinute.timeIntervalSince(date))
        return UInt64(interval * 1_000_000_000)
    }

    private func applyTorrentSessionSettings(
        to newPreferences: AppPreferences,
        generation: Int,
        force: Bool = false,
        updatesStatus: Bool = true
    ) async -> Bool {
        guard generation == sessionSettingsApplyGeneration else {
            return true
        }

        let desiredSettings = TorrentSessionSettings(preferences: newPreferences)
        let needsApply: Bool
        if force {
            needsApply = true
        } else if let lastSuccessfullyAppliedSessionSettings {
            let change = TorrentSessionSettingsDiff().changes(
                from: lastSuccessfullyAppliedSessionSettings,
                to: desiredSettings
            )
            needsApply = change.hasRuntimeChanges
        } else {
            needsApply = true
        }

        guard needsApply else {
            return true
        }

        do {
            try await sessionSettingsApplier.apply(desiredSettings)
            guard generation == sessionSettingsApplyGeneration else {
                return true
            }
            lastSuccessfullyAppliedSessionSettings = desiredSettings
            if updatesStatus {
                transferActionStatusMessage = "Session settings applied."
                appendLog("Session settings applied.", level: .info, subsystem: "Preferences")
            }
            return true
        } catch {
            guard generation == sessionSettingsApplyGeneration else {
                return true
            }
            let message = Self.userFacingTransferActionError(error)
            transferActionErrorMessage = "Could not apply session settings: \(message)"
            appendLog("Could not apply session settings: \(message)", level: .error, subsystem: "Preferences")
            return false
        }
    }

    func handleExternalOpen(_ url: URL) {
        guard let route = externalOpenRouter.route(for: url) else {
            transferActionErrorMessage = "Unsupported external torrent source."
            return
        }

        guard hasLoadedInitialPreferences else {
            queueExternalOpen(url)
            return
        }

        presentExternalOpen(route)
    }

    private func presentExternalOpen(_ route: ExternalTorrentOpenRouter.Route) {
        let source = switch route {
        case let .magnet(url), let .torrentFile(url):
            url.absoluteString
        }

        guard isAddLinkSheetPresented == false || pendingMagnetURI != source else {
            return
        }

        addLinkErrorMessage = nil
        addLinkStatusMessage = "Ready to add external torrent."
        resetPendingAddOptionsFromPreferences()
        pendingMagnetURI = source

        isAddLinkSheetPresented = true
        appendLog("External torrent source opened.", level: .notice, subsystem: "Platform")
    }

    private func queueExternalOpen(_ url: URL) {
        guard queuedExternalOpenURLs.contains(url) == false else {
            return
        }

        queuedExternalOpenURLs.append(url)
    }

    private func markInitialPreferencesLoaded() {
        guard hasLoadedInitialPreferences == false else {
            return
        }

        hasLoadedInitialPreferences = true
        flushQueuedExternalOpens()
    }

    private func flushQueuedExternalOpens() {
        guard queuedExternalOpenURLs.isEmpty == false else {
            return
        }

        let urls = queuedExternalOpenURLs
        queuedExternalOpenURLs.removeAll()
        urls.forEach(handleExternalOpen)
    }

    func refresh() {
        retryPendingRecordDeletions()

        let persistedRecords = Self.fetchRestorableRecords(from: downloadRecordStore)
        let persistedTorrents = persistedRecords.map(\.snapshot)
        let visiblePersistedTorrents = persistedTorrents.filter { shouldSuppressEvents(for: $0.id) == false }
        persistedTorrentIDs = Set(visiblePersistedTorrents.map(\.id))
        applyRestorableRecordMetadata(persistedRecords)

        let serviceTorrents = torrentListService.torrents.filter { shouldSuppressEvents(for: $0.id) == false }
        torrents = Self.mergedSnapshots(primary: serviceTorrents, secondary: visiblePersistedTorrents)
        summary = SessionSummary(torrents: torrents)
        updateKnownSavePaths(from: torrents)
        recordSpeedSample(summary: summary)
    }

    func restorePersistedTorrentSessions() async {
        retryPendingRecordDeletions()

        let records = Self.fetchRestorableRecords(from: downloadRecordStore)
            .filter { record in
                shouldSuppressEvents(for: record.snapshot.id) == false
                    && engineActionableTorrentIDs.contains(record.snapshot.id) == false
            }
        guard records.isEmpty == false else {
            return
        }

        var restoredCount = 0
        var failedCount = 0
        for record in records {
            guard let magnetURI = restorableMagnetURI(for: record) else {
                continue
            }

            do {
                var restoredSnapshot = try await torrentEngine.addMagnet(
                    AddMagnetRequest(
                        magnetURI: magnetURI,
                        saveDirectory: URL(fileURLWithPath: record.savePath, isDirectory: true),
                        displayName: record.snapshot.name,
                        category: record.snapshot.category,
                        tags: record.snapshot.tags,
                        startImmediately: Self.shouldStartRestoredTorrent(record.snapshot),
                        resumeData: record.resumeData
                    )
                )
                restoredSnapshot = Self.restoredEngineSnapshot(restoredSnapshot, preserving: record.snapshot)
                upsert(restoredSnapshot)
                engineActionableTorrentIDs.insert(restoredSnapshot.id)
                try? persistSnapshot(restoredSnapshot, magnetURI: magnetURI, savePath: restoredSnapshot.savePath ?? record.savePath)
                restoredCount += 1
            } catch where Self.isDuplicateTorrentError(error) {
                try? await refreshActiveTorrentStatuses()
            } catch {
                failedCount += 1
                await logService.append(
                    "Failed to restore torrent \"\(record.snapshot.name)\": \(Self.userFacingAddLinkError(error))",
                    level: .warning,
                    subsystem: "Engine"
                )
            }
        }

        if restoredCount > 0 {
            try? await refreshActiveTorrentStatuses()
            await logService.append("Restored \(restoredCount) torrent session(s).", level: .notice, subsystem: "Engine")
        }

        if failedCount > 0 {
            transferActionErrorMessage = failedCount == 1
                ? "Failed to restore 1 torrent session."
                : "Failed to restore \(failedCount) torrent sessions."
        }
    }

    func presentAddLinkSheet() {
        addLinkStatusMessage = nil
        addLinkErrorMessage = nil
        resetPendingAddOptionsFromPreferences()
        isAddLinkSheetPresented = true
    }

    func submitPendingAddLink() {
        guard addLinkTask == nil, isAddingMagnet == false else {
            return
        }

        let source = pendingMagnetURI.trimmingCharacters(in: .whitespacesAndNewlines)
        guard source.isEmpty == false else {
            addLinkErrorMessage = "Enter a magnet link or torrent URL."
            return
        }

        let submission: AddTorrentLinkSubmission
        do {
            submission = try addTorrentLinkSubmission(source: source)
        } catch {
            addLinkErrorMessage = Self.userFacingAddLinkError(error)
            addLinkStatusMessage = nil
            return
        }

        isAddingMagnet = true
        addLinkErrorMessage = nil
        addLinkStatusMessage = "Starting download..."
        addLinkTask = Task { [weak self, submission] in
            await self?.addPendingMagnet(submission)
        }
    }

    func cancelPendingAddLink() {
        if let addLinkTask {
            addLinkStatusMessage = "Canceling download..."
            addLinkTask.cancel()
            return
        }

        guard isAddingMagnet else {
            isAddLinkSheetPresented = false
            return
        }

        addLinkStatusMessage = "Canceling download..."
    }

    func addLinkSheetDidDisappear() {
        guard isCompletingAddLink == false, let addLinkTask else {
            return
        }

        addLinkStatusMessage = "Canceling download..."
        addLinkTask.cancel()
    }

    func presentTorrentFileImporter() {
        addLinkStatusMessage = nil
        addLinkErrorMessage = nil
        resetPendingAddOptionsFromPreferences()
        isTorrentFileImporterPresented = true
    }

    func presentRemoveSelectedTorrentConfirmation(deletingFiles: Bool? = nil) {
        guard canRemoveSelectedTorrent else {
            return
        }

        deleteDownloadedFilesOnRemoval = deletingFiles ?? preferences.confirmations.deleteDownloadedFilesByDefault
        removeTorrentErrorMessage = nil
        isRemoveConfirmationPresented = true
    }

    func removeSelectedTorrentRespectingPreferences() async {
        guard canRemoveSelectedTorrent else {
            return
        }

        if preferences.confirmations.confirmTorrentRemoval {
            presentRemoveSelectedTorrentConfirmation()
        } else {
            await removeSelectedTorrent(deletingFiles: preferences.confirmations.deleteDownloadedFilesByDefault)
        }
    }

    func addPendingMagnet() async {
        let source = pendingMagnetURI.trimmingCharacters(in: .whitespacesAndNewlines)

        guard source.isEmpty == false else {
            addLinkErrorMessage = "Enter a magnet link or torrent URL."
            return
        }

        let submission: AddTorrentLinkSubmission
        do {
            submission = try addTorrentLinkSubmission(source: source)
        } catch {
            addLinkErrorMessage = Self.userFacingAddLinkError(error)
            addLinkStatusMessage = nil
            return
        }

        await addPendingMagnet(submission)
    }

    private func addPendingMagnet(_ submission: AddTorrentLinkSubmission) async {
        isAddingMagnet = true
        addLinkErrorMessage = nil
        addLinkStatusMessage = "Starting download..."
        defer {
            isAddingMagnet = false
            addLinkTask = nil
            isCompletingAddLink = false
        }

        do {
            try Task.checkCancellation()
            try await addTorrentSource(submission)
        } catch is CancellationError {
            addLinkErrorMessage = nil
            addLinkStatusMessage = "Download canceled."
        } catch {
            addLinkErrorMessage = Self.userFacingAddLinkError(error)
            addLinkStatusMessage = nil
        }
    }

    func importTorrentFile(at fileURL: URL) async {
        isAddingMagnet = true
        addLinkErrorMessage = nil
        addLinkStatusMessage = "Starting download..."
        defer { isAddingMagnet = false }

        let hasSecurityScope = fileURL.startAccessingSecurityScopedResource()
        defer {
            if hasSecurityScope {
                fileURL.stopAccessingSecurityScopedResource()
            }
        }

        do {
            let submission = try addTorrentLinkSubmission(source: fileURL.absoluteString)
            try await addTorrentFileSource(fileURL, submission: submission, magnetURI: nil)
        } catch {
            addLinkErrorMessage = Self.userFacingAddLinkError(error)
            addLinkStatusMessage = nil
        }
    }

    private func addTorrentSource(_ submission: AddTorrentLinkSubmission) async throws {
        let source = submission.source
        if source.lowercased().hasPrefix("magnet:") {
            try await addMagnetSource(source, submission: submission)
            return
        }

        guard let sourceURL = URL(string: source), let scheme = sourceURL.scheme?.lowercased() else {
            throw AddTorrentLinkError.unsupportedSource
        }

        if sourceURL.isFileURL {
            try await addTorrentFileSource(sourceURL, submission: submission, magnetURI: nil)
            return
        }

        guard ["http", "https", "ftp"].contains(scheme) else {
            throw AddTorrentLinkError.unsupportedSource
        }

        addLinkStatusMessage = "Downloading torrent file..."
        let destinationURL = temporaryTorrentFileURL()
        var shouldRemoveDownloadedFile = true
        defer {
            if shouldRemoveDownloadedFile {
                try? FileManager.default.removeItem(at: destinationURL)
            }
        }

        let result = try await networkDownloader.download(
            NetworkDownloadRequest(
                url: sourceURL,
                byteLimit: Self.torrentFileByteLimit,
                destinationURL: destinationURL,
                allowsMagnetRedirects: true,
                proxyConfiguration: submission.proxyConfiguration
            )
        )

        try Task.checkCancellation()

        if let magnetURI = result.magnetURI {
            try await addMagnetSource(magnetURI, submission: submission)
            return
        }

        if let downloadedFileURL = result.fileURL {
            shouldRemoveDownloadedFile = downloadedFileURL == destinationURL
            try await addTorrentFileSource(downloadedFileURL, submission: submission, magnetURI: nil)
            return
        }

        if let data = result.data {
            try data.write(to: destinationURL, options: .atomic)
            try await addTorrentFileSource(destinationURL, submission: submission, magnetURI: nil)
            return
        }

        throw AddTorrentLinkError.emptyDownload
    }

    private func addMagnetSource(_ magnetURI: String, submission: AddTorrentLinkSubmission) async throws {
        var snapshot = try await torrentEngine.addMagnet(
            AddMagnetRequest(
                magnetURI: magnetURI,
                saveDirectory: submission.saveDirectory,
                displayName: submission.displayName,
                category: submission.category,
                tags: submission.tags,
                startImmediately: submission.startImmediately
            )
        )
        try await removeAddedTorrentIfCancelled(snapshot)

        try await finishAddedTorrent(snapshot: &snapshot, submission: submission, magnetURI: magnetURI)
    }

    private func addTorrentFileSource(_ fileURL: URL, submission: AddTorrentLinkSubmission, magnetURI: String?) async throws {
        var snapshot = try await torrentEngine.addTorrentFile(
            AddTorrentFileEngineRequest(
                fileURL: fileURL,
                saveDirectory: submission.saveDirectory,
                displayName: submission.displayName,
                category: submission.category,
                tags: submission.tags,
                startImmediately: submission.startImmediately
            )
        )
        try await removeAddedTorrentIfCancelled(snapshot)

        try await finishAddedTorrent(snapshot: &snapshot, submission: submission, magnetURI: magnetURI)
    }

    private func removeAddedTorrentIfCancelled(_ snapshot: TorrentSnapshot) async throws {
        do {
            try Task.checkCancellation()
        } catch is CancellationError {
            try? await torrentEngine.removeTorrent(id: snapshot.id, deletingFiles: false)
            throw CancellationError()
        }
    }

    private func finishAddedTorrent(snapshot: inout TorrentSnapshot, submission: AddTorrentLinkSubmission, magnetURI: String?) async throws {
        snapshot.savePath = snapshot.savePath ?? submission.saveDirectory.path
        upsert(snapshot)
        engineActionableTorrentIDs.insert(snapshot.id)
        try persistSnapshot(snapshot, magnetURI: magnetURI, savePath: snapshot.savePath)
        selectedTorrentID = snapshot.id
        selectedFilterID = .all

        try await refreshActiveTorrentStatuses()
        await logService.append("Added torrent \"\(snapshot.name)\".", level: .notice, subsystem: "Transfers")
        addLinkStatusMessage = "Torrent added."
        pendingMagnetURI = ""
        isCompletingAddLink = true
        isAddLinkSheetPresented = false
    }

    private func addTorrentLinkSubmission(source: String) throws -> AddTorrentLinkSubmission {
        AddTorrentLinkSubmission(
            source: source,
            saveDirectory: try resolvedPendingSaveDirectory(),
            displayName: nil,
            category: pendingCategory.trimmingCharacters(in: .whitespacesAndNewlines),
            tags: pendingTags,
            startImmediately: pendingStartPaused == false,
            proxyConfiguration: proxyConfigurationForGeneralRequests()
        )
    }

    private func proxyConfigurationForGeneralRequests() -> NetworkProxyConfiguration? {
        preferences.network.proxyConfiguration(for: .generalRequests)
    }

    private func temporaryTorrentFileURL() -> URL {
        FileManager.default.temporaryDirectory
            .appending(path: "QBTSwift-\(UUID().uuidString).torrent")
    }

    private static func userFacingAddLinkError(_ error: any Error) -> String {
        if let localizedError = error as? any LocalizedError, let description = localizedError.errorDescription {
            return description
        }

        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return nsError.localizedDescription
        }

        return String(describing: error)
    }

    private static func userFacingTransferActionError(_ error: any Error) -> String {
        userFacingAddLinkError(error)
    }

    private static func isDuplicateTorrentError(_ error: any Error) -> Bool {
        guard let engineError = error as? TorrentEngineError,
              case .rejected(.duplicate) = engineError else {
            return false
        }

        return true
    }

    func applyLabelsToSelectedTorrents(category: String, tags: Set<String>) {
        let visibleIDs = Set(filteredTorrents.map(\.id))
        let targetIDs = selectedTorrentIDs.intersection(visibleIDs)
        guard targetIDs.isEmpty == false else {
            return
        }

        for id in targetIDs {
            guard let index = torrents.firstIndex(where: { $0.id == id }) else {
                continue
            }

            torrents[index].category = category.trimmingCharacters(in: .whitespacesAndNewlines)
            torrents[index].tags = TagListFormatter.normalizedTags(from: tags)
            try? persistSnapshot(
                torrents[index],
                magnetURI: magnetURIsByTorrentID[id],
                savePath: torrents[index].savePath
            )
        }

        summary = SessionSummary(torrents: torrents)
    }

    @discardableResult
    func copySelectedTorrents(_ payload: TransferCopyPayload) -> String? {
        let lines = visibleSelectedTorrents.compactMap { torrent in
            copyValue(for: torrent, payload: payload)
        }
        guard lines.isEmpty == false else {
            transferActionStatusMessage = nil
            transferActionErrorMessage = "Nothing to copy."
            return nil
        }

        let text = lines.joined(separator: "\n")
        platformService.copyToPasteboard(text)
        transferActionStatusMessage = "Copied \(payload.title.lowercased())."
        transferActionErrorMessage = nil
        return text
    }

    @discardableResult
    func openSelectedTorrentDestinations() -> [URL] {
        let urls = visibleSelectedTorrents.compactMap { torrent -> URL? in
            guard let path = contentPath(for: torrent) else {
                return nil
            }

            return URL(fileURLWithPath: path)
        }

        guard urls.isEmpty == false else {
            transferActionStatusMessage = nil
            transferActionErrorMessage = "No destination path is available."
            return []
        }

        for url in urls {
            platformService.openFileURL(url)
        }

        transferActionStatusMessage = urls.count == 1 ? "Opened destination." : "Opened destinations."
        transferActionErrorMessage = nil
        return urls
    }

    func presentRenameSelectedTorrent() {
        guard let torrent = onlyVisibleSelectedTorrent else {
            return
        }

        pendingTorrentName = torrent.name
        transferActionErrorMessage = nil
        isRenameSheetPresented = true
    }

    func renameSelectedTorrent(to name: String? = nil) async {
        guard let torrent = onlyVisibleSelectedTorrent else {
            transferActionErrorMessage = "Select one visible torrent to rename."
            return
        }

        let resolvedName = (name ?? pendingTorrentName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard resolvedName.isEmpty == false else {
            transferActionErrorMessage = "Torrent name cannot be empty."
            return
        }

        let didApply = await applyEngineBackedMutations(ids: [torrent.id]) { id in
            try await torrentEngine.renameTorrent(id: id, to: resolvedName)
        } localMutation: { snapshot in
            snapshot.name = resolvedName
        }
        guard didApply else {
            return
        }

        transferActionStatusMessage = "Renamed torrent."
        transferActionErrorMessage = nil
        isRenameSheetPresented = false
    }

    func presentSetLocationForSelectedTorrents() {
        guard hasVisibleSelection else {
            return
        }

        if let firstTorrent = visibleSelectedTorrents.first {
            pendingLocationPath = contentPath(for: firstTorrent) ?? preferences.downloads.defaultSavePath
        } else {
            pendingLocationPath = preferences.downloads.defaultSavePath
        }
        transferActionErrorMessage = nil
        isSetLocationSheetPresented = true
    }

    func setLocationOfSelectedTorrents(to path: String? = nil) async {
        let targetIDs = visibleSelectedTorrentIDs
        guard targetIDs.isEmpty == false else {
            transferActionErrorMessage = "Select at least one visible torrent."
            return
        }

        let resolvedPath = (path ?? pendingLocationPath).trimmingCharacters(in: .whitespacesAndNewlines)
        guard resolvedPath.isEmpty == false else {
            transferActionErrorMessage = "Location path cannot be empty."
            return
        }

        let directory = URL(fileURLWithPath: resolvedPath, isDirectory: true)
        let didApply = await applyEngineBackedMutations(ids: targetIDs) { id in
            try await torrentEngine.setTorrentLocation(id: id, to: directory)
        } localMutation: { snapshot in
            snapshot.savePath = resolvedPath
        }
        guard didApply else {
            return
        }

        transferActionStatusMessage = targetIDs.count == 1 ? "Updated location." : "Updated locations."
        transferActionErrorMessage = nil
        isSetLocationSheetPresented = false
    }

    func recheckSelectedTorrents() async {
        let targetIDs = visibleSelectedTorrentIDs
        guard targetIDs.isEmpty == false else {
            transferActionErrorMessage = "Select at least one visible torrent."
            return
        }

        let didApply = await applyEngineBackedMutations(ids: targetIDs) { id in
            try await torrentEngine.forceRecheckTorrent(id: id)
        } localMutation: { snapshot in
            snapshot.state = snapshot.isDone ? .checkingUploading : .checkingDownloading
            snapshot.downloadRateBytesPerSecond = 0
            snapshot.uploadRateBytesPerSecond = 0
        }
        guard didApply else {
            return
        }

        transferActionStatusMessage = targetIDs.count == 1 ? "Recheck requested." : "Recheck requested for \(targetIDs.count) torrents."
        transferActionErrorMessage = nil
    }

    func reannounceSelectedTorrents() async {
        let targetIDs = visibleSelectedTorrentIDs
        guard targetIDs.isEmpty == false else {
            transferActionErrorMessage = "Select at least one visible torrent."
            return
        }

        let didApply = await applyEngineBackedMutations(ids: targetIDs) { id in
            try await torrentEngine.forceReannounceTorrent(id: id)
        } localMutation: { snapshot in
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
        guard didApply else {
            return
        }

        transferActionStatusMessage = targetIDs.count == 1 ? "Reannounce requested." : "Reannounce requested for \(targetIDs.count) torrents."
        transferActionErrorMessage = nil
    }

    func moveSelectedTorrentsInQueue(_ move: TorrentQueueMove) async {
        let targetIDs = Set(visibleSelectedTorrentIDs)
        guard targetIDs.isEmpty == false else {
            transferActionErrorMessage = "Select at least one visible torrent."
            return
        }

        let didApply = await applyEngineBackedSideEffects(ids: engineQueueMoveIDs(targetIDs: targetIDs, move: move)) { id in
            try await torrentEngine.moveTorrentInQueue(id: id, move: move)
        }
        guard didApply else {
            return
        }

        applyLocalQueueMove(targetIDs: targetIDs, move: move)
        transferActionStatusMessage = move.title
        transferActionErrorMessage = nil
    }

    func presentSpeedLimitsForSelectedTorrents() {
        guard let torrent = visibleSelectedTorrents.first else {
            return
        }

        pendingDownloadLimitKiB = Self.limitText(fromBytesPerSecond: torrent.limits.downloadLimitBytesPerSecond)
        pendingUploadLimitKiB = Self.limitText(fromBytesPerSecond: torrent.limits.uploadLimitBytesPerSecond)
        transferActionErrorMessage = nil
        isSpeedLimitsSheetPresented = true
    }

    func applyPendingSpeedLimits() async {
        do {
            let downloadLimit = try Self.bytesPerSecond(fromKiBText: pendingDownloadLimitKiB, field: "Download limit")
            let uploadLimit = try Self.bytesPerSecond(fromKiBText: pendingUploadLimitKiB, field: "Upload limit")
            await setLimitsForSelectedTorrents(download: downloadLimit, upload: uploadLimit)
            if transferActionErrorMessage == nil {
                isSpeedLimitsSheetPresented = false
            }
        } catch {
            transferActionStatusMessage = nil
            transferActionErrorMessage = error.localizedDescription
        }
    }

    func setLimitsForSelectedTorrents(download: Int64?, upload: Int64?) async {
        let targetIDs = visibleSelectedTorrentIDs
        guard targetIDs.isEmpty == false else {
            transferActionErrorMessage = "Select at least one visible torrent."
            return
        }

        let limits = TorrentLimitsSnapshot(
            downloadLimitBytesPerSecond: download,
            uploadLimitBytesPerSecond: upload
        )
        let didApply = await applyEngineBackedMutations(ids: targetIDs, preservingMissingWorkflowState: false) { id in
            try await torrentEngine.setTorrentLimits(id: id, limits: limits)
        } localMutation: { snapshot in
            snapshot.limits = limits
        }
        guard didApply else {
            return
        }

        transferActionStatusMessage = "Updated transfer limits."
        transferActionErrorMessage = nil
    }

    func presentShareRulesForSelectedTorrents() {
        guard let torrent = visibleSelectedTorrents.first else {
            return
        }

        pendingShareRatioLimit = Self.ratioText(torrent.shareRules.ratioLimit)
        pendingSeedingTimeLimitMinutes = Self.minutesText(from: torrent.shareRules.seedingTimeLimit)
        pendingStopCondition = torrent.shareRules.stopCondition
        transferActionErrorMessage = nil
        isShareLimitsSheetPresented = true
    }

    func applyPendingShareRules() async {
        do {
            let ratioLimit = try Self.ratioLimit(from: pendingShareRatioLimit)
            let seedingTimeLimit = try Self.seedingTimeLimit(fromMinutesText: pendingSeedingTimeLimitMinutes)
            await setShareRulesForSelectedTorrents(
                ratioLimit: ratioLimit,
                seedingTimeLimit: seedingTimeLimit,
                stopCondition: pendingStopCondition
            )
            if transferActionErrorMessage == nil {
                isShareLimitsSheetPresented = false
            }
        } catch {
            transferActionStatusMessage = nil
            transferActionErrorMessage = error.localizedDescription
        }
    }

    func setShareRulesForSelectedTorrents(ratioLimit: Double?, seedingTimeLimit: TimeInterval?, stopCondition: TorrentStopCondition) async {
        let targetIDs = visibleSelectedTorrentIDs
        guard targetIDs.isEmpty == false else {
            transferActionErrorMessage = "Select at least one visible torrent."
            return
        }

        let shareRules = TorrentShareRuleSnapshot(
            ratioLimit: ratioLimit,
            seedingTimeLimit: seedingTimeLimit,
            stopCondition: stopCondition
        )
        let didApply = await applyEngineBackedMutations(ids: targetIDs, preservingMissingWorkflowState: false) { id in
            try await torrentEngine.setTorrentShareRules(id: id, shareRules: shareRules)
        } localMutation: { snapshot in
            snapshot.shareRules = shareRules
        }
        guard didApply else {
            return
        }

        transferActionStatusMessage = "Updated share limits."
        transferActionErrorMessage = nil
    }

    private static func limitText(fromBytesPerSecond limit: Int64?) -> String {
        guard let limit, limit > 0 else {
            return ""
        }

        return "\(limit / 1_024)"
    }

    private static func ratioText(_ ratio: Double?) -> String {
        guard let ratio, ratio > 0 else {
            return ""
        }

        return TransferFormatters.ratio(ratio)
    }

    private static func minutesText(from timeLimit: TimeInterval?) -> String {
        guard let timeLimit, timeLimit.isFinite, timeLimit > 0 else {
            return ""
        }

        let minutes = (timeLimit / 60).rounded()
        guard minutes < Double(Int.max) else {
            return "\(Int.max)"
        }

        return "\(Int(minutes))"
    }

    private static func bytesPerSecond(fromKiBText text: String, field: String) throws -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else {
            return nil
        }

        guard let value = Int64(trimmed), value >= 0 else {
            throw TransferRuleInputError.invalidNumber(field)
        }

        guard value > 0 else {
            return nil
        }

        let result = value.multipliedReportingOverflow(by: 1_024)
        guard result.overflow == false, result.partialValue <= maximumTorrentLimitBytesPerSecond else {
            throw TransferRuleInputError.invalidNumber(field)
        }

        return result.partialValue
    }

    private static func ratioLimit(from text: String) throws -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else {
            return nil
        }

        guard let value = Double(trimmed), value.isFinite, value >= 0 else {
            throw TransferRuleInputError.invalidNumber("Share ratio limit")
        }

        return value == 0 ? nil : value
    }

    private static func seedingTimeLimit(fromMinutesText text: String) throws -> TimeInterval? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false else {
            return nil
        }

        guard let value = Int(trimmed), value >= 0 else {
            throw TransferRuleInputError.invalidNumber("Seeding time limit")
        }

        guard value > 0 else {
            return nil
        }

        let result = value.multipliedReportingOverflow(by: 60)
        guard result.overflow == false else {
            throw TransferRuleInputError.invalidNumber("Seeding time limit")
        }

        return TimeInterval(result.partialValue)
    }

    private func applyLocalQueueMove(targetIDs: Set<TorrentID>, move: TorrentQueueMove) {
        var reordered = torrents
        switch move {
        case .top:
            let moving = reordered.filter { targetIDs.contains($0.id) }
            reordered.removeAll { targetIDs.contains($0.id) }
            reordered.insert(contentsOf: moving, at: reordered.startIndex)
        case .bottom:
            let moving = reordered.filter { targetIDs.contains($0.id) }
            reordered.removeAll { targetIDs.contains($0.id) }
            reordered.append(contentsOf: moving)
        case .up:
            for index in reordered.indices.dropFirst() where targetIDs.contains(reordered[index].id) && targetIDs.contains(reordered[reordered.index(before: index)].id) == false {
                reordered.swapAt(index, reordered.index(before: index))
            }
        case .down:
            for index in reordered.indices.dropLast().reversed() where targetIDs.contains(reordered[index].id) && targetIDs.contains(reordered[reordered.index(after: index)].id) == false {
                reordered.swapAt(index, reordered.index(after: index))
            }
        }

        torrents = reordered.enumerated().map { index, snapshot in
            var snapshot = snapshot
            snapshot.queue = TorrentQueueSnapshot(
                position: index + 1,
                isForcedStart: snapshot.queue.isForcedStart
            )
            try? persistSnapshot(snapshot, magnetURI: magnetURIsByTorrentID[snapshot.id], savePath: snapshot.savePath)
            return snapshot
        }
        summary = SessionSummary(torrents: torrents)
    }

    private func engineQueueMoveIDs(targetIDs: Set<TorrentID>, move: TorrentQueueMove) -> [TorrentID] {
        switch move {
        case .top:
            return torrents.map(\.id).filter { targetIDs.contains($0) }.reversed()
        case .bottom:
            return torrents.map(\.id).filter { targetIDs.contains($0) }
        case .up:
            var reordered = torrents
            var ids: [TorrentID] = []
            for index in reordered.indices.dropFirst()
                where targetIDs.contains(reordered[index].id)
                && targetIDs.contains(reordered[reordered.index(before: index)].id) == false {
                ids.append(reordered[index].id)
                reordered.swapAt(index, reordered.index(before: index))
            }
            return ids
        case .down:
            var reordered = torrents
            var ids: [TorrentID] = []
            for index in reordered.indices.dropLast().reversed()
                where targetIDs.contains(reordered[index].id)
                && targetIDs.contains(reordered[reordered.index(after: index)].id) == false {
                ids.append(reordered[index].id)
                reordered.swapAt(index, reordered.index(after: index))
            }
            return ids
        }
    }

    func startSelectedTorrent() async {
        let targetTorrents = visibleSelectedTorrents.filter { torrent in
            torrent.state.isStopped && canControlTorrentInEngine(torrent)
        }
        await startTorrents(targetTorrents)
    }

    func toggleStartPauseFromRowDoubleClick(_ id: TorrentID) async {
        guard let torrent = filteredTorrents.first(where: { $0.id == id }) else {
            return
        }

        selectedTorrentID = id
        guard canControlTorrentInEngine(torrent) else {
            return
        }

        if torrent.state.isStopped {
            await startTorrents([torrent])
        } else if torrent.isRunning {
            await pauseTorrents([torrent])
        }
    }

    private func startTorrents(_ targetTorrents: [TorrentSnapshot]) async {
        guard targetTorrents.isEmpty == false else {
            return
        }

        var didFail = false
        for torrent in targetTorrents {
            do {
                try await torrentEngine.startTorrent(id: torrent.id)
                let snapshot = try await torrentEngine.snapshot(for: torrent.id)
                upsertEngineSnapshot(snapshot)
                updateSelectedTorrents(ids: [torrent.id]) { snapshot in
                    snapshot.queue.isForcedStart = false
                }
            } catch where isMissingTorrentError(error, for: torrent.id) {
                engineActionableTorrentIDs.remove(torrent.id)
                didFail = true
                transferActionStatusMessage = nil
                transferActionErrorMessage = String(describing: error)
            } catch {
                transferActionStatusMessage = nil
                transferActionErrorMessage = String(describing: error)
                return
            }
        }

        if didFail == false {
            transferActionErrorMessage = nil
            await logService.append("Started \(targetTorrents.count) torrent(s).", level: .notice, subsystem: "Transfers")
        }
    }

    func forceStartSelectedTorrents() async {
        let targetIDs = visibleSelectedTorrentIDs
        guard targetIDs.isEmpty == false else {
            transferActionErrorMessage = "Select at least one visible torrent."
            return
        }

        let didApply = await applyEngineBackedMutations(ids: targetIDs) { id in
            try await torrentEngine.forceStartTorrent(id: id)
        } localMutation: { snapshot in
            snapshot.state = Self.forcedStartState(for: snapshot)
            snapshot.queue.isForcedStart = true
        }
        guard didApply else {
            return
        }

        transferActionStatusMessage = targetIDs.count == 1 ? "Forced start requested." : "Forced start requested for \(targetIDs.count) torrents."
        transferActionErrorMessage = nil
        await logService.append("Force start requested for \(targetIDs.count) torrent(s).", level: .notice, subsystem: "Transfers")
    }

    func pauseSelectedTorrent() async {
        let targetTorrents = visibleSelectedTorrents.filter { torrent in
            torrent.isRunning && canControlTorrentInEngine(torrent)
        }
        await pauseTorrents(targetTorrents)
    }

    private func pauseTorrents(_ targetTorrents: [TorrentSnapshot]) async {
        guard targetTorrents.isEmpty == false else {
            return
        }

        var didFail = false
        for torrent in targetTorrents {
            do {
                try await torrentEngine.stopTorrent(id: torrent.id)
                let snapshot = try await torrentEngine.snapshot(for: torrent.id)
                upsertEngineSnapshot(snapshot)
                updateSelectedTorrents(ids: [torrent.id]) { snapshot in
                    snapshot.queue.isForcedStart = false
                }
            } catch where isMissingTorrentError(error, for: torrent.id) {
                engineActionableTorrentIDs.remove(torrent.id)
                didFail = true
                transferActionStatusMessage = nil
                transferActionErrorMessage = String(describing: error)
            } catch {
                transferActionStatusMessage = nil
                transferActionErrorMessage = String(describing: error)
                return
            }
        }

        if didFail == false {
            transferActionErrorMessage = nil
            await logService.append("Paused \(targetTorrents.count) torrent(s).", level: .notice, subsystem: "Transfers")
        }
    }

    func removeSelectedTorrent(deletingFiles: Bool) async {
        let targetTorrents = visibleSelectedTorrents
        guard targetTorrents.isEmpty == false else {
            return
        }
        let targetIDs = targetTorrents.map(\.id)

        isRemovingTorrent = true
        removingTorrentIDs.formUnion(targetIDs)
        removeTorrentErrorMessage = nil
        defer {
            isRemovingTorrent = false
            removingTorrentIDs.subtract(targetIDs)
        }

        var completedRemovalIDs = Set<TorrentID>()
        var localFileDeletionIDs = Set(targetIDs)
        for torrent in targetTorrents where shouldRemoveFromActiveEngineSession(torrent) {
            do {
                try await torrentEngine.removeTorrent(id: torrent.id, deletingFiles: deletingFiles)
                localFileDeletionIDs.remove(torrent.id)
                completedRemovalIDs.insert(torrent.id)
            } catch where isMissingTorrentError(error, for: torrent.id) {
                engineActionableTorrentIDs.remove(torrent.id)
                if deletingFiles == false {
                    completedRemovalIDs.insert(torrent.id)
                }
            } catch {
                finalizeRemovedTorrents(ids: targetIDs.filter { completedRemovalIDs.contains($0) })
                removeTorrentErrorMessage = String(describing: error)
                return
            }
        }

        if deletingFiles {
            do {
                try deleteDownloadedFiles(for: targetTorrents, locallyDeletingIDs: localFileDeletionIDs)
                completedRemovalIDs.formUnion(localFileDeletionIDs)
            } catch {
                finalizeRemovedTorrents(ids: targetIDs.filter { completedRemovalIDs.contains($0) })
                removeTorrentErrorMessage = String(describing: error)
                return
            }
        } else {
            completedRemovalIDs.formUnion(targetIDs)
        }

        finalizeRemovedTorrents(ids: targetIDs.filter { completedRemovalIDs.contains($0) })
        isRemoveConfirmationPresented = false
        await logService.append("Removed \(completedRemovalIDs.count) torrent(s).", level: .notice, subsystem: "Transfers")
    }

    func runStatusUpdates() async {
        while Task.isCancelled == false {
            do {
                try await refreshActiveTorrentStatuses()
            } catch is CancellationError {
                return
            } catch {
                await logService.append("Status refresh failed: \(Self.userFacingAddLinkError(error))", level: .warning, subsystem: "Engine")
                // A transient bridge failure should not stop future status polling.
            }

            do {
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch {
                return
            }
        }
    }

    func runWatchedFolderImports(intervalNanoseconds: UInt64 = 10_000_000_000) async {
        while Task.isCancelled == false {
            await scanAndImportWatchedFolders()

            do {
                try await Task.sleep(nanoseconds: intervalNanoseconds)
            } catch {
                return
            }
        }
    }

    func scanAndImportWatchedFolders() async {
        guard let scanSessionSettingsRevision = await latestCompletedSessionSettingsApplyRevisionForWatchedFolderImport() else {
            return
        }

        let rules = preferences.downloads.watchedFolders.filter(\.isEnabled)
        guard rules.isEmpty == false else {
            return
        }

        var importedCount = 0
        var skippedDuplicateCount = 0
        var lastFailureMessage: String?

        for rule in rules {
            do {
                let scopedAccess = try rule.scopedAccess()
                defer { scopedAccess.stopAccessing() }

                let candidates = try await watchedFolderService.scanCandidates(rule)
                for candidate in candidates {
                    guard await shouldContinueWatchedFolderScan(startedAt: scanSessionSettingsRevision) else {
                        return
                    }

                    guard await watchedFolderService.reserveCandidateForImport(candidate) else {
                        continue
                    }

                    do {
                        guard await shouldContinueWatchedFolderScan(
                            startedAt: scanSessionSettingsRevision,
                            releasing: candidate
                        ) else {
                            return
                        }

                        guard var snapshot = try await addWatchedFolderTorrentFile(
                            candidate.request,
                            startedAt: scanSessionSettingsRevision
                        ) else {
                            _ = await shouldContinueWatchedFolderScan(
                                startedAt: scanSessionSettingsRevision,
                                releasing: candidate
                            )
                            return
                        }
                        guard await shouldContinueWatchedFolderScan(
                            startedAt: scanSessionSettingsRevision,
                            releasing: candidate
                        ) else {
                            try? await torrentEngine.removeTorrent(id: snapshot.id, deletingFiles: false)
                            return
                        }
                        try Task.checkCancellation()
                        try await finishWatchedFolderImport(snapshot: &snapshot, candidate: candidate)
                        await watchedFolderService.markCandidateImportSucceeded(candidate)
                        importedCount += 1
                    } catch is CancellationError {
                        await watchedFolderService.markCandidateImportFailed(candidate)
                        return
                    } catch where Self.isDuplicateTorrentError(error) {
                        await watchedFolderService.markCandidateImportSucceeded(candidate)
                        skippedDuplicateCount += 1
                    } catch {
                        await watchedFolderService.markCandidateImportFailed(candidate)
                        lastFailureMessage = Self.userFacingAddLinkError(error)
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                lastFailureMessage = Self.userFacingAddLinkError(error)
            }
        }

        if importedCount > 0 {
            transferActionStatusMessage = importedCount == 1
                ? "Imported 1 torrent from watched folders."
                : "Imported \(importedCount) torrents from watched folders."
            transferActionErrorMessage = nil
        } else if skippedDuplicateCount > 0, lastFailureMessage == nil {
            transferActionStatusMessage = skippedDuplicateCount == 1
                ? "Skipped 1 duplicate torrent from watched folders."
                : "Skipped \(skippedDuplicateCount) duplicate torrents from watched folders."
            transferActionErrorMessage = nil
        } else if let lastFailureMessage {
            transferActionStatusMessage = nil
            transferActionErrorMessage = lastFailureMessage
        }
    }

    private func latestCompletedSessionSettingsApplyRevisionForWatchedFolderImport() async -> Int? {
        while true {
            guard let sessionSettingsApplyChain else {
                return sessionSettingsApplyChainRevision
            }

            let revision = sessionSettingsApplyChainRevision
            let didApply = await sessionSettingsApplyChain.value
            guard revision == sessionSettingsApplyChainRevision else {
                continue
            }

            return didApply ? revision : nil
        }
    }

    private func shouldContinueWatchedFolderScan(
        startedAt revision: Int,
        releasing candidate: WatchedTorrentCandidate? = nil
    ) async -> Bool {
        guard let latestRevision = await latestCompletedSessionSettingsApplyRevisionForWatchedFolderImport() else {
            if let candidate {
                await watchedFolderService.markCandidateImportFailed(candidate)
            }
            return false
        }
        guard latestRevision == revision else {
            if let candidate {
                await watchedFolderService.markCandidateImportFailed(candidate)
            }
            Task { [weak self] in
                await self?.scanAndImportWatchedFolders()
            }
            return false
        }
        return true
    }

    private func addWatchedFolderTorrentFile(
        _ request: AddTorrentFileEngineRequest,
        startedAt revision: Int
    ) async throws -> TorrentSnapshot? {
        let previousEngineOperation = sessionSettingsEngineOperationChain
        let task = Task { [weak self] () throws -> TorrentSnapshot? in
            _ = await previousEngineOperation?.result
            guard let self else {
                throw CancellationError()
            }
            guard self.sessionSettingsApplyChainRevision == revision else {
                return nil
            }
            let snapshot = try await self.torrentEngine.addTorrentFile(request)
            guard self.sessionSettingsApplyChainRevision == revision else {
                try? await self.torrentEngine.removeTorrent(id: snapshot.id, deletingFiles: false)
                return nil
            }
            return snapshot
        }
        sessionSettingsEngineOperationChain = Task {
            _ = await task.result
        }
        return try await task.value
    }

    private func finishWatchedFolderImport(snapshot: inout TorrentSnapshot, candidate: WatchedTorrentCandidate) async throws {
        snapshot.savePath = snapshot.savePath ?? candidate.request.saveDirectory.path
        upsert(snapshot)
        engineActionableTorrentIDs.insert(snapshot.id)
        try persistSnapshot(snapshot, magnetURI: nil, savePath: snapshot.savePath)
        selectedTorrentID = snapshot.id
        selectedFilterID = .all

        try? await refreshActiveTorrentStatuses()
    }

    private static var defaultSortOrder: [KeyPathComparator<TorrentSnapshot>] {
        [
            KeyPathComparator(
                \TorrentSnapshot.name,
                comparator: String.StandardComparator.localizedStandard,
                order: .forward
            )
        ]
    }

    private var activeSortOrder: [KeyPathComparator<TorrentSnapshot>] {
        sortOrder.isEmpty ? Self.defaultSortOrder : sortOrder
    }

    private func count(_ state: TorrentState) -> Int {
        torrents.filter { $0.state == state }.count
    }

    private var selectedTorrent: TorrentSnapshot? {
        guard let selectedTorrentID = primarySelectedTorrentID else {
            return nil
        }

        return torrents.first { $0.id == selectedTorrentID }
    }

    private var visibleSelectedTorrent: TorrentSnapshot? {
        guard let selectedTorrentID = primaryVisibleSelectedTorrentID else {
            return nil
        }

        return filteredTorrents.first { $0.id == selectedTorrentID }
    }

    private var visibleSelectedTorrents: [TorrentSnapshot] {
        filteredTorrents.filter { selectedTorrentIDs.contains($0.id) }
    }

    private var visibleSelectedTorrentIDs: [TorrentID] {
        visibleSelectedTorrents.map(\.id)
    }

    private var onlyVisibleSelectedTorrent: TorrentSnapshot? {
        let selectedTorrents = visibleSelectedTorrents
        guard selectedTorrents.count == 1 else {
            return nil
        }

        return selectedTorrents[0]
    }

    private var primarySelectedTorrentID: TorrentID? {
        torrents.first { selectedTorrentIDs.contains($0.id) }?.id
    }

    private var primaryVisibleSelectedTorrentID: TorrentID? {
        filteredTorrents.first { selectedTorrentIDs.contains($0.id) }?.id
    }

    private func canControlTorrentInEngine(_ torrent: TorrentSnapshot) -> Bool {
        engineActionableTorrentIDs.contains(torrent.id)
    }

    private func shouldRemoveFromActiveEngineSession(_ torrent: TorrentSnapshot) -> Bool {
        return canControlTorrentInEngine(torrent)
    }

    private func copyValue(for torrent: TorrentSnapshot, payload: TransferCopyPayload) -> String? {
        switch payload {
        case .name:
            torrent.name
        case .infoHash:
            infoHash(for: torrent.id)
        case .magnetURI:
            magnetURI(for: torrent)
        case .torrentID:
            torrent.id.rawValue
        case .contentPath:
            contentPath(for: torrent)
        }
    }

    private func contentPath(for torrent: TorrentSnapshot) -> String? {
        if let savePath = torrent.savePath, savePath.isEmpty == false {
            return savePath
        }

        if let savePath = savePathsByTorrentID[torrent.id], savePath.isEmpty == false {
            return savePath
        }

        return nil
    }

    private func infoHash(for id: TorrentID) -> String {
        let prefix = "btih:"
        if id.rawValue.lowercased().hasPrefix(prefix) {
            return String(id.rawValue.dropFirst(prefix.count))
        }

        return id.rawValue
    }

    private func magnetURI(for torrent: TorrentSnapshot) -> String? {
        if let magnetURI = magnetURIsByTorrentID[torrent.id], magnetURI.isEmpty == false {
            return magnetURI
        }

        let prefix = "btih:"
        guard torrent.id.rawValue.lowercased().hasPrefix(prefix) else {
            return nil
        }

        var components = URLComponents()
        components.scheme = "magnet"
        components.queryItems = [
            URLQueryItem(name: "xt", value: "urn:btih:\(infoHash(for: torrent.id))"),
            URLQueryItem(name: "dn", value: torrent.name)
        ] + torrent.trackers.map { URLQueryItem(name: "tr", value: $0.url) }

        return components.string
    }

    private func updateSelectedTorrents(ids: [TorrentID], mutation: (inout TorrentSnapshot) -> Void) {
        let targetIDs = Set(ids)
        guard targetIDs.isEmpty == false else {
            return
        }

        for index in torrents.indices where targetIDs.contains(torrents[index].id) {
            mutation(&torrents[index])
            if let savePath = torrents[index].savePath, savePath.isEmpty == false {
                savePathsByTorrentID[torrents[index].id] = savePath
            }
            try? persistSnapshot(
                torrents[index],
                magnetURI: magnetURIsByTorrentID[torrents[index].id],
                savePath: torrents[index].savePath
            )
        }

        summary = SessionSummary(torrents: torrents)
    }

    private func applyEngineBackedMutations(
        ids: [TorrentID],
        preservingMissingWorkflowState: Bool = true,
        engineMutation: (TorrentID) async throws -> TorrentSnapshot,
        localMutation: (inout TorrentSnapshot) -> Void
    ) async -> Bool {
        for id in ids {
            if engineActionableTorrentIDs.contains(id) {
                do {
                    let snapshot = try await engineMutation(id)
                    upsertEngineSnapshot(snapshot, preservingMissingWorkflowState: preservingMissingWorkflowState)
                    continue
                } catch where shouldFallbackTransferCommand(after: error, id: id) {
                    if isMissingTorrentError(error, for: id) {
                        engineActionableTorrentIDs.remove(id)
                    }
                } catch {
                    transferActionStatusMessage = nil
                    transferActionErrorMessage = String(describing: error)
                    return false
                }
            }

            updateSelectedTorrents(ids: [id], mutation: localMutation)
        }

        return true
    }

    private func applyEngineBackedSideEffects(
        ids: [TorrentID],
        engineAction: (TorrentID) async throws -> TorrentSnapshot
    ) async -> Bool {
        for id in ids where engineActionableTorrentIDs.contains(id) {
            do {
                let snapshot = try await engineAction(id)
                upsertEngineSnapshot(snapshot)
            } catch where shouldFallbackTransferCommand(after: error, id: id) {
                if isMissingTorrentError(error, for: id) {
                    engineActionableTorrentIDs.remove(id)
                }
            } catch {
                transferActionStatusMessage = nil
                transferActionErrorMessage = String(describing: error)
                return false
            }
        }

        return true
    }

    private func isMissingTorrentError(_ error: any Error, for id: TorrentID) -> Bool {
        guard let engineError = error as? TorrentEngineError,
              case let .rejected(.missingTorrent(missingID)) = engineError else {
            return false
        }

        return missingID == id
    }

    private func shouldFallbackTransferCommand(after error: any Error, id: TorrentID) -> Bool {
        if isMissingTorrentError(error, for: id) {
            return true
        }

        guard let engineError = error as? TorrentEngineError else {
            return false
        }

        return engineError == .unimplemented
    }

    private func finalizeRemovedTorrents(ids: [TorrentID]) {
        guard ids.isEmpty == false else {
            return
        }

        for id in ids {
            removedTorrentIDs.insert(id)
            removeLocalTorrent(id: id)
        }

        for id in ids {
            do {
                try downloadRecordStore?.delete(id: id)
                pendingRecordDeletionIDs.remove(id)
            } catch {
                pendingRecordDeletionIDs.insert(id)
                removeTorrentErrorMessage = String(describing: error)
            }
        }
    }

    private func removeLocalTorrent(id: TorrentID) {
        let visibleIDs = filteredTorrents.map(\.id)
        let nextSelectedID = nextSelection(afterRemoving: id, from: visibleIDs)
        let removedWasSelected = selectedTorrentIDs.contains(id)

        torrents.removeAll { $0.id == id }
        persistedTorrentIDs.remove(id)
        engineActionableTorrentIDs.remove(id)
        magnetURIsByTorrentID.removeValue(forKey: id)
        savePathsByTorrentID.removeValue(forKey: id)
        downloadedFileMetadataByTorrentID.removeValue(forKey: id)
        if removedWasSelected {
            selectedTorrentID = nextSelectedID
        } else {
            selectedTorrentIDs.remove(id)
        }
        notifiedCompletedTorrentIDs.remove(id)

        summary = SessionSummary(torrents: torrents)
    }

    private func nextSelection(afterRemoving id: TorrentID, from visibleIDs: [TorrentID]) -> TorrentID? {
        guard let removedIndex = visibleIDs.firstIndex(of: id) else {
            return nil
        }

        let nextIndex = visibleIDs.index(after: removedIndex)
        if nextIndex < visibleIDs.endIndex {
            return visibleIDs[nextIndex]
        }

        return visibleIDs[..<removedIndex].last
    }

    private func matchesSelectedFilter(_ torrent: TorrentSnapshot) -> Bool {
        switch selectedFilterID {
        case .all:
            true
        case .downloading:
            torrent.state.isDownloading
        case .seeding:
            torrent.state.isUploading
        case .completed:
            torrent.state.isCompleted
        case .running:
            torrent.isRunning
        case .stopped:
            torrent.state.isStopped
        case .paused:
            torrent.state.isStopped
        case .active:
            torrent.hasTransferActivity
        case .inactive:
            torrent.hasTransferActivity == false
        case .stalled:
            torrent.state.isStalled
        case .stalledUploading:
            torrent.state == .stalledUploading
        case .stalledDownloading:
            torrent.state == .stalledDownloading
        case .checking:
            torrent.state.isChecking
        case .moving:
            torrent.state == .moving
        case .errored:
            torrent.state == .error || torrent.state == .missingFiles
        case .uncategorized:
            torrent.category.isEmpty
        case let .category(category):
            torrent.category == category
        case .untagged:
            torrent.tags.isEmpty
        case let .tag(tag):
            torrent.tags.contains(tag)
        }
    }

    private func matchesSearch(_ torrent: TorrentSnapshot) -> Bool {
        let trimmedSearch = searchText.trimmingCharacters(in: .whitespacesAndNewlines)

        guard trimmedSearch.isEmpty == false else {
            return true
        }

        return torrent.name.localizedStandardContains(trimmedSearch)
            || torrent.category.localizedStandardContains(trimmedSearch)
            || torrent.tags.contains { $0.localizedStandardContains(trimmedSearch) }
    }

    @discardableResult
    private func upsert(_ snapshot: TorrentSnapshot, preservingMissingWorkflowState: Bool = true) -> TorrentSnapshot {
        removedTorrentIDs.remove(snapshot.id)
        pendingRecordDeletionIDs.remove(snapshot.id)

        let updatedSnapshot: TorrentSnapshot
        let previousSnapshot: TorrentSnapshot?
        if let index = torrents.firstIndex(where: { $0.id == snapshot.id }) {
            var mergedSnapshot = snapshot
            let existingSnapshot = torrents[index]
            previousSnapshot = existingSnapshot
            mergedSnapshot.savePath = mergedSnapshot.savePath ?? existingSnapshot.savePath
            if mergedSnapshot.category.isEmpty {
                mergedSnapshot.category = existingSnapshot.category
            }
            if mergedSnapshot.tags.isEmpty {
                mergedSnapshot.tags = existingSnapshot.tags
            }
            if mergedSnapshot.trackers.isEmpty {
                mergedSnapshot.trackers = existingSnapshot.trackers
            }
            if mergedSnapshot.files.isEmpty {
                mergedSnapshot.files = existingSnapshot.files
            }
            if mergedSnapshot.peers.isEmpty {
                mergedSnapshot.peers = existingSnapshot.peers
            }
            if mergedSnapshot.webSeeds.isEmpty {
                mergedSnapshot.webSeeds = existingSnapshot.webSeeds
            }
            mergedSnapshot.pieceAvailability = mergedSnapshot.pieceAvailability ?? existingSnapshot.pieceAvailability
            if preservingMissingWorkflowState, mergedSnapshot.limits == .unlimited {
                mergedSnapshot.limits = existingSnapshot.limits
            }
            if preservingMissingWorkflowState, mergedSnapshot.queue == .none, mergedSnapshot.state.isStopped == false {
                mergedSnapshot.queue = existingSnapshot.queue
            }
            if preservingMissingWorkflowState, mergedSnapshot.shareRules == .defaults {
                mergedSnapshot.shareRules = existingSnapshot.shareRules
            }
            mergedSnapshot.resumeData = mergedSnapshot.resumeData ?? existingSnapshot.resumeData
            torrents[index] = mergedSnapshot
            updatedSnapshot = mergedSnapshot
        } else {
            previousSnapshot = nil
            torrents.append(snapshot)
            updatedSnapshot = snapshot
        }

        if let savePath = updatedSnapshot.savePath, savePath.isEmpty == false {
            savePathsByTorrentID[updatedSnapshot.id] = savePath
            let downloadedFiles = DownloadedFileMetadata.metadata(for: updatedSnapshot, savePath: savePath)
            if downloadedFiles.isEmpty == false {
                downloadedFileMetadataByTorrentID[updatedSnapshot.id] = downloadedFiles
            }
        }

        summary = SessionSummary(torrents: torrents)
        notifyFinishedTorrentIfNeeded(previous: previousSnapshot, current: updatedSnapshot)
        return updatedSnapshot
    }

    private func notifyFinishedTorrentIfNeeded(previous: TorrentSnapshot?, current: TorrentSnapshot) {
        guard current.state.isCompleted else {
            return
        }

        guard previous?.state.isCompleted != true else {
            return
        }

        guard notifiedCompletedTorrentIDs.insert(current.id).inserted else {
            return
        }

        let preferences = preferences.macOSIntegration
        let platformIntegrationService = platformIntegrationService
        Task {
            await platformIntegrationService.notify(
                title: "Torrent Finished",
                body: current.name,
                preferences: preferences
            )
        }
    }

    private func updateKnownSavePaths(from snapshots: [TorrentSnapshot]) {
        for snapshot in snapshots {
            guard let savePath = snapshot.savePath, savePath.isEmpty == false else {
                continue
            }
            savePathsByTorrentID[snapshot.id] = savePath
        }
    }

    private func applyRestorableRecordMetadata(_ records: [RestorableDownloadRecord]) {
        for record in records {
            if let magnetURI = record.magnetURI, magnetURI.isEmpty == false {
                magnetURIsByTorrentID[record.snapshot.id] = magnetURI
            }
            if record.savePath.isEmpty == false {
                savePathsByTorrentID[record.snapshot.id] = record.savePath
            }
            if record.downloadedFiles.isEmpty == false {
                downloadedFileMetadataByTorrentID[record.snapshot.id] = record.downloadedFiles
            }
        }
    }

    private func restorableMagnetURI(for record: RestorableDownloadRecord) -> String? {
        if let magnetURI = record.magnetURI, magnetURI.isEmpty == false {
            return magnetURI
        }

        return magnetURI(for: record.snapshot)
    }

    private func recordSpeedSample(summary: SessionSummary, at date: Date = Date()) {
        appendSpeedSample(summary: summary, at: date)

        let statisticsService = statisticsService
        Task {
            await statisticsService.record(summary: summary, at: date)
        }
    }

    private func appendLog(_ message: String, level: AppLogLevel = .info, subsystem: String? = nil) {
        let logService = logService
        Task {
            await logService.append(message, level: level, subsystem: subsystem)
        }
    }

    private func appendSpeedSample(summary: SessionSummary, at date: Date = Date()) {
        speedSamples.append(
            SessionSpeedSampleState(
                timestamp: date,
                downloadRateBytesPerSecond: summary.downloadRateBytesPerSecond,
                uploadRateBytesPerSecond: summary.uploadRateBytesPerSecond
            )
        )

        if speedSamples.count > Self.maximumSpeedSampleCount {
            speedSamples.removeFirst(speedSamples.count - Self.maximumSpeedSampleCount)
        }
    }

    private static func forcedStartState(for snapshot: TorrentSnapshot) -> TorrentState {
        if snapshot.isDone {
            return .forcedUploading
        }
        if snapshot.sizeBytes == 0 || snapshot.state == .downloadingMetadata || snapshot.state == .forcedDownloadingMetadata {
            return .forcedDownloadingMetadata
        }
        return .forcedDownloading
    }

    func refreshActiveTorrentStatuses() async throws {
        retryPendingRecordDeletions()
        let snapshots = try await torrentEngine.refreshSnapshots()
        for snapshot in snapshots where shouldSuppressEvents(for: snapshot.id) == false {
            upsertEngineSnapshot(snapshot)
        }
        if snapshots.isEmpty == false {
            let date = Date()
            appendSpeedSample(summary: summary, at: date)
            await statisticsService.record(summary: summary, at: date)
        }
    }

    private func upsertEngineSnapshot(_ snapshot: TorrentSnapshot, preservingMissingWorkflowState: Bool = true) {
        let updatedSnapshot = upsert(snapshot, preservingMissingWorkflowState: preservingMissingWorkflowState)
        engineActionableTorrentIDs.insert(updatedSnapshot.id)
        try? persistSnapshot(updatedSnapshot, magnetURI: nil, savePath: updatedSnapshot.savePath)
    }

    private func persistSnapshot(_ snapshot: TorrentSnapshot, magnetURI: String?, savePath: String?) throws {
        guard let downloadRecordStore else {
            return
        }

        if let magnetURI {
            magnetURIsByTorrentID[snapshot.id] = magnetURI
        }
        persistedTorrentIDs.insert(snapshot.id)

        let resolvedSavePath = savePath ?? savePathsByTorrentID[snapshot.id]
        guard let resolvedSavePath, resolvedSavePath.isEmpty == false else {
            return
        }

        savePathsByTorrentID[snapshot.id] = resolvedSavePath
        let downloadedFiles = DownloadedFileMetadata.metadata(for: snapshot, savePath: resolvedSavePath)
        if downloadedFiles.isEmpty == false {
            downloadedFileMetadataByTorrentID[snapshot.id] = downloadedFiles
        }
        try downloadRecordStore.upsert(
            snapshot,
            magnetURI: magnetURIsByTorrentID[snapshot.id],
            savePath: resolvedSavePath
        )
    }

    private func shouldSuppressEvents(for id: TorrentID) -> Bool {
        removingTorrentIDs.contains(id) || removedTorrentIDs.contains(id)
    }

    private func retryPendingRecordDeletions() {
        guard let downloadRecordStore else {
            pendingRecordDeletionIDs.removeAll()
            return
        }

        for id in Array(pendingRecordDeletionIDs) {
            do {
                try downloadRecordStore.delete(id: id)
                pendingRecordDeletionIDs.remove(id)
            } catch {
                removeTorrentErrorMessage = String(describing: error)
            }
        }
    }

    private static func fetchRestorableRecords(from downloadRecordStore: (any DownloadRecordStoring)?) -> [RestorableDownloadRecord] {
        guard let downloadRecordStore else {
            return []
        }

        return (try? downloadRecordStore.fetchRestorableRecords()) ?? []
    }

    private func deleteDownloadedFiles(for torrents: [TorrentSnapshot], locallyDeletingIDs: Set<TorrentID>) throws {
        let downloadedFiles = torrents
            .filter { locallyDeletingIDs.contains($0.id) }
            .flatMap { downloadedFileMetadata(for: $0) }
        try Self.deleteDownloadedFiles(downloadedFiles)
    }

    private func downloadedFileMetadata(for torrent: TorrentSnapshot) -> [DownloadedFileMetadata] {
        if let downloadedFiles = downloadedFileMetadataByTorrentID[torrent.id], downloadedFiles.isEmpty == false {
            return downloadedFiles
        }

        let savePath = torrent.savePath ?? savePathsByTorrentID[torrent.id]
        guard let savePath else {
            return []
        }

        return DownloadedFileMetadata.metadata(for: torrent, savePath: savePath)
    }

    private static func deleteDownloadedFiles(_ downloadedFiles: [DownloadedFileMetadata]) throws {
        let fileManager = FileManager.default
        var visitedPaths = Set<String>()

        for downloadedFile in downloadedFiles {
            let fileURL = downloadedFile.fileURL.standardizedFileURL
            guard visitedPaths.insert(fileURL.path).inserted else {
                continue
            }

            guard fileManager.fileExists(atPath: fileURL.path) else {
                continue
            }

            try fileManager.removeItem(at: fileURL)
        }
    }

    private static func shouldStartRestoredTorrent(_ snapshot: TorrentSnapshot) -> Bool {
        snapshot.state.isStopped == false
    }

    private static func restoredEngineSnapshot(_ engineSnapshot: TorrentSnapshot, preserving persistedSnapshot: TorrentSnapshot) -> TorrentSnapshot {
        var restoredSnapshot = mergedSnapshot(primary: engineSnapshot, secondary: persistedSnapshot)
        if engineSnapshot.sizeBytes == 0, persistedSnapshot.sizeBytes > 0 {
            restoredSnapshot.sizeBytes = persistedSnapshot.sizeBytes
            restoredSnapshot.progress = persistedSnapshot.progress
            restoredSnapshot.files = persistedSnapshot.files
            restoredSnapshot.pieceAvailability = persistedSnapshot.pieceAvailability
        }
        return restoredSnapshot
    }

    private static func mergedSnapshots(primary: [TorrentSnapshot], secondary: [TorrentSnapshot]) -> [TorrentSnapshot] {
        var snapshots = primary
        var indexesByID = Dictionary(uniqueKeysWithValues: primary.enumerated().map { ($0.element.id, $0.offset) })

        for snapshot in secondary {
            if let index = indexesByID[snapshot.id] {
                snapshots[index] = mergedSnapshot(primary: snapshots[index], secondary: snapshot)
            } else {
                indexesByID[snapshot.id] = snapshots.endIndex
                snapshots.append(snapshot)
            }
        }

        return snapshots
    }

    private static func mergedSnapshot(primary: TorrentSnapshot, secondary: TorrentSnapshot) -> TorrentSnapshot {
        var mergedSnapshot = primary
        mergedSnapshot.savePath = mergedSnapshot.savePath ?? secondary.savePath
        if mergedSnapshot.category.isEmpty {
            mergedSnapshot.category = secondary.category
        }
        if mergedSnapshot.tags.isEmpty {
            mergedSnapshot.tags = secondary.tags
        }
        if mergedSnapshot.trackers.isEmpty {
            mergedSnapshot.trackers = secondary.trackers
        }
        if mergedSnapshot.files.isEmpty {
            mergedSnapshot.files = secondary.files
        }
        if mergedSnapshot.peers.isEmpty {
            mergedSnapshot.peers = secondary.peers
        }
        if mergedSnapshot.webSeeds.isEmpty {
            mergedSnapshot.webSeeds = secondary.webSeeds
        }
        mergedSnapshot.pieceAvailability = mergedSnapshot.pieceAvailability ?? secondary.pieceAvailability
        if mergedSnapshot.limits == .unlimited {
            mergedSnapshot.limits = secondary.limits
        }
        if mergedSnapshot.queue == .none, mergedSnapshot.state.isStopped == false {
            mergedSnapshot.queue = secondary.queue
        }
        if mergedSnapshot.shareRules == .defaults {
            mergedSnapshot.shareRules = secondary.shareRules
        }
        mergedSnapshot.resumeData = mergedSnapshot.resumeData ?? secondary.resumeData
        return mergedSnapshot
    }

    private var categoryFilters: [SidebarFilter] {
        let categories = Dictionary(grouping: torrents.filter { $0.category.isEmpty == false }, by: \.category)
        var filters = [
            SidebarFilter(
                section: "Categories",
                kind: .uncategorized,
                title: "Uncategorized",
                systemImage: "folder",
                count: torrents.filter { $0.category.isEmpty }.count
            )
        ]

        filters.append(contentsOf: categories.keys.sorted().map { category in
            SidebarFilter(
                section: "Categories",
                kind: .category(category),
                title: category,
                systemImage: "folder.fill",
                count: categories[category]?.count ?? 0
            )
        })

        return filters
    }

    private var tagFilters: [SidebarFilter] {
        var counts: [String: Int] = [:]
        for torrent in torrents {
            for tag in torrent.tags {
                counts[tag, default: 0] += 1
            }
        }

        var filters = [
            SidebarFilter(
                section: "Tags",
                kind: .untagged,
                title: "Untagged",
                systemImage: "tag",
                count: torrents.filter(\.tags.isEmpty).count
            )
        ]

        filters.append(contentsOf: counts.keys.sorted().map { tag in
            SidebarFilter(
                section: "Tags",
                kind: .tag(tag),
                title: tag,
                systemImage: "tag.fill",
                count: counts[tag] ?? 0
            )
        })

        return filters
    }

    private var pendingTags: Set<String> {
        TagListFormatter.tags(from: pendingTagsText)
    }

    private func resetPendingAddOptionsFromPreferences() {
        pendingSavePath = preferences.downloads.defaultSavePath
        pendingStartPaused = preferences.downloads.startTransfersAfterAdding == false
        pendingCategory = preferences.downloads.defaultCategory
        pendingTagsText = TagListFormatter.displayText(from: preferences.downloads.defaultTags)
    }

    private func resolvedPendingSaveDirectory() throws -> URL {
        let trimmedSavePath = pendingSavePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedSavePath.isEmpty == false {
            return URL(fileURLWithPath: trimmedSavePath, isDirectory: true)
        }

        return try downloadsDirectoryProvider()
    }
}

private enum TransferRuleInputError: LocalizedError {
    case invalidNumber(String)

    var errorDescription: String? {
        switch self {
        case let .invalidNumber(field):
            "\(field) must be zero, blank, or a positive number."
        }
    }
}
