import Foundation
import Observation

enum RSSSidebarSelection: Hashable, Identifiable, Sendable {
    case all
    case unread
    case folder(RSSFolder.ID)
    case feed(RSSFeedSubscription.ID)

    var id: String {
        switch self {
        case .all:
            "all"
        case .unread:
            "unread"
        case let .folder(id):
            "folder-\(id.uuidString)"
        case let .feed(id):
            "feed-\(id.uuidString)"
        }
    }
}

enum RSSViewModelError: Error, LocalizedError, Equatable, Sendable {
    case emptyTitle
    case invalidFeedURL
    case duplicateFeed(URL)
    case missingArticleSource
    case addUnavailable

    var errorDescription: String? {
        switch self {
        case .emptyTitle:
            "Enter a name."
        case .invalidFeedURL:
            "Enter a valid RSS feed URL."
        case let .duplicateFeed(url):
            "A feed for \(url.absoluteString) already exists."
        case .missingArticleSource:
            "The selected article does not include a torrent or magnet link."
        case .addUnavailable:
            "RSS downloads are not connected to the torrent workflow."
        }
    }
}

struct RSSArticleListItem: Identifiable, Equatable, Hashable, Sendable {
    var feedID: RSSFeedSubscription.ID
    var feedTitle: String
    var article: RSSArticle

    var id: String {
        "\(feedID.uuidString)::\(article.id)"
    }
}

@MainActor
@Observable
final class RSSViewModel {
    typealias AddArticleAction = @MainActor (RSSArticle) async throws -> Void
    typealias AutoDownloadAddAction = @MainActor (RSSArticle, RSSAutoDownloadAddOptions) async throws -> Void

    @ObservationIgnored private let repository: RSSRepository
    @ObservationIgnored private let refreshService: any RSSFeedRefreshing
    @ObservationIgnored private let autoDownloadService: RSSAutoDownloadService
    @ObservationIgnored private var proxyConfigurationProvider: @MainActor () -> NetworkProxyConfiguration?
    @ObservationIgnored var onAddArticleToTransfers: AddArticleAction?
    @ObservationIgnored var onAutoDownloadArticleToTransfers: AutoDownloadAddAction?

    var library: RSSLibrarySnapshot
    var autoDownloadState: RSSAutoDownloadState
    var selectedSidebarSelection: RSSSidebarSelection? = .all
    var selectedArticleID: RSSArticleListItem.ID?
    var selectedAutoDownloadRuleID: RSSAutoDownloadRule.ID?
    var articleSearchText = ""
    var isAddFeedSheetPresented = false
    var isAddFolderSheetPresented = false
    var isAutoDownloaderSheetPresented = false
    var pendingFeedURL = ""
    var pendingFeedTitle = ""
    var pendingFolderTitle = ""
    var pendingNewFolderTitle = ""
    var autoDownloadRulesJSON = ""
    var defaultAutoDownloadAddOptions: RSSAutoDownloadAddOptions
    var statusMessage: String?
    var errorMessage: String?
    private(set) var isRefreshing = false
    private(set) var isAutoDownloading = false
    private(set) var hasLoaded = false

    init(
        repository: RSSRepository = RSSRepository(),
        refreshService: any RSSFeedRefreshing = RSSFeedRefreshService(),
        autoDownloadService: RSSAutoDownloadService = RSSAutoDownloadService(),
        proxyConfigurationProvider: @escaping @MainActor () -> NetworkProxyConfiguration? = { nil },
        initialLibrary: RSSLibrarySnapshot = .empty,
        initialAutoDownloadState: RSSAutoDownloadState = .defaults,
        defaultAutoDownloadAddOptions: RSSAutoDownloadAddOptions = RSSAutoDownloadAddOptions(savePath: ""),
        onAddArticleToTransfers: AddArticleAction? = nil,
        onAutoDownloadArticleToTransfers: AutoDownloadAddAction? = nil
    ) {
        self.repository = repository
        self.refreshService = refreshService
        self.autoDownloadService = autoDownloadService
        self.proxyConfigurationProvider = proxyConfigurationProvider
        self.library = Self.normalized(initialLibrary)
        self.autoDownloadState = RSSAutoDownloadState(
            isProcessingEnabled: initialAutoDownloadState.isProcessingEnabled,
            rules: initialAutoDownloadState.rules.sortedByPriority()
        )
        self.defaultAutoDownloadAddOptions = defaultAutoDownloadAddOptions
        self.onAddArticleToTransfers = onAddArticleToTransfers
        self.onAutoDownloadArticleToTransfers = onAutoDownloadArticleToTransfers
        selectFirstVisibleArticleIfNeeded()
    }

    func setProxyConfigurationProvider(_ provider: @escaping @MainActor () -> NetworkProxyConfiguration?) {
        proxyConfigurationProvider = provider
    }

    var folders: [RSSFolder] {
        library.folders.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var feeds: [RSSFeedSubscription] {
        library.feeds.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var totalUnreadCount: Int {
        library.unreadCount
    }

    var visibleArticles: [RSSArticleListItem] {
        let selectedFeeds = feedsForSelectedSidebar()
        let query = articleSearchText.trimmingCharacters(in: .whitespacesAndNewlines)

        return selectedFeeds
            .flatMap { feed in
                feed.articles.map { article in
                    RSSArticleListItem(feedID: feed.id, feedTitle: feed.title, article: article)
                }
            }
            .filter { item in
                guard query.isEmpty == false else {
                    return true
                }

                let article = item.article
                return article.title.localizedCaseInsensitiveContains(query)
                    || article.author?.localizedCaseInsensitiveContains(query) == true
                    || article.summary?.localizedCaseInsensitiveContains(query) == true
            }
            .sorted { lhs, rhs in
                switch (lhs.article.publishedAt, rhs.article.publishedAt) {
                case let (lhsDate?, rhsDate?):
                    lhsDate > rhsDate
                case (.some, nil):
                    true
                case (nil, .some):
                    false
                case (nil, nil):
                    lhs.article.title.localizedStandardCompare(rhs.article.title) == .orderedAscending
                }
            }
    }

    var selectedArticleItem: RSSArticleListItem? {
        guard let selectedArticleID else {
            return nil
        }

        return visibleArticles.first { $0.id == selectedArticleID }
    }

    var selectedArticle: RSSArticle? {
        selectedArticleItem?.article
    }

    var canAddSelectedArticleToTransfers: Bool {
        selectedArticle?.torrentSource != nil && isRefreshing == false
    }

    func load() async {
        library = Self.normalized(await repository.load())
        autoDownloadState = await repository.loadAutoDownloadState()
        selectedAutoDownloadRuleID = autoDownloadState.rules.first?.id
        hasLoaded = true
        selectFirstVisibleArticleIfNeeded()
    }

    func selectSidebar(_ selection: RSSSidebarSelection) {
        selectedSidebarSelection = selection
        selectFirstVisibleArticleIfNeeded(force: true)
    }

    func unreadCount(for folder: RSSFolder) -> Int {
        library.feeds
            .filter { $0.folderID == folder.id }
            .reduce(0) { $0 + $1.unreadCount }
    }

    func feeds(in folderID: RSSFolder.ID?) -> [RSSFeedSubscription] {
        feeds.filter { $0.folderID == folderID }
    }

    func feedTitle(containing article: RSSArticle) -> String {
        library.feeds.first { feed in
            feed.articles.contains { $0.id == article.id }
        }?.title ?? "Feed"
    }

    func presentAddFeedSheet(folderID: RSSFolder.ID? = nil) {
        errorMessage = nil
        pendingFeedURL = ""
        pendingFeedTitle = ""
        if case let .folder(selectedFolderID) = selectedSidebarSelection {
            pendingFolderTitle = folderTitle(for: selectedFolderID) ?? ""
        } else if let folderID {
            pendingFolderTitle = folderTitle(for: folderID) ?? ""
        } else {
            pendingFolderTitle = ""
        }
        isAddFeedSheetPresented = true
    }

    func presentAddFolderSheet() {
        errorMessage = nil
        pendingNewFolderTitle = ""
        isAddFolderSheetPresented = true
    }

    func addPendingFeed() async {
        do {
            _ = try await addFeed(
                urlString: pendingFeedURL,
                title: pendingFeedTitle,
                folderTitle: pendingFolderTitle
            )
            isAddFeedSheetPresented = false
            pendingFeedURL = ""
            pendingFeedTitle = ""
            pendingFolderTitle = ""
        } catch {
            errorMessage = Self.userFacingError(error)
        }
    }

    func addPendingFolder() async {
        do {
            _ = try await addFolder(title: pendingNewFolderTitle)
            pendingNewFolderTitle = ""
            isAddFolderSheetPresented = false
        } catch {
            errorMessage = Self.userFacingError(error)
        }
    }

    @discardableResult
    func addFolder(title: String) async throws -> RSSFolder {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedTitle.isEmpty == false else {
            throw RSSViewModelError.emptyTitle
        }

        let folder = RSSFolder(title: trimmedTitle)
        library.folders.append(folder)
        library = Self.normalized(library)
        selectedSidebarSelection = .folder(folder.id)
        await repository.save(library)
        statusMessage = "Folder added."
        errorMessage = nil
        return folder
    }

    @discardableResult
    func addFeed(urlString: String, title: String = "", folderTitle: String = "") async throws -> RSSFeedSubscription {
        let trimmedURLString = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmedURLString), Self.isSupportedFeedURL(url) else {
            throw RSSViewModelError.invalidFeedURL
        }

        guard library.feeds.contains(where: { $0.url.absoluteString.caseInsensitiveCompare(url.absoluteString) == .orderedSame }) == false else {
            throw RSSViewModelError.duplicateFeed(url)
        }

        let folderID = folderIDForNewFeed(folderTitle: folderTitle)
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let feed = RSSFeedSubscription(
            title: trimmedTitle.isEmpty ? Self.defaultFeedTitle(for: url) : trimmedTitle,
            url: url,
            folderID: folderID
        )
        library.feeds.append(feed)
        library = Self.normalized(library)
        selectedSidebarSelection = .feed(feed.id)
        selectedArticleID = nil
        await repository.save(library)
        statusMessage = "Feed added."
        errorMessage = nil
        return feed
    }

    func removeSelectedSidebarItem() async {
        guard let selectedSidebarSelection else {
            return
        }

        switch selectedSidebarSelection {
        case .all, .unread:
            return
        case let .feed(feedID):
            library.feeds.removeAll { $0.id == feedID }
        case let .folder(folderID):
            library.folders.removeAll { $0.id == folderID }
            for index in library.feeds.indices where library.feeds[index].folderID == folderID {
                library.feeds[index].folderID = RSSLibrarySnapshot.defaultFolderID
            }
        }

        library = Self.normalized(library)
        self.selectedSidebarSelection = .all
        selectFirstVisibleArticleIfNeeded(force: true)
        await repository.save(library)
        statusMessage = "RSS item removed."
        errorMessage = nil
    }

    func refreshAllFeeds() async {
        await refreshFeeds(library.feeds.map(\.id))
    }

    func refreshSelectedFeeds() async {
        await refreshFeeds(feedsForSelectedSidebar().map(\.id))
    }

    func markSelectedArticleRead() async {
        guard let selectedArticleItem else {
            return
        }

        markArticle(feedID: selectedArticleItem.feedID, articleID: selectedArticleItem.article.id, isRead: true)
        await repository.save(library)
        statusMessage = "Marked article read."
        errorMessage = nil
        selectFirstVisibleArticleIfNeeded()
    }

    func addSelectedArticleToTransfers() async {
        guard let selectedArticleItem else {
            return
        }

        let selectedArticle = selectedArticleItem.article
        guard selectedArticle.torrentSource != nil else {
            errorMessage = RSSViewModelError.missingArticleSource.localizedDescription
            statusMessage = nil
            return
        }

        guard let onAddArticleToTransfers else {
            errorMessage = RSSViewModelError.addUnavailable.localizedDescription
            statusMessage = nil
            return
        }

        do {
            try await onAddArticleToTransfers(selectedArticle)
            markArticle(feedID: selectedArticleItem.feedID, articleID: selectedArticle.id, isRead: true)
            await repository.save(library)
            statusMessage = "Added article to transfers."
            errorMessage = nil
        } catch {
            errorMessage = Self.userFacingError(error)
            statusMessage = nil
        }
    }

    func presentAutoDownloaderSheet() {
        errorMessage = nil
        autoDownloadRulesJSON = (try? RSSAutoDownloadRuleFile.exportRules(autoDownloadState.rules)) ?? ""
        if selectedAutoDownloadRuleID == nil {
            selectedAutoDownloadRuleID = autoDownloadState.rules.first?.id
        }
        isAutoDownloaderSheetPresented = true
    }

    func addAutoDownloadRule() {
        let rule = RSSAutoDownloadRule(
            name: defaultRuleName(),
            priority: autoDownloadState.rules.count,
            mustContain: "",
            affectedFeedURLs: feeds.map(\.url),
            addOptions: defaultAutoDownloadAddOptions
        )
        autoDownloadState.rules.append(rule)
        autoDownloadState.rules = autoDownloadState.rules.sortedByPriority()
        selectedAutoDownloadRuleID = rule.id
        autoDownloadRulesJSON = (try? RSSAutoDownloadRuleFile.exportRules(autoDownloadState.rules)) ?? autoDownloadRulesJSON
    }

    func removeSelectedAutoDownloadRule() {
        guard let selectedAutoDownloadRuleID else {
            return
        }

        autoDownloadState.rules.removeAll { $0.id == selectedAutoDownloadRuleID }
        self.selectedAutoDownloadRuleID = autoDownloadState.rules.first?.id
        autoDownloadRulesJSON = (try? RSSAutoDownloadRuleFile.exportRules(autoDownloadState.rules)) ?? autoDownloadRulesJSON
    }

    func saveAutoDownloadState() async {
        var state = autoDownloadState
        state.rules = state.rules.sortedByPriority()
        do {
            autoDownloadRulesJSON = try RSSAutoDownloadRuleFile.exportRules(state.rules)
            autoDownloadState = state
            await repository.saveAutoDownloadState(autoDownloadState)
            statusMessage = "RSS downloader rules saved."
            errorMessage = nil
        } catch {
            errorMessage = Self.userFacingError(error)
            statusMessage = nil
        }
    }

    func exportAutoDownloadRulesToText() {
        do {
            autoDownloadRulesJSON = try RSSAutoDownloadRuleFile.exportRules(autoDownloadState.rules)
            statusMessage = "RSS downloader rules exported."
            errorMessage = nil
        } catch {
            errorMessage = Self.userFacingError(error)
            statusMessage = nil
        }
    }

    func importAutoDownloadRulesFromText() async {
        do {
            autoDownloadState.rules = try RSSAutoDownloadRuleFile.importRules(from: autoDownloadRulesJSON)
            selectedAutoDownloadRuleID = autoDownloadState.rules.first?.id
            await repository.saveAutoDownloadState(autoDownloadState)
            statusMessage = "RSS downloader rules imported."
            errorMessage = nil
        } catch {
            errorMessage = Self.userFacingError(error)
            statusMessage = nil
        }
    }

    func runAutoDownloaderNow() async {
        await runAutoDownloader(triggeredAutomatically: false)
    }

    private func refreshFeeds(_ feedIDs: [RSSFeedSubscription.ID]) async {
        guard isRefreshing == false else {
            return
        }

        let uniqueFeedIDs = Array(Set(feedIDs))
        guard uniqueFeedIDs.isEmpty == false else {
            statusMessage = "No RSS feeds to refresh."
            errorMessage = nil
            return
        }

        isRefreshing = true
        defer {
            isRefreshing = false
        }
        statusMessage = "Refreshing RSS..."
        errorMessage = nil
        var refreshedCount = 0
        var firstError: Error?

        for feedID in uniqueFeedIDs {
            guard let index = library.feeds.firstIndex(where: { $0.id == feedID }) else {
                continue
            }

            do {
                let refreshedFeed = try await refreshService.refreshFeed(
                    from: library.feeds[index].url,
                    proxyConfiguration: proxyConfigurationProvider()
                )
                library.feeds[index] = RSSFeedRefreshService.merging(
                    refreshedFeed: refreshedFeed,
                    into: library.feeds[index]
                )
                refreshedCount += 1
            } catch {
                firstError = firstError ?? error
            }
        }

        library = Self.normalized(library)
        await repository.save(library)
        selectFirstVisibleArticleIfNeeded()

        if refreshedCount > 0, autoDownloadState.isProcessingEnabled {
            await runAutoDownloader(triggeredAutomatically: true)
        }

        if let firstError {
            errorMessage = Self.userFacingError(firstError)
            statusMessage = refreshedCount == 0 ? nil : "Refreshed \(refreshedCount) feeds with errors."
        } else if statusMessage?.hasPrefix("RSS downloader") != true {
            errorMessage = nil
            statusMessage = refreshedCount == 1 ? "Feed refreshed." : "Refreshed \(refreshedCount) feeds."
        }
    }

    private func runAutoDownloader(triggeredAutomatically: Bool) async {
        guard isAutoDownloading == false else {
            return
        }

        guard let onAutoDownloadArticleToTransfers else {
            if triggeredAutomatically == false {
                errorMessage = RSSViewModelError.addUnavailable.localizedDescription
                statusMessage = nil
            }
            return
        }

        isAutoDownloading = true
        defer {
            isAutoDownloading = false
        }

        let plan = autoDownloadService.processingPlan(
            library: library,
            state: autoDownloadState
        )

        guard plan.matches.isEmpty == false else {
            if triggeredAutomatically == false {
                statusMessage = "No RSS articles matched rules."
                errorMessage = nil
            }
            return
        }

        var addedCount = 0
        var duplicateCount = 0
        var failedCount = 0
        var firstError: Error?

        for match in plan.matches {
            do {
                try await onAutoDownloadArticleToTransfers(match.article, match.options)
                markArticle(feedID: match.feedID, articleID: match.articleID, isRead: true)
                addedCount += 1
            } catch {
                if Self.isDuplicateTorrentError(error) {
                    markArticle(feedID: match.feedID, articleID: match.articleID, isRead: true)
                    duplicateCount += 1
                } else {
                    firstError = firstError ?? error
                    failedCount += 1
                }
            }
        }

        autoDownloadState = plan.updatedState
        await repository.saveAutoDownloadState(autoDownloadState)
        if addedCount + duplicateCount > 0 {
            await repository.save(library)
        }
        selectFirstVisibleArticleIfNeeded()

        if let firstError, addedCount + duplicateCount == 0 {
            errorMessage = Self.userFacingError(firstError)
            statusMessage = nil
        } else if let firstError {
            errorMessage = Self.userFacingError(firstError)
            statusMessage = Self.autoDownloaderStatus(addedCount: addedCount, duplicateCount: duplicateCount, failedCount: failedCount)
        } else {
            errorMessage = nil
            statusMessage = Self.autoDownloaderStatus(addedCount: addedCount, duplicateCount: duplicateCount, failedCount: failedCount)
        }
    }

    private static func isDuplicateTorrentError(_ error: Error) -> Bool {
        guard let engineError = error as? TorrentEngineError,
              case .rejected(.duplicate) = engineError else {
            return false
        }

        return true
    }

    private static func autoDownloaderStatus(addedCount: Int, duplicateCount: Int, failedCount: Int) -> String {
        var parts: [String] = []
        if addedCount > 0 {
            parts.append(addedCount == 1 ? "added 1 article" : "added \(addedCount) articles")
        }
        if duplicateCount > 0 {
            parts.append(duplicateCount == 1 ? "skipped 1 duplicate" : "skipped \(duplicateCount) duplicates")
        }
        if failedCount > 0 {
            parts.append(failedCount == 1 ? "1 failure" : "\(failedCount) failures")
        }
        if parts.isEmpty {
            parts.append("added 0 articles")
        }

        return "RSS downloader \(parts.joined(separator: ", "))."
    }

    private func feedsForSelectedSidebar() -> [RSSFeedSubscription] {
        switch selectedSidebarSelection ?? .all {
        case .all:
            library.feeds
        case .unread:
            library.feeds.map { feed in
                var feed = feed
                feed.articles = feed.articles.filter { $0.isRead == false }
                return feed
            }
        case let .folder(folderID):
            library.feeds.filter { $0.folderID == folderID }
        case let .feed(feedID):
            library.feeds.filter { $0.id == feedID }
        }
    }

    private func folderIDForNewFeed(folderTitle: String) -> RSSFolder.ID {
        let trimmedFolderTitle = folderTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedFolderTitle.isEmpty == false else {
            return RSSLibrarySnapshot.defaultFolderID
        }

        if let existingFolder = library.folders.first(where: { $0.title.caseInsensitiveCompare(trimmedFolderTitle) == .orderedSame }) {
            return existingFolder.id
        }

        let folder = RSSFolder(title: trimmedFolderTitle)
        library.folders.append(folder)
        return folder.id
    }

    private func folderTitle(for id: RSSFolder.ID) -> String? {
        library.folders.first { $0.id == id }?.title
    }

    private func defaultRuleName() -> String {
        let existingNames = Set(autoDownloadState.rules.map(\.name))
        var index = autoDownloadState.rules.count + 1
        while existingNames.contains("Rule \(index)") {
            index += 1
        }
        return "Rule \(index)"
    }

    private func markArticle(feedID: RSSFeedSubscription.ID, articleID: RSSArticle.ID, isRead: Bool) {
        guard let feedIndex = library.feeds.firstIndex(where: { $0.id == feedID }),
              let articleIndex = library.feeds[feedIndex].articles.firstIndex(where: { $0.id == articleID }) else {
            return
        }

        library.feeds[feedIndex].articles[articleIndex].isRead = isRead
    }

    private func selectFirstVisibleArticleIfNeeded(force: Bool = false) {
        let visibleIDs = Set(visibleArticles.map(\.id))
        if force || selectedArticleID == nil || visibleIDs.contains(selectedArticleID ?? "") == false {
            selectedArticleID = visibleArticles.first?.id
        }
    }

    private static func normalized(_ snapshot: RSSLibrarySnapshot) -> RSSLibrarySnapshot {
        var snapshot = snapshot
        if snapshot.folders.contains(where: { $0.id == RSSLibrarySnapshot.defaultFolderID }) == false {
            snapshot.folders.insert(RSSFolder(id: RSSLibrarySnapshot.defaultFolderID, title: "Feeds"), at: 0)
        }

        let knownFolderIDs = Set(snapshot.folders.map(\.id))
        for index in snapshot.feeds.indices where knownFolderIDs.contains(snapshot.feeds[index].folderID ?? RSSLibrarySnapshot.defaultFolderID) == false {
            snapshot.feeds[index].folderID = RSSLibrarySnapshot.defaultFolderID
        }

        return snapshot
    }

    private static func isSupportedFeedURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else {
            return false
        }

        return ["http", "https", "file"].contains(scheme)
    }

    private static func defaultFeedTitle(for url: URL) -> String {
        if let host = url.host(), host.isEmpty == false {
            return host
        }

        let lastPathComponent = url.lastPathComponent
        return lastPathComponent.isEmpty ? url.absoluteString : lastPathComponent
    }

    private static func userFacingError(_ error: any Error) -> String {
        if let localizedError = error as? any LocalizedError, let description = localizedError.errorDescription {
            return description
        }

        return String(describing: error)
    }
}
