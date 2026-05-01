import Foundation
import Testing
@testable import QBTSwift

@MainActor
struct RSSViewModelTests {
    @Test func addFolderAndFeedPersistThroughRepository() async throws {
        let repository = RSSRepository()
        let viewModel = RSSViewModel(repository: repository)

        let folder = try await viewModel.addFolder(title: "Linux")
        let feed = try await viewModel.addFeed(
            urlString: "https://example.invalid/feed.xml",
            title: "Distro Releases",
            folderTitle: "Linux"
        )
        let persisted = await repository.load()

        #expect(persisted.folders.contains(folder))
        #expect(persisted.feeds.contains(feed))
        #expect(viewModel.selectedSidebarSelection == .feed(feed.id))
    }

    @Test func refreshPreservesReadStateAndUpdatesUnreadCounts() async {
        let url = URL(string: "https://example.invalid/feed.xml")!
        let readArticle = RSSArticle(
            guid: "read",
            title: "Already Read",
            link: URL(string: "magnet:?xt=urn:btih:1111111111111111111111111111111111111111"),
            publishedAt: nil,
            isRead: true
        )
        let existingFeed = RSSFeedSubscription(
            title: "Old",
            url: url,
            folderID: RSSLibrarySnapshot.defaultFolderID,
            articles: [readArticle]
        )
        let repository = RSSRepository(defaultSnapshotProvider: {
            RSSLibrarySnapshot(folders: RSSLibrarySnapshot.empty.folders, feeds: [existingFeed])
        })
        let refreshedFeed = RSSFeed(
            title: "New",
            articles: [
                RSSArticle(
                    guid: "read",
                    title: "Already Read Updated",
                    link: readArticle.link,
                    publishedAt: nil
                ),
                RSSArticle(
                    guid: "new",
                    title: "Brand New",
                    link: URL(string: "magnet:?xt=urn:btih:2222222222222222222222222222222222222222"),
                    publishedAt: nil
                )
            ]
        )
        let viewModel = RSSViewModel(
            repository: repository,
            refreshService: StaticRSSFeedRefresher(feedsByURL: [url: refreshedFeed])
        )

        await viewModel.load()
        await viewModel.refreshAllFeeds()

        let feed = viewModel.library.feeds.first
        #expect(feed?.title == "New")
        #expect(feed?.articles.first { $0.id == "read" }?.isRead == true)
        #expect(feed?.articles.first { $0.id == "new" }?.isRead == false)
        #expect(viewModel.totalUnreadCount == 1)
        #expect(viewModel.errorMessage == nil)
    }

    @Test func addSelectedArticleCallsImporterAndMarksRead() async {
        let article = RSSArticle(
            guid: "magnet",
            title: "Magnet Article",
            link: URL(string: "magnet:?xt=urn:btih:3333333333333333333333333333333333333333"),
            publishedAt: nil
        )
        let feed = RSSFeedSubscription(
            title: "Feed",
            url: URL(string: "https://example.invalid/feed.xml")!,
            folderID: RSSLibrarySnapshot.defaultFolderID,
            articles: [article]
        )
        let recorder = RSSArticleAddRecorder()
        let viewModel = RSSViewModel(
            initialLibrary: RSSLibrarySnapshot(folders: RSSLibrarySnapshot.empty.folders, feeds: [feed])
        ) { article in
            await recorder.record(article)
        }

        viewModel.selectedSidebarSelection = .feed(feed.id)
        viewModel.selectedArticleID = RSSArticleListItem(feedID: feed.id, feedTitle: feed.title, article: article).id
        await viewModel.addSelectedArticleToTransfers()

        #expect(await recorder.articles.map(\.id) == [article.id])
        #expect(viewModel.library.feeds.first?.articles.first?.isRead == true)
        #expect(viewModel.statusMessage == "Added article to transfers.")
        #expect(viewModel.errorMessage == nil)
    }

    @Test func duplicateArticleIDsStayScopedToTheirFeed() async {
        let sharedGUID = "shared-guid"
        let firstArticle = RSSArticle(
            guid: sharedGUID,
            title: "First Feed Article",
            link: URL(string: "magnet:?xt=urn:btih:4444444444444444444444444444444444444444"),
            publishedAt: nil
        )
        let secondArticle = RSSArticle(
            guid: sharedGUID,
            title: "Second Feed Article",
            link: URL(string: "magnet:?xt=urn:btih:5555555555555555555555555555555555555555"),
            publishedAt: nil
        )
        let firstFeed = RSSFeedSubscription(
            title: "First",
            url: URL(string: "https://example.invalid/first.xml")!,
            folderID: RSSLibrarySnapshot.defaultFolderID,
            articles: [firstArticle]
        )
        let secondFeed = RSSFeedSubscription(
            title: "Second",
            url: URL(string: "https://example.invalid/second.xml")!,
            folderID: RSSLibrarySnapshot.defaultFolderID,
            articles: [secondArticle]
        )
        let recorder = RSSArticleAddRecorder()
        let viewModel = RSSViewModel(
            initialLibrary: RSSLibrarySnapshot(folders: RSSLibrarySnapshot.empty.folders, feeds: [firstFeed, secondFeed])
        ) { article in
            await recorder.record(article)
        }

        viewModel.selectedSidebarSelection = .feed(secondFeed.id)
        viewModel.selectedArticleID = RSSArticleListItem(feedID: secondFeed.id, feedTitle: secondFeed.title, article: secondArticle).id
        await viewModel.addSelectedArticleToTransfers()

        #expect(await recorder.articles.map(\.title) == ["Second Feed Article"])
        #expect(viewModel.library.feeds.first { $0.id == firstFeed.id }?.articles.first?.isRead == false)
        #expect(viewModel.library.feeds.first { $0.id == secondFeed.id }?.articles.first?.isRead == true)
    }

    @Test func refreshAllFeedsIgnoresReentrantRefreshWhileRequestIsInFlight() async {
        let url = URL(string: "https://example.invalid/feed.xml")!
        let feed = RSSFeedSubscription(
            title: "Feed",
            url: url,
            folderID: RSSLibrarySnapshot.defaultFolderID
        )
        let repository = RSSRepository(defaultSnapshotProvider: {
            RSSLibrarySnapshot(folders: RSSLibrarySnapshot.empty.folders, feeds: [feed])
        })
        let refresher = BlockingRSSFeedRefresher(
            feed: RSSFeed(
                title: "Feed",
                articles: [
                    RSSArticle(
                        guid: "new",
                        title: "New Article",
                        link: URL(string: "magnet:?xt=urn:btih:6666666666666666666666666666666666666666"),
                        publishedAt: nil
                    )
                ]
            )
        )
        let viewModel = RSSViewModel(repository: repository, refreshService: refresher)

        await viewModel.load()
        let firstRefresh = Task {
            await viewModel.refreshAllFeeds()
        }
        await refresher.waitUntilStarted()
        await viewModel.refreshAllFeeds()

        #expect(await refresher.requestCount() == 1)

        await refresher.finish()
        await firstRefresh.value

        #expect(viewModel.isRefreshing == false)
        #expect(viewModel.library.feeds.first?.articles.count == 1)
    }
}

private struct StaticRSSFeedRefresher: RSSFeedRefreshing {
    var feedsByURL: [URL: RSSFeed]

    func refreshFeed(from url: URL, proxyConfiguration: NetworkProxyConfiguration?) async throws -> RSSFeed {
        try #require(feedsByURL[url])
    }
}

private actor RSSArticleAddRecorder {
    private(set) var articles: [RSSArticle] = []

    func record(_ article: RSSArticle) {
        articles.append(article)
    }
}

private actor BlockingRSSFeedRefresher: RSSFeedRefreshing {
    private let feed: RSSFeed
    private var continuation: CheckedContinuation<RSSFeed, any Error>?
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var requests = 0

    init(feed: RSSFeed) {
        self.feed = feed
    }

    func refreshFeed(from url: URL, proxyConfiguration: NetworkProxyConfiguration?) async throws -> RSSFeed {
        requests += 1
        startedContinuation?.resume()
        startedContinuation = nil
        return try await withCheckedThrowingContinuation { continuation in
            self.continuation = continuation
        }
    }

    func waitUntilStarted() async {
        guard requests == 0 else {
            return
        }

        await withCheckedContinuation { continuation in
            startedContinuation = continuation
        }
    }

    func finish() {
        continuation?.resume(returning: feed)
        continuation = nil
    }

    func requestCount() -> Int {
        requests
    }
}
