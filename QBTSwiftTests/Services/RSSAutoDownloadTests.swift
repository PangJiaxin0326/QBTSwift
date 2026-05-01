import Foundation
import Testing
@testable import QBTSwift

struct RSSAutoDownloadRuleTests {
    @Test func wildcardRegexFeedScopeAndIgnoreDaysFollowQBittorrentSemantics() {
        let feedURL = URL(string: "https://example.invalid/show.xml")!
        let article = RSSArticle(
            guid: "show-3",
            title: "Show 1080p S01E03",
            link: URL(string: "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
            publishedAt: Date(timeIntervalSince1970: 172_800)
        )
        let options = RSSAutoDownloadAddOptions(savePath: "/Downloads/RSS", startImmediately: false, category: "TV", tags: ["rss"])
        let wildcardRule = RSSAutoDownloadRule(
            name: "Wildcard",
            mustContain: "Show 1080p|Other",
            mustNotContain: "CAM|TS",
            episodeFilter: "1x2;3-4;30-;",
            affectedFeedURLs: [feedURL],
            ignoreDays: 2,
            lastMatch: Date(timeIntervalSince1970: 0),
            addOptions: options
        )
        let regexRule = RSSAutoDownloadRule(
            name: "Regex",
            useRegex: true,
            mustContain: #"Show\s+1080p"#,
            mustNotContain: "CAM",
            affectedFeedURLs: [feedURL],
            addOptions: options
        )

        #expect(wildcardRule.matches(article, feedURL: feedURL))
        #expect(wildcardRule.matches(article, feedURL: URL(string: "https://example.invalid/other.xml")!) == false)
        #expect(regexRule.matches(article, feedURL: nil) == false)
        #expect(regexRule.matches(article, feedURL: feedURL))
        #expect(wildcardRule.matches(RSSArticle(guid: "cam", title: "Show CAM S01E03", link: article.link, publishedAt: article.publishedAt), feedURL: feedURL) == false)
    }

    @Test func episodeFilterSupportsSingleClosedAndOpenRanges() {
        let feedURL = URL(string: "https://example.invalid/show.xml")!
        let options = RSSAutoDownloadAddOptions(savePath: "/Downloads")
        let single = RSSAutoDownloadRule(name: "Single", episodeFilter: "1x3;", affectedFeedURLs: [feedURL], addOptions: options)
        let closed = RSSAutoDownloadRule(name: "Closed", episodeFilter: "1x2-4;", affectedFeedURLs: [feedURL], addOptions: options)
        let open = RSSAutoDownloadRule(name: "Open", episodeFilter: "1x30-;", affectedFeedURLs: [feedURL], addOptions: options)

        #expect(single.matches(article(title: "Show S01E03"), feedURL: feedURL))
        #expect(closed.matches(article(title: "Show 1x04"), feedURL: feedURL))
        #expect(open.matches(article(title: "Show S02E01"), feedURL: feedURL))
        #expect(open.matches(article(title: "Show S01E29"), feedURL: feedURL) == false)
    }

    @Test func emptyMustContainClauseMatchesAndEmptyMustNotContainClauseRejects() {
        let feedURL = URL(string: "https://example.invalid/linux.xml")!
        let options = RSSAutoDownloadAddOptions(savePath: "/Downloads")
        let permissive = RSSAutoDownloadRule(name: "Permissive", mustContain: "Ubuntu|", affectedFeedURLs: [feedURL], addOptions: options)
        let rejecting = RSSAutoDownloadRule(name: "Rejecting", mustNotContain: "|", affectedFeedURLs: [feedURL], addOptions: options)

        #expect(permissive.matches(article(title: "Fedora"), feedURL: feedURL))
        #expect(rejecting.matches(article(title: "Fedora"), feedURL: feedURL) == false)
    }

    @Test func smartEpisodeFilterTracksRepackAndProperHistory() {
        let feedURL = URL(string: "https://example.invalid/show.xml")!
        let options = RSSAutoDownloadAddOptions(savePath: "/Downloads")
        let normalArticle = article(title: "Show S01E03 1080p")
        let repackArticle = article(title: "Show S01E03 REPACK 1080p")
        var rule = RSSAutoDownloadRule(
            name: "Smart",
            affectedFeedURLs: [feedURL],
            useSmartEpisodeFilter: true,
            previouslyMatchedEpisodes: ["01x03"],
            allowRepackOrProper: true,
            addOptions: options
        )
        let noRepackRule = RSSAutoDownloadRule(
            name: "No Repack",
            affectedFeedURLs: [feedURL],
            useSmartEpisodeFilter: true,
            previouslyMatchedEpisodes: ["01x03"],
            allowRepackOrProper: false,
            addOptions: options
        )

        #expect(rule.matches(normalArticle, feedURL: feedURL) == false)
        #expect(noRepackRule.matches(repackArticle, feedURL: feedURL) == false)
        let accepted = rule.accepts(repackArticle, feedURL: feedURL, now: Date(timeIntervalSince1970: 10))
        #expect(accepted)
        #expect(rule.previouslyMatchedEpisodes.contains("01x03-REPACK"))
        #expect(rule.matches(repackArticle, feedURL: feedURL) == false)
    }

    @Test func ruleImportExportSupportsSwiftAndQBittorrentStyleJSON() throws {
        let rule = RSSAutoDownloadRule(
            name: "TV",
            isEnabled: true,
            priority: 3,
            useRegex: false,
            mustContain: "Show",
            mustNotContain: "CAM",
            episodeFilter: "1x1-;",
            affectedFeedURLs: [URL(string: "https://example.invalid/feed.xml")!],
            ignoreDays: 7,
            lastMatch: Date(timeIntervalSince1970: 1_000),
            useSmartEpisodeFilter: true,
            previouslyMatchedEpisodes: ["01x01"],
            allowRepackOrProper: true,
            addOptions: RSSAutoDownloadAddOptions(savePath: "/Downloads/RSS", startImmediately: false, category: "TV", tags: ["rss"])
        )

        let exported = try RSSAutoDownloadRuleFile.exportRules([rule])
        let imported = try #require(try RSSAutoDownloadRuleFile.importRules(from: exported).first)

        #expect(imported.name == "TV")
        #expect(imported.priority == 3)
        #expect(imported.addOptions.tags == ["rss"])

        let qbittorrentJSON = """
        {
          "Legacy TV": {
            "enabled": true,
            "priority": 1,
            "mustContain": "Legacy",
            "affectedFeeds": "https://example.invalid/legacy.xml",
            "lastMatch": "Mon, 01 Jan 2024 00:00:00 +0000",
            "ignoreDays": 5,
            "previouslyMatchedEpisodes": "01x02",
            "savePath": "/Downloads/Legacy",
            "assignedCategory": "Legacy",
            "addPaused": true
          }
        }
        """
        let qbtRule = try #require(try RSSAutoDownloadRuleFile.importRules(from: qbittorrentJSON).first)

        #expect(qbtRule.name == "Legacy TV")
        #expect(qbtRule.affectedFeedURLs == [URL(string: "https://example.invalid/legacy.xml")!])
        #expect(qbtRule.previouslyMatchedEpisodes == ["01x02"])
        #expect(qbtRule.lastMatch != nil)
        #expect(qbtRule.addOptions.savePath == "/Downloads/Legacy")
        #expect(qbtRule.addOptions.category == "Legacy")
        #expect(qbtRule.addOptions.startImmediately == false)

        let qbittorrentTorrentParamsJSON = """
        {
          "Modern TV": {
            "enabled": true,
            "priority": 1,
            "mustContain": "Modern",
            "affectedFeeds": ["https://example.invalid/modern.xml"],
            "torrentParams": {
              "save_path": "/Downloads/Modern",
              "category": "Imported",
              "tags": ["rss", "tv"],
              "stopped": true
            }
          }
        }
        """
        let modernRule = try #require(try RSSAutoDownloadRuleFile.importRules(from: qbittorrentTorrentParamsJSON).first)

        #expect(modernRule.addOptions.savePath == "/Downloads/Modern")
        #expect(modernRule.addOptions.category == "Imported")
        #expect(modernRule.addOptions.tags == ["rss", "tv"])
        #expect(modernRule.addOptions.startImmediately == false)
    }

    @Test func emptyFeedScopeMatchesNoFeedsAndDuplicateRuleNamesFailExport() throws {
        let options = RSSAutoDownloadAddOptions(savePath: "/Downloads")
        let unscopedRule = RSSAutoDownloadRule(name: "Unscoped", mustContain: "Ubuntu", addOptions: options)
        let duplicateA = RSSAutoDownloadRule(name: "TV", addOptions: options)
        let duplicateB = RSSAutoDownloadRule(name: "TV", priority: 1, addOptions: options)

        #expect(unscopedRule.matches(article(title: "Ubuntu Desktop"), feedURL: URL(string: "https://example.invalid/feed.xml")!) == false)
        #expect(throws: RSSAutoDownloadRuleFileError.duplicateRuleName("TV")) {
            try RSSAutoDownloadRuleFile.exportRules([duplicateA, duplicateB])
        }
    }

    private func article(title: String) -> RSSArticle {
        RSSArticle(
            guid: title,
            title: title,
            link: URL(string: "magnet:?xt=urn:btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"),
            publishedAt: Date(timeIntervalSince1970: 100)
        )
    }
}

@MainActor
struct RSSAutoDownloadRepositoryAndServiceTests {
    @Test func repositoryPersistsAutoDownloadState() async throws {
        let suiteName = "QBTSwiftRSSAutoDownload-\(UUID().uuidString)"
        let userDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer {
            userDefaults.removePersistentDomain(forName: suiteName)
        }
        let state = RSSAutoDownloadState(
            isProcessingEnabled: true,
            rules: [
                RSSAutoDownloadRule(
                    name: "Persisted",
                    priority: 4,
                    addOptions: RSSAutoDownloadAddOptions(savePath: "/Downloads/Persisted")
                )
            ]
        )

        let firstRepository = RSSRepository(userDefaults: userDefaults)
        await firstRepository.saveAutoDownloadState(state)

        let secondRepository = RSSRepository(userDefaults: userDefaults)
        let reloaded = await secondRepository.loadAutoDownloadState()

        #expect(reloaded == state)
        #expect(await secondRepository.resetAutoDownloadState() == .defaults)
    }

    @Test func serviceUsesPriorityFirstMatchAndMapsAddOptions() {
        let feedURL = URL(string: "https://example.invalid/feed.xml")!
        let article = RSSArticle(
            guid: "ubuntu",
            title: "Ubuntu Desktop",
            link: URL(string: "magnet:?xt=urn:btih:cccccccccccccccccccccccccccccccccccccccc"),
            publishedAt: Date(timeIntervalSince1970: 1_000)
        )
        let library = RSSLibrarySnapshot(
            folders: RSSLibrarySnapshot.empty.folders,
            feeds: [
                RSSFeedSubscription(
                    title: "Linux",
                    url: feedURL,
                    folderID: RSSLibrarySnapshot.defaultFolderID,
                    articles: [article]
                )
            ]
        )
        let state = RSSAutoDownloadState(
            isProcessingEnabled: true,
            rules: [
                RSSAutoDownloadRule(
                    name: "Later",
                    priority: 10,
                    mustContain: "Ubuntu",
                    addOptions: RSSAutoDownloadAddOptions(savePath: "/Downloads/Later", category: "Later")
                ),
                RSSAutoDownloadRule(
                    name: "First",
                    priority: 0,
                    mustContain: "Ubuntu",
                    affectedFeedURLs: [feedURL],
                    addOptions: RSSAutoDownloadAddOptions(savePath: "/Downloads/First", startImmediately: false, category: "Linux", tags: ["rss"])
                )
            ]
        )

        let plan = RSSAutoDownloadService().processingPlan(
            library: library,
            state: state,
            now: Date(timeIntervalSince1970: 2_000)
        )
        let match = plan.matches.first

        #expect(plan.matches.count == 1)
        #expect(match?.ruleName == "First")
        #expect(match?.request.saveDirectory.path == "/Downloads/First")
        #expect(match?.request.category == "Linux")
        #expect(match?.request.tags == ["rss"])
        #expect(match?.request.startImmediately == false)
    }
}

@MainActor
struct RSSAutoDownloadViewModelTests {
    @Test func runAutoDownloaderMarksSuccessfulArticlesReadAndPersistsRules() async {
        let feedURL = URL(string: "https://example.invalid/feed.xml")!
        let article = RSSArticle(
            guid: "article",
            title: "Show S01E03",
            link: URL(string: "magnet:?xt=urn:btih:dddddddddddddddddddddddddddddddddddddddd"),
            publishedAt: Date(timeIntervalSince1970: 1_000)
        )
        let feed = RSSFeedSubscription(
            title: "Feed",
            url: feedURL,
            folderID: RSSLibrarySnapshot.defaultFolderID,
            articles: [article]
        )
        let rule = RSSAutoDownloadRule(
            name: "Show",
            mustContain: "Show",
            affectedFeedURLs: [feedURL],
            addOptions: RSSAutoDownloadAddOptions(savePath: "/Downloads/Shows", startImmediately: false, category: "TV", tags: ["rss"])
        )
        let repository = RSSRepository()
        let recorder = RSSAutoDownloadRecorder()
        let viewModel = RSSViewModel(
            repository: repository,
            initialLibrary: RSSLibrarySnapshot(folders: RSSLibrarySnapshot.empty.folders, feeds: [feed]),
            initialAutoDownloadState: RSSAutoDownloadState(isProcessingEnabled: true, rules: [rule]),
            onAddArticleToTransfers: { _ in
                Issue.record("Manual add closure should not be used by auto downloader")
            },
            onAutoDownloadArticleToTransfers: { article, options in
                await recorder.record(article: article, options: options)
            }
        )

        await viewModel.runAutoDownloaderNow()
        let persistedLibrary = await repository.load()
        let persistedAutoDownloadState = await repository.loadAutoDownloadState()

        #expect(await recorder.records.map(\.article.title) == ["Show S01E03"])
        #expect(await recorder.records.first?.options.category == "TV")
        #expect(viewModel.library.feeds.first?.articles.first?.isRead == true)
        #expect(persistedLibrary.feeds.first?.articles.first?.isRead == true)
        #expect(persistedAutoDownloadState.rules.first?.lastMatch != nil)
        #expect(viewModel.statusMessage == "RSS downloader added 1 article.")
    }

    @Test func runAutoDownloaderMarksDuplicateArticlesReadWithoutFailure() async {
        let feedURL = URL(string: "https://example.invalid/feed.xml")!
        let article = RSSArticle(
            guid: "duplicate",
            title: "Show S01E04",
            link: URL(string: "magnet:?xt=urn:btih:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"),
            publishedAt: Date(timeIntervalSince1970: 1_000)
        )
        let feed = RSSFeedSubscription(
            title: "Feed",
            url: feedURL,
            folderID: RSSLibrarySnapshot.defaultFolderID,
            articles: [article]
        )
        let rule = RSSAutoDownloadRule(
            name: "Show",
            mustContain: "Show",
            affectedFeedURLs: [feedURL],
            addOptions: RSSAutoDownloadAddOptions(savePath: "/Downloads/Shows")
        )
        let repository = RSSRepository()
        let viewModel = RSSViewModel(
            repository: repository,
            initialLibrary: RSSLibrarySnapshot(folders: RSSLibrarySnapshot.empty.folders, feeds: [feed]),
            initialAutoDownloadState: RSSAutoDownloadState(isProcessingEnabled: true, rules: [rule]),
            onAutoDownloadArticleToTransfers: { _, _ in
                throw TorrentEngineError.rejected(.duplicate(TorrentID(rawValue: "duplicate")))
            }
        )

        await viewModel.runAutoDownloaderNow()
        let persistedLibrary = await repository.load()

        #expect(viewModel.library.feeds.first?.articles.first?.isRead == true)
        #expect(persistedLibrary.feeds.first?.articles.first?.isRead == true)
        #expect(viewModel.statusMessage == "RSS downloader skipped 1 duplicate.")
        #expect(viewModel.errorMessage == nil)
    }
}

private actor RSSAutoDownloadRecorder {
    private(set) var records: [(article: RSSArticle, options: RSSAutoDownloadAddOptions)] = []

    func record(article: RSSArticle, options: RSSAutoDownloadAddOptions) {
        records.append((article, options))
    }
}
