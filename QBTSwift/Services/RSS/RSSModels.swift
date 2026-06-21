import Foundation

struct RSSFolder: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: UUID
    var title: String

    init(id: UUID = UUID(), title: String) {
        self.id = id
        self.title = title
    }
}

struct RSSFeedSubscription: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: UUID
    var title: String
    var url: URL
    var folderID: RSSFolder.ID?
    var articles: [RSSArticle]
    var lastRefreshedAt: Date?

    var unreadCount: Int {
        articles.filter { $0.isRead == false }.count
    }

    init(
        id: UUID = UUID(),
        title: String,
        url: URL,
        folderID: RSSFolder.ID? = nil,
        articles: [RSSArticle] = [],
        lastRefreshedAt: Date? = nil
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.folderID = folderID
        self.articles = articles
        self.lastRefreshedAt = lastRefreshedAt
    }
}

struct RSSLibrarySnapshot: Codable, Equatable, Sendable {
    var folders: [RSSFolder]
    var feeds: [RSSFeedSubscription]

    var unreadCount: Int {
        feeds.reduce(0) { $0 + $1.unreadCount }
    }

    static let empty = RSSLibrarySnapshot(
        folders: [RSSFolder(id: Self.defaultFolderID, title: "Feeds")],
        feeds: []
    )

    static let defaultFolderID = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
}

struct RSSFeed: Codable, Equatable, Sendable {
    var title: String
    var articles: [RSSArticle]

    var unreadCount: Int {
        articles.filter { $0.isRead == false }.count
    }
}

struct RSSArticle: Codable, Identifiable, Equatable, Hashable, Sendable {
    var id: String { guid ?? torrentURL?.absoluteString ?? link?.absoluteString ?? title }
    var guid: String?
    var title: String
    var author: String?
    var link: URL?
    var torrentURL: URL?
    var publishedAt: Date?
    var isRead: Bool
    var summary: String?
    var torrentSource: URL? { torrentURL ?? link }

    init(
        guid: String? = nil,
        title: String,
        author: String? = nil,
        link: URL?,
        torrentURL: URL? = nil,
        publishedAt: Date?,
        isRead: Bool = false,
        summary: String? = nil
    ) {
        self.guid = guid
        self.title = title
        self.author = author
        self.link = link
        self.torrentURL = torrentURL
        self.publishedAt = publishedAt
        self.isRead = isRead
        self.summary = summary
    }
}

struct RSSAutoDownloadAddOptions: Codable, Equatable, Sendable {
    var savePath: String
    var startImmediately: Bool
    var category: String
    var tags: Set<String>

    init(
        savePath: String,
        startImmediately: Bool = true,
        category: String = "",
        tags: Set<String> = []
    ) {
        self.savePath = savePath
        self.startImmediately = startImmediately
        self.category = category
        self.tags = TagListFormatter.normalizedTags(from: tags)
    }

    init(downloadPreferences: DownloadPreferences) {
        self.init(
            savePath: downloadPreferences.defaultSavePath,
            startImmediately: downloadPreferences.startTransfersAfterAdding,
            category: downloadPreferences.defaultCategory,
            tags: downloadPreferences.defaultTags
        )
    }

    var saveDirectory: URL {
        URL(fileURLWithPath: savePath, isDirectory: true)
    }

    private enum CodingKeys: String, CodingKey {
        case savePath
        case startImmediately
        case category
        case tags
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            savePath: try container.decodeIfPresent(String.self, forKey: .savePath) ?? "",
            startImmediately: try container.decodeIfPresent(Bool.self, forKey: .startImmediately) ?? true,
            category: try container.decodeIfPresent(String.self, forKey: .category) ?? "",
            tags: try container.decodeIfPresent(Set<String>.self, forKey: .tags) ?? []
        )
    }
}

struct RSSAutoDownloadAddRequest: Equatable, Sendable {
    var source: URL
    var displayName: String
    var saveDirectory: URL
    var category: String
    var tags: Set<String>
    var startImmediately: Bool
}

struct RSSAutoDownloadState: Codable, Equatable, Sendable {
    var isProcessingEnabled: Bool
    var rules: [RSSAutoDownloadRule]

    static let defaults = RSSAutoDownloadState(isProcessingEnabled: false, rules: [])
}

enum RSSAutoDownloadRuleFileError: Error, Equatable, LocalizedError, Sendable {
    case invalidFormat
    case duplicateRuleName(String)

    var errorDescription: String? {
        switch self {
        case .invalidFormat:
            "The selected RSS rule file is not valid JSON."
        case let .duplicateRuleName(name):
            "RSS downloader rule names must be unique. Duplicate rule: \(name)."
        }
    }
}

enum RSSAutoDownloadRuleFile {
    static func exportRules(_ rules: [RSSAutoDownloadRule]) throws -> String {
        var keyedRules: [String: RSSAutoDownloadRule] = [:]
        for rule in rules {
            if keyedRules[rule.name] != nil {
                throw RSSAutoDownloadRuleFileError.duplicateRuleName(rule.name)
            }
            keyedRules[rule.name] = rule
        }

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(keyedRules)
        return String(decoding: data, as: UTF8.self)
    }

    static func importRules(from string: String) throws -> [RSSAutoDownloadRule] {
        guard let data = string.data(using: .utf8) else {
            throw RSSAutoDownloadRuleFileError.invalidFormat
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let keyedRules = try? decoder.decode([String: RSSAutoDownloadRule].self, from: data) {
            return keyedRules
                .map { key, rule in
                    var rule = rule
                    if rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        rule.name = key
                    }
                    return rule
                }
                .sortedByPriority()
        }

        if let rules = try? decoder.decode([RSSAutoDownloadRule].self, from: data) {
            return rules.sortedByPriority()
        }

        throw RSSAutoDownloadRuleFileError.invalidFormat
    }
}

struct RSSAutoDownloadRule: Codable, Identifiable, Equatable, Sendable {
    var id: UUID
    var name: String
    var isEnabled: Bool
    var priority: Int
    var useRegex: Bool
    var mustContain: String
    var mustNotContain: String
    var episodeFilter: String
    var affectedFeedURLs: [URL]
    var ignoreDays: Int
    var lastMatch: Date?
    var useSmartEpisodeFilter: Bool
    var previouslyMatchedEpisodes: [String]
    var allowRepackOrProper: Bool
    var addOptions: RSSAutoDownloadAddOptions

    init(
        id: UUID = UUID(),
        name: String,
        isEnabled: Bool = true,
        priority: Int = 0,
        useRegex: Bool = false,
        mustContain: String = "",
        mustNotContain: String = "",
        episodeFilter: String = "",
        affectedFeedURLs: [URL] = [],
        ignoreDays: Int = 0,
        lastMatch: Date? = nil,
        useSmartEpisodeFilter: Bool = false,
        previouslyMatchedEpisodes: [String] = [],
        allowRepackOrProper: Bool = true,
        addOptions: RSSAutoDownloadAddOptions
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.priority = priority
        self.useRegex = useRegex
        self.mustContain = mustContain
        self.mustNotContain = mustNotContain
        self.episodeFilter = episodeFilter
        self.affectedFeedURLs = affectedFeedURLs
        self.ignoreDays = ignoreDays
        self.lastMatch = lastMatch
        self.useSmartEpisodeFilter = useSmartEpisodeFilter
        self.previouslyMatchedEpisodes = previouslyMatchedEpisodes
        self.allowRepackOrProper = allowRepackOrProper
        self.addOptions = addOptions
    }

    init(
        name: String,
        mustContain: String,
        mustNotContain: String,
        episodeRange: ClosedRange<Int>?,
        ignoreArticlesPublishedBefore: Date?,
        allowRepackOrProper: Bool,
        addOptions: DownloadPreferences
    ) {
        self.init(
            name: name,
            mustContain: mustContain,
            mustNotContain: mustNotContain,
            episodeFilter: episodeRange.map { "1x\($0.lowerBound)-\($0.upperBound);" } ?? "",
            ignoreDays: 0,
            lastMatch: ignoreArticlesPublishedBefore,
            allowRepackOrProper: allowRepackOrProper,
            addOptions: RSSAutoDownloadAddOptions(downloadPreferences: addOptions)
        )
    }

    func matches(_ article: RSSArticle) -> Bool {
        matches(article, feedURL: nil)
    }

    func matches(_ article: RSSArticle, feedURL: URL?) -> Bool {
        guard isEnabled else {
            return false
        }

        guard let feedURL,
              affectedFeedURLs.contains(where: { $0.absoluteString.caseInsensitiveCompare(feedURL.absoluteString) == .orderedSame }) else {
            return false
        }

        let title = article.title
        guard matchesMustContainExpression(title) else {
            return false
        }

        guard matchesMustNotContainExpression(title) else {
            return false
        }

        if allowRepackOrProper == false {
            let loweredTitle = title.lowercased()
            guard loweredTitle.contains("repack") == false, loweredTitle.contains("proper") == false else {
                return false
            }
        }

        if ignoreDays > 0,
           let lastMatch,
           let publishedAt = article.publishedAt,
           let ignoreCutoff = Calendar(identifier: .gregorian).date(byAdding: .day, value: ignoreDays, to: lastMatch),
           publishedAt < ignoreCutoff {
            return false
        }

        guard matchesEpisodeFilterExpression(title) else {
            return false
        }

        guard smartEpisodeMarkers(for: title) != nil else {
            return false
        }

        return true
    }

    func addRequest(for article: RSSArticle) -> AddMagnetRequest? {
        guard let source = article.torrentSource, source.scheme?.lowercased() == "magnet" else {
            return nil
        }

        return AddMagnetRequest(
            magnetURI: source.absoluteString,
            saveDirectory: addOptions.saveDirectory,
            displayName: article.title,
            category: addOptions.category,
            tags: addOptions.tags,
            startImmediately: addOptions.startImmediately
        )
    }

    func addTorrentRequest(for article: RSSArticle) -> RSSAutoDownloadAddRequest? {
        guard let source = article.torrentSource else {
            return nil
        }

        return RSSAutoDownloadAddRequest(
            source: source,
            displayName: article.title,
            saveDirectory: addOptions.saveDirectory,
            category: addOptions.category,
            tags: addOptions.tags,
            startImmediately: addOptions.startImmediately
        )
    }

    mutating func accepts(_ article: RSSArticle, feedURL: URL?, now: Date = Date()) -> Bool {
        guard matches(article, feedURL: feedURL) else {
            return false
        }

        lastMatch = article.publishedAt ?? now
        if let markers = smartEpisodeMarkers(for: article.title), markers.isEmpty == false {
            previouslyMatchedEpisodes.append(contentsOf: markers.filter { previouslyMatchedEpisodes.contains($0) == false })
        }
        return true
    }

    private func matchesMustContainExpression(_ title: String) -> Bool {
        let expressions = expressionList(from: mustContain)
        guard expressions.isEmpty == false else {
            return true
        }

        return expressions.contains { matchesExpression(title, expression: $0) }
    }

    private func matchesMustNotContainExpression(_ title: String) -> Bool {
        let expressions = expressionList(from: mustNotContain)
        guard expressions.isEmpty == false else {
            return true
        }

        return expressions.contains { matchesExpression(title, expression: $0) } == false
    }

    private func expressionList(from value: String) -> [String] {
        let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedValue.isEmpty == false else {
            return []
        }

        if useRegex {
            return [trimmedValue]
        }

        return trimmedValue.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
    }

    private func matchesExpression(_ title: String, expression: String) -> Bool {
        guard expression.isEmpty == false else {
            return true
        }

        if useRegex {
            guard let regex = Self.regex(expression) else {
                return false
            }

            return regex.firstMatch(in: title, range: NSRange(title.startIndex..<title.endIndex, in: title)) != nil
        }

        let tokens = expression.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.isEmpty == false else {
            return true
        }

        return tokens.allSatisfy { token in
            let pattern = Self.wildcardRegexPattern(from: token)
            guard let regex = Self.regex(pattern) else {
                return false
            }

            return regex.firstMatch(in: title, range: NSRange(title.startIndex..<title.endIndex, in: title)) != nil
        }
    }

    private func matchesEpisodeFilterExpression(_ title: String) -> Bool {
        let trimmedFilter = episodeFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedFilter.isEmpty == false else {
            return true
        }

        guard let filter = Self.parsedEpisodeFilter(trimmedFilter),
              let articleEpisode = Self.seasonEpisode(in: title) else {
            return false
        }

        for component in filter.episodes {
            switch component {
            case let .single(episode):
                if articleEpisode.season == filter.season, articleEpisode.episode == episode {
                    return true
                }
            case let .closed(first, last):
                if articleEpisode.season == filter.season, first <= articleEpisode.episode, articleEpisode.episode <= last {
                    return true
                }
            case let .open(first):
                if (articleEpisode.season == filter.season && articleEpisode.episode >= first) || articleEpisode.season > filter.season {
                    return true
                }
            }
        }

        return false
    }

    private func smartEpisodeMarkers(for title: String) -> [String]? {
        guard useSmartEpisodeFilter else {
            return []
        }

        guard let episode = Self.smartEpisodeName(in: title) else {
            return nil
        }

        guard previouslyMatchedEpisodes.contains(episode) else {
            return [episode]
        }

        guard allowRepackOrProper else {
            return nil
        }

        let isRepack = title.range(of: "repack", options: [.caseInsensitive, .diacriticInsensitive]) != nil
        let isProper = title.range(of: "proper", options: [.caseInsensitive, .diacriticInsensitive]) != nil
        guard isRepack || isProper else {
            return nil
        }

        let fullEpisode = "\(episode)\(isRepack ? "-REPACK" : "")\(isProper ? "-PROPER" : "")"
        guard previouslyMatchedEpisodes.contains(fullEpisode) == false else {
            return nil
        }

        var markers = [fullEpisode]
        if isRepack && isProper {
            markers.append("\(episode)-REPACK")
            markers.append("\(episode)-PROPER")
        }
        return markers
    }

    private static func regex(_ pattern: String) -> NSRegularExpression? {
        try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private static func wildcardRegexPattern(from wildcard: String) -> String {
        wildcard.reduce(into: "") { result, character in
            switch character {
            case "*":
                result += ".*"
            case "?":
                result += "."
            default:
                result += NSRegularExpression.escapedPattern(for: String(character))
            }
        }
    }

    private static func parsedEpisodeFilter(_ value: String) -> ParsedEpisodeFilter? {
        let pieces = value.split(separator: "x", maxSplits: 1).map(String.init)
        guard pieces.count == 2,
              let season = Int(pieces[0]),
              pieces[1].hasSuffix(";") else {
            return nil
        }

        let components = pieces[1]
            .split(separator: ";")
            .compactMap { EpisodeFilterComponent(String($0)) }
        guard components.isEmpty == false else {
            return nil
        }

        return ParsedEpisodeFilter(season: season, episodes: components)
    }

    private static func seasonEpisode(in title: String) -> (season: Int, episode: Int)? {
        for pattern in [
            #"\bs0?(\d{1,4})[ -_\.]?e0?(\d{1,4})(?:\D|\b)"#,
            #"\b(\d{1,4})x0?(\d{1,4})(?:\D|\b)"#
        ] {
            guard let regex = Self.regex(pattern) else {
                continue
            }

            let range = NSRange(title.startIndex..<title.endIndex, in: title)
            guard let match = regex.firstMatch(in: title, range: range),
                  match.numberOfRanges >= 3,
                  let seasonRange = Range(match.range(at: 1), in: title),
                  let episodeRange = Range(match.range(at: 2), in: title),
                  let season = Int(title[seasonRange]),
                  let episode = Int(title[episodeRange]) else {
                continue
            }
            return (season, episode)
        }

        return nil
    }

    private static func smartEpisodeName(in title: String) -> String? {
        for pattern in [
            #"s(\d+)e(\d+)"#,
            #"(\d+)x(\d+)"#,
            #"(\d{4}[.\-]\d{1,2}[.\-]\d{1,2})"#,
            #"(\d{1,2}[.\-]\d{1,2}[.\-]\d{4})"#
        ] {
            guard let regex = Self.regex(pattern) else {
                continue
            }

            let range = NSRange(title.startIndex..<title.endIndex, in: title)
            guard let match = regex.firstMatch(in: title, range: range) else {
                continue
            }

            var captures: [String] = []
            for index in 1..<match.numberOfRanges {
                guard let range = Range(match.range(at: index), in: title) else {
                    continue
                }
                captures.append(String(title[range]))
            }
            if captures.isEmpty == false {
                return captures.joined(separator: "x")
            }
        }

        return nil
    }

    private struct ParsedEpisodeFilter {
        var season: Int
        var episodes: [EpisodeFilterComponent]
    }

    private enum EpisodeFilterComponent {
        case single(Int)
        case closed(Int, Int)
        case open(Int)

        init?(_ value: String) {
            var value = value
            while value.count > 1, value.first == "0" {
                value.removeFirst()
            }

            if value.hasSuffix("-"), let first = Int(value.dropLast()) {
                self = .open(first)
            } else if value.contains("-") {
                let range = value.split(separator: "-", maxSplits: 1).map(String.init)
                guard range.count == 2,
                      let first = Int(range[0]),
                      let last = Int(range[1]),
                      first <= last else {
                    return nil
                }
                self = .closed(first, last)
            } else if let episode = Int(value) {
                self = .single(episode)
            } else {
                return nil
            }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case isEnabled = "enabled"
        case priority
        case useRegex
        case mustContain
        case mustNotContain
        case episodeFilter
        case affectedFeedURLs = "affectedFeeds"
        case ignoreDays
        case lastMatch
        case useSmartEpisodeFilter = "smartFilter"
        case previouslyMatchedEpisodes
        case allowRepackOrProper
        case addOptions
        case torrentParams
        case savePath
        case assignedCategory
        case addPaused
    }

    private enum TorrentParamsCodingKeys: String, CodingKey {
        case savePath = "save_path"
        case category
        case tags
        case stopped
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        self.name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.priority = try container.decodeIfPresent(Int.self, forKey: .priority) ?? 0
        self.useRegex = try container.decodeIfPresent(Bool.self, forKey: .useRegex) ?? false
        self.mustContain = try container.decodeIfPresent(String.self, forKey: .mustContain) ?? ""
        self.mustNotContain = try container.decodeIfPresent(String.self, forKey: .mustNotContain) ?? ""
        self.episodeFilter = try container.decodeIfPresent(String.self, forKey: .episodeFilter) ?? ""
        if let feedURLs = try? container.decodeIfPresent([URL].self, forKey: .affectedFeedURLs) {
            self.affectedFeedURLs = feedURLs
        } else if let feedURLString = try container.decodeIfPresent(String.self, forKey: .affectedFeedURLs),
                  let feedURL = URL(string: feedURLString) {
            self.affectedFeedURLs = [feedURL]
        } else {
            self.affectedFeedURLs = []
        }
        self.ignoreDays = try container.decodeIfPresent(Int.self, forKey: .ignoreDays) ?? 0
        if let lastMatch = try? container.decodeIfPresent(Date.self, forKey: .lastMatch) {
            self.lastMatch = lastMatch
        } else if let lastMatchString = try container.decodeIfPresent(String.self, forKey: .lastMatch) {
            self.lastMatch = Self.date(from: lastMatchString)
        } else {
            self.lastMatch = nil
        }
        self.useSmartEpisodeFilter = try container.decodeIfPresent(Bool.self, forKey: .useSmartEpisodeFilter) ?? false
        if let episodes = try? container.decodeIfPresent([String].self, forKey: .previouslyMatchedEpisodes) {
            self.previouslyMatchedEpisodes = episodes
        } else if let episode = try container.decodeIfPresent(String.self, forKey: .previouslyMatchedEpisodes) {
            self.previouslyMatchedEpisodes = [episode]
        } else {
            self.previouslyMatchedEpisodes = []
        }
        self.allowRepackOrProper = try container.decodeIfPresent(Bool.self, forKey: .allowRepackOrProper) ?? true
        if let addOptions = try container.decodeIfPresent(RSSAutoDownloadAddOptions.self, forKey: .addOptions) {
            self.addOptions = addOptions
        } else if container.contains(.torrentParams) {
            let torrentParams = try container.nestedContainer(keyedBy: TorrentParamsCodingKeys.self, forKey: .torrentParams)
            let savePath = try torrentParams.decodeIfPresent(String.self, forKey: .savePath) ?? ""
            let category = try torrentParams.decodeIfPresent(String.self, forKey: .category) ?? ""
            let tags = try torrentParams.decodeIfPresent([String].self, forKey: .tags) ?? []
            let stopped = try torrentParams.decodeIfPresent(Bool.self, forKey: .stopped)
            self.addOptions = RSSAutoDownloadAddOptions(
                savePath: savePath,
                startImmediately: stopped.map { !$0 } ?? true,
                category: category,
                tags: TagListFormatter.normalizedTags(from: Set(tags))
            )
        } else {
            let savePath = try container.decodeIfPresent(String.self, forKey: .savePath) ?? ""
            let category = try container.decodeIfPresent(String.self, forKey: .assignedCategory) ?? ""
            let addPaused = try container.decodeIfPresent(Bool.self, forKey: .addPaused)
            self.addOptions = RSSAutoDownloadAddOptions(
                savePath: savePath,
                startImmediately: addPaused.map { !$0 } ?? true,
                category: category
            )
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(priority, forKey: .priority)
        try container.encode(useRegex, forKey: .useRegex)
        try container.encode(mustContain, forKey: .mustContain)
        try container.encode(mustNotContain, forKey: .mustNotContain)
        try container.encode(episodeFilter, forKey: .episodeFilter)
        try container.encode(affectedFeedURLs, forKey: .affectedFeedURLs)
        try container.encode(ignoreDays, forKey: .ignoreDays)
        try container.encodeIfPresent(lastMatch, forKey: .lastMatch)
        try container.encode(useSmartEpisodeFilter, forKey: .useSmartEpisodeFilter)
        try container.encode(previouslyMatchedEpisodes, forKey: .previouslyMatchedEpisodes)
        try container.encode(allowRepackOrProper, forKey: .allowRepackOrProper)
        try container.encode(addOptions, forKey: .addOptions)
    }

    private static func date(from value: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: value) {
            return date
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm Z"
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return date
            }
        }

        return nil
    }
}

extension Array where Element == RSSAutoDownloadRule {
    func sortedByPriority() -> [RSSAutoDownloadRule] {
        sorted { lhs, rhs in
            if lhs.priority == rhs.priority {
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }

            return lhs.priority < rhs.priority
        }
    }
}

enum RSSParserError: Error, Equatable, Sendable {
    case invalidData
}

struct RSSFeedParser {
    func parse(_ data: Data) throws -> RSSFeed {
        let delegate = RSSParserDelegate()
        let parser = XMLParser(data: Self.normalizedXMLData(from: data))
        parser.delegate = delegate

        guard parser.parse() else {
            throw RSSParserError.invalidData
        }

        return delegate.feed
    }

    private static func normalizedXMLData(from data: Data) -> Data {
        guard var xml = String(data: data, encoding: .utf8) else {
            return data
        }

        for (entity, replacement) in RSSParserHTMLEntityReplacements {
            xml = xml.replacingOccurrences(of: entity, with: replacement)
        }

        return Data(xml.utf8)
    }
}

private final class RSSParserDelegate: NSObject, XMLParserDelegate {
    private var elementStack: [String] = []
    private var currentText = ""
    private var feedTitle = ""
    private var seenArticleIDs: Set<String> = []
    private var currentGUID = ""
    private var currentTitle = ""
    private var currentAuthor = ""
    private var currentLink = ""
    private var currentTorrentURL = ""
    private var currentDate = ""
    private var currentSummary = ""
    private var summaryCaptureDepth: Int?
    private var articles: [RSSArticle] = []

    var feed: RSSFeed {
        RSSFeed(
            title: feedTitle.isEmpty ? "Untitled Feed" : feedTitle,
            articles: articles.sorted { lhs, rhs in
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
        )
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let element = Self.normalizedElementName(elementName)
        if summaryCaptureDepth != nil {
            currentSummary += currentText
        }
        elementStack.append(element)
        currentText = ""

        guard isInsideArticle else {
            return
        }

        switch element {
        case "description", "summary", "content", "encoded":
            if summaryCaptureDepth == nil {
                summaryCaptureDepth = elementStack.count
                currentSummary = ""
            }
        case "enclosure":
            let type = attributeDict.caseInsensitiveValue(for: "type")?.lowercased()
            if let url = attributeDict.caseInsensitiveValue(for: "url"),
               type == "application/x-bittorrent" || Self.isTorrentSource(url) {
                currentTorrentURL = url
            }
        case "link":
            guard let href = attributeDict.caseInsensitiveValue(for: "href") else {
                return
            }

            let rel = attributeDict.caseInsensitiveValue(for: "rel")?.lowercased()
            let type = attributeDict.caseInsensitiveValue(for: "type")?.lowercased()
            if rel == "enclosure" || type == "application/x-bittorrent" || Self.isTorrentSource(href) {
                currentTorrentURL = href
            } else if currentLink.isEmpty, rel == nil || rel == "alternate" {
                currentLink = href
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        currentText += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) {
            currentText += text
        }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let element = Self.normalizedElementName(elementName)
        if summaryCaptureDepth != nil {
            currentSummary += currentText
        }
        let trimmedText = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
        let endedSummaryCapture = summaryCaptureDepth == elementStack.count

        if isInsideArticle {
            switch element {
            case "guid", "id":
                currentGUID = trimmedText
            case "title":
                currentTitle = trimmedText
            case "author", "creator", "name":
                if currentAuthor.isEmpty {
                    currentAuthor = trimmedText
                }
            case "link":
                if currentLink.isEmpty {
                    currentLink = trimmedText
                }
            case "pubdate", "published", "updated":
                currentDate = trimmedText
            case "description", "summary", "content", "encoded":
                if endedSummaryCapture {
                    currentSummary = currentSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                    summaryCaptureDepth = nil
                }
            case "item", "entry":
                appendCurrentArticle()
            default:
                break
            }
        } else if element == "title", feedTitle.isEmpty {
            feedTitle = trimmedText
        }

        _ = elementStack.popLast()
        currentText = ""
    }

    private var isInsideArticle: Bool {
        elementStack.contains("item") || elementStack.contains("entry")
    }

    private func appendCurrentArticle() {
        let article = RSSArticle(
            guid: currentGUID.nilIfEmpty,
            title: currentTitle.nilIfEmpty ?? currentLink.nilIfEmpty ?? currentTorrentURL.nilIfEmpty ?? "Untitled Article",
            author: currentAuthor.nilIfEmpty,
            link: URL(string: currentLink),
            torrentURL: URL(string: currentTorrentURL),
            publishedAt: Self.date(from: currentDate),
            isRead: false,
            summary: currentSummary.nilIfEmpty
        )

        if seenArticleIDs.insert(article.id).inserted {
            articles.append(article)
        }

        currentGUID = ""
        currentTitle = ""
        currentAuthor = ""
        currentLink = ""
        currentTorrentURL = ""
        currentDate = ""
        currentSummary = ""
        summaryCaptureDepth = nil
    }

    private static func normalizedElementName(_ elementName: String) -> String {
        let lowercased = elementName.lowercased()
        return lowercased.split(separator: ":").last.map(String.init) ?? lowercased
    }

    private static func isTorrentSource(_ value: String) -> Bool {
        guard let url = URL(string: value), let scheme = url.scheme?.lowercased() else {
            return false
        }

        return scheme == "magnet" || url.pathExtension.caseInsensitiveCompare("torrent") == .orderedSame
    }

    private static func date(from value: String) -> Date? {
        if let date = ISO8601DateFormatter().date(from: value) {
            return date
        }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for format in [
            "EEE, dd MMM yyyy HH:mm:ss Z",
            "EEE, d MMM yyyy HH:mm:ss Z",
            "EEE, dd MMM yyyy HH:mm Z",
            "dd MMM yyyy HH:mm:ss Z"
        ] {
            formatter.dateFormat = format
            if let date = formatter.date(from: value) {
                return date
            }
        }

        return nil
    }
}

private let RSSParserHTMLEntityReplacements: [(String, String)] = [
    ("&nbsp;", "&#160;"),
    ("&ndash;", "&#8211;"),
    ("&mdash;", "&#8212;"),
    ("&lsquo;", "&#8216;"),
    ("&rsquo;", "&#8217;"),
    ("&ldquo;", "&#8220;"),
    ("&rdquo;", "&#8221;"),
    ("&hellip;", "&#8230;"),
    ("&copy;", "&#169;"),
    ("&reg;", "&#174;"),
    ("&trade;", "&#8482;")
]

private extension Dictionary where Key == String, Value == String {
    func caseInsensitiveValue(for key: String) -> String? {
        first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value
    }
}
