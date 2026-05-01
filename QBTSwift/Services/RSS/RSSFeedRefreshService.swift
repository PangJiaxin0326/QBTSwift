import Foundation

protocol RSSFeedParsing {
    func parse(_ data: Data) throws -> RSSFeed
}

struct DefaultRSSFeedParser: RSSFeedParsing, Sendable {
    func parse(_ data: Data) throws -> RSSFeed {
        try RSSFeedParser().parse(data)
    }
}

enum RSSFeedRefreshError: Error, Equatable, Sendable {
    case missingFeedData
}

protocol RSSFeedRefreshing: Sendable {
    func refreshFeed(
        from url: URL,
        proxyConfiguration: NetworkProxyConfiguration?
    ) async throws -> RSSFeed
}

struct RSSFeedRefreshService: Sendable {
    static let defaultByteLimit = 5 * 1024 * 1024
    static let defaultMaximumArticlesPerFeed = 50

    private let downloader: any NetworkDownloading
    private let parser: any RSSFeedParsing & Sendable
    private let byteLimit: Int
    private let timeout: TimeInterval

    init(
        downloader: any NetworkDownloading = NetworkDownloadService(),
        parser: any RSSFeedParsing & Sendable = DefaultRSSFeedParser(),
        byteLimit: Int = Self.defaultByteLimit,
        timeout: TimeInterval = 30
    ) {
        self.downloader = downloader
        self.parser = parser
        self.byteLimit = byteLimit
        self.timeout = timeout
    }

    func refreshFeed(
        from url: URL,
        proxyConfiguration: NetworkProxyConfiguration? = nil
    ) async throws -> RSSFeed {
        try Task.checkCancellation()

        let result = try await downloader.download(
            NetworkDownloadRequest(
                url: url,
                byteLimit: byteLimit,
                allowsMagnetRedirects: false,
                userAgent: "QBTSwift RSS",
                headers: ["Accept": "application/rss+xml, application/xml, text/xml, */*"],
                timeout: timeout,
                proxyConfiguration: proxyConfiguration
            )
        )

        try Task.checkCancellation()

        guard let data = result.data else {
            throw RSSFeedRefreshError.missingFeedData
        }

        return try parser.parse(data)
    }

    static func merging(
        refreshedFeed: RSSFeed,
        into subscription: RSSFeedSubscription,
        refreshedAt: Date = Date(),
        maximumArticlesPerFeed: Int = Self.defaultMaximumArticlesPerFeed
    ) -> RSSFeedSubscription {
        var articlesByID = subscription.articles.reduce(into: [String: RSSArticle]()) { result, article in
            result[article.id] = article
        }

        for article in refreshedFeed.articles {
            var mergedArticle = article
            if let existingArticle = articlesByID[article.id] {
                mergedArticle.isRead = existingArticle.isRead
            }
            articlesByID[article.id] = mergedArticle
        }

        let sortedArticles = articlesByID.values.sorted { lhs, rhs in
            switch (lhs.publishedAt, rhs.publishedAt) {
            case let (lhsDate?, rhsDate?):
                lhsDate > rhsDate
            case (.some, nil):
                true
            case (nil, .some):
                false
            case (nil, nil):
                lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
            }
        }
        let retainedArticles = maximumArticlesPerFeed > 0
            ? Array(sortedArticles.prefix(maximumArticlesPerFeed))
            : sortedArticles

        return RSSFeedSubscription(
            id: subscription.id,
            title: refreshedFeed.title,
            url: subscription.url,
            folderID: subscription.folderID,
            articles: retainedArticles,
            lastRefreshedAt: refreshedAt
        )
    }
}

extension RSSFeedRefreshService: RSSFeedRefreshing {}
