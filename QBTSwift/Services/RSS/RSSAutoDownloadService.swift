import Foundation

struct RSSAutoDownloadMatch: Equatable, Sendable {
    var feedID: RSSFeedSubscription.ID
    var articleID: RSSArticle.ID
    var article: RSSArticle
    var ruleID: RSSAutoDownloadRule.ID
    var ruleName: String
    var options: RSSAutoDownloadAddOptions
    var request: RSSAutoDownloadAddRequest
}

struct RSSAutoDownloadProcessingPlan: Equatable, Sendable {
    var matches: [RSSAutoDownloadMatch]
    var updatedState: RSSAutoDownloadState
}

struct RSSAutoDownloadService: Sendable {
    func processingPlan(
        library: RSSLibrarySnapshot,
        state: RSSAutoDownloadState,
        now: Date = Date()
    ) -> RSSAutoDownloadProcessingPlan {
        guard state.isProcessingEnabled else {
            return RSSAutoDownloadProcessingPlan(matches: [], updatedState: state)
        }

        var updatedState = state
        var matches: [RSSAutoDownloadMatch] = []
        var plannedSources = Set<URL>()

        for feed in library.feeds {
            for article in feed.articles where article.isRead == false && article.torrentSource != nil {
                guard let match = firstMatch(
                    for: article,
                    in: feed,
                    state: &updatedState,
                    plannedSources: &plannedSources,
                    now: now
                ) else {
                    continue
                }

                matches.append(match)
            }
        }

        return RSSAutoDownloadProcessingPlan(
            matches: matches,
            updatedState: RSSAutoDownloadState(
                isProcessingEnabled: updatedState.isProcessingEnabled,
                rules: updatedState.rules.sortedByPriority()
            )
        )
    }

    private func firstMatch(
        for article: RSSArticle,
        in feed: RSSFeedSubscription,
        state: inout RSSAutoDownloadState,
        plannedSources: inout Set<URL>,
        now: Date
    ) -> RSSAutoDownloadMatch? {
        let sortedRuleIDs = state.rules.sortedByPriority().map(\.id)

        for ruleID in sortedRuleIDs {
            guard let index = state.rules.firstIndex(where: { $0.id == ruleID }) else {
                continue
            }

            var rule = state.rules[index]
            guard rule.accepts(article, feedURL: feed.url, now: now),
                  let request = rule.addTorrentRequest(for: article),
                  plannedSources.insert(request.source).inserted else {
                continue
            }

            state.rules[index] = rule
            return RSSAutoDownloadMatch(
                feedID: feed.id,
                articleID: article.id,
                article: article,
                ruleID: rule.id,
                ruleName: rule.name,
                options: rule.addOptions,
                request: request
            )
        }

        return nil
    }
}
