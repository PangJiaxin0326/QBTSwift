import Foundation
import Testing
@testable import QBTSwift

@MainActor
struct RSSServiceTests {
    @Test func repositoryPersistsLibrarySnapshotThroughUserDefaultsSuite() async throws {
        let suiteName = "QBTSwiftRSSTests-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }

        let folderID = UUID()
        let refreshedAt = Date(timeIntervalSince1970: 1_234_567)
        let snapshot = RSSLibrarySnapshot(
            folders: [RSSFolder(id: folderID, title: "Linux")],
            feeds: [
                RSSFeedSubscription(
                    id: UUID(),
                    title: "Distro Releases",
                    url: URL(string: "https://example.invalid/rss")!,
                    folderID: folderID,
                    articles: [
                        RSSArticle(
                            title: "Release 1",
                            link: URL(string: "magnet:?xt=urn:btih:1111111111111111111111111111111111111111"),
                            publishedAt: Date(timeIntervalSince1970: 1_200_000),
                            isRead: true,
                            summary: "Initial release"
                        )
                    ],
                    lastRefreshedAt: refreshedAt
                )
            ]
        )

        let firstRepository = RSSRepository(userDefaults: userDefaults)
        await firstRepository.save(snapshot)

        let secondRepository = RSSRepository(userDefaults: userDefaults)
        let reloaded = await secondRepository.load()

        #expect(reloaded == snapshot)

        let resetSnapshot = await secondRepository.reset()
        #expect(resetSnapshot == .empty)
        #expect(await secondRepository.load() == .empty)
    }

    @Test func refreshServiceParsesNetworkResponseAndPropagatesRequestOptions() async throws {
        let feedURL = URL(string: "https://example.invalid/feed.xml")!
        let payload = Data(
            """
            <?xml version="1.0" encoding="UTF-8"?>
            <rss version="2.0">
                <channel>
                    <title>Linux ISOs</title>
                    <item>
                        <title>Ubuntu 26.04</title>
                        <link>magnet:?xt=urn:btih:2222222222222222222222222222222222222222</link>
                        <pubDate>Thu, 30 Apr 2026 10:00:00 +0000</pubDate>
                    </item>
                </channel>
            </rss>
            """.utf8
        )
        let downloader = FakeRSSDownloader(
            result: NetworkDownloadResult(
                data: payload,
                fileURL: nil,
                finalURL: feedURL,
                magnetURI: nil
            )
        )
        let service = RSSFeedRefreshService(downloader: downloader)
        let proxy = NetworkProxyConfiguration.http(host: "127.0.0.1", port: 8080)

        let feed = try await service.refreshFeed(from: feedURL, proxyConfiguration: proxy)
        let request = try #require(await downloader.requests().first)
        let article = try #require(feed.articles.first)

        #expect(feed.title == "Linux ISOs")
        #expect(article.title == "Ubuntu 26.04")
        #expect(article.link?.absoluteString == "magnet:?xt=urn:btih:2222222222222222222222222222222222222222")
        #expect(article.isRead == false)
        #expect(request.url == feedURL)
        #expect(request.byteLimit == RSSFeedRefreshService.defaultByteLimit)
        #expect(request.allowsMagnetRedirects == false)
        #expect(request.proxyConfiguration == proxy)
    }

    @Test func mergePreservesReadStateAndUpdatesUnreadCounts() throws {
        let existingReadLink = URL(string: "magnet:?xt=urn:btih:3333333333333333333333333333333333333333")!
        let existingUnreadLink = URL(string: "magnet:?xt=urn:btih:4444444444444444444444444444444444444444")!
        let oldOnlyLink = URL(string: "magnet:?xt=urn:btih:6666666666666666666666666666666666666666")!
        let newLink = URL(string: "magnet:?xt=urn:btih:5555555555555555555555555555555555555555")!
        let refreshedAt = Date(timeIntervalSince1970: 1_300_000)
        let subscription = RSSFeedSubscription(
            id: UUID(),
            title: "Old Title",
            url: URL(string: "https://example.invalid/feed.xml")!,
            folderID: RSSLibrarySnapshot.defaultFolderID,
            articles: [
                RSSArticle(title: "Already Read", link: existingReadLink, publishedAt: nil, isRead: true),
                RSSArticle(title: "Still Unread", link: existingUnreadLink, publishedAt: nil, isRead: false),
                RSSArticle(title: "Old Only", link: oldOnlyLink, publishedAt: Date(timeIntervalSince1970: 1_000_000), isRead: true)
            ],
            lastRefreshedAt: Date(timeIntervalSince1970: 1_200_000)
        )
        let refreshedFeed = RSSFeed(
            title: "New Title",
            articles: [
                RSSArticle(title: "Already Read Updated", link: existingReadLink, publishedAt: nil),
                RSSArticle(title: "Still Unread Updated", link: existingUnreadLink, publishedAt: nil),
                RSSArticle(title: "Brand New", link: newLink, publishedAt: nil)
            ]
        )

        let merged = RSSFeedRefreshService.merging(
            refreshedFeed: refreshedFeed,
            into: subscription,
            refreshedAt: refreshedAt
        )
        let mergedReadArticle = try #require(merged.articles.first { $0.link == existingReadLink })
        let mergedUnreadArticle = try #require(merged.articles.first { $0.link == existingUnreadLink })
        let mergedOldOnlyArticle = try #require(merged.articles.first { $0.link == oldOnlyLink })
        let mergedNewArticle = try #require(merged.articles.first { $0.link == newLink })

        #expect(merged.id == subscription.id)
        #expect(merged.folderID == subscription.folderID)
        #expect(merged.url == subscription.url)
        #expect(merged.title == "New Title")
        #expect(merged.lastRefreshedAt == refreshedAt)
        #expect(mergedReadArticle.isRead)
        #expect(mergedUnreadArticle.isRead == false)
        #expect(mergedOldOnlyArticle.isRead)
        #expect(mergedNewArticle.isRead == false)
        #expect(merged.unreadCount == 2)
    }

    @Test func mergeAppliesRetentionLimitAfterKeepingOldAndNewArticles() throws {
        let subscription = RSSFeedSubscription(
            title: "Old",
            url: URL(string: "https://example.invalid/feed.xml")!,
            articles: [
                RSSArticle(guid: "old", title: "Old", link: nil, publishedAt: Date(timeIntervalSince1970: 1))
            ]
        )
        let refreshedFeed = RSSFeed(
            title: "New",
            articles: [
                RSSArticle(guid: "newer", title: "Newer", link: nil, publishedAt: Date(timeIntervalSince1970: 3)),
                RSSArticle(guid: "new", title: "New", link: nil, publishedAt: Date(timeIntervalSince1970: 2))
            ]
        )

        let merged = RSSFeedRefreshService.merging(
            refreshedFeed: refreshedFeed,
            into: subscription,
            maximumArticlesPerFeed: 2
        )

        #expect(merged.articles.map(\.id) == ["newer", "new"])
    }
}

private actor FakeRSSDownloader: NetworkDownloading {
    private let result: NetworkDownloadResult
    private var recordedRequests: [NetworkDownloadRequest] = []

    init(result: NetworkDownloadResult) {
        self.result = result
    }

    func download(_ request: NetworkDownloadRequest) async throws -> NetworkDownloadResult {
        recordedRequests.append(request)
        return result
    }

    func requests() -> [NetworkDownloadRequest] {
        recordedRequests
    }
}
