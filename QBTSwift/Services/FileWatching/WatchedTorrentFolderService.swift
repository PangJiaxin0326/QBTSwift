import Foundation

struct WatchedTorrentAddOptions: Codable, Hashable, Sendable {
    var saveDirectory: URL
    var category: String
    var tags: Set<String>
    var startImmediately: Bool

    init(
        saveDirectory: URL,
        category: String = "",
        tags: Set<String> = [],
        startImmediately: Bool = true
    ) {
        self.saveDirectory = saveDirectory
        self.category = category
        self.tags = TagListFormatter.normalizedTags(from: tags)
        self.startImmediately = startImmediately
    }

    private enum CodingKeys: String, CodingKey {
        case saveDirectory
        case category
        case tags
        case startImmediately
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            saveDirectory: try container.decode(URL.self, forKey: .saveDirectory),
            category: try container.decodeIfPresent(String.self, forKey: .category) ?? "",
            tags: try container.decodeIfPresent(Set<String>.self, forKey: .tags) ?? [],
            startImmediately: try container.decodeIfPresent(Bool.self, forKey: .startImmediately) ?? true
        )
    }
}

struct WatchedFolderRule: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var folderURL: URL
    var folderBookmark: Data?
    var isEnabled: Bool
    var isRecursive: Bool
    var addOptions: WatchedTorrentAddOptions
    var saveDirectoryBookmark: Data?

    var saveDirectory: URL {
        get { addOptions.saveDirectory }
        set { addOptions.saveDirectory = newValue }
    }

    var category: String {
        get { addOptions.category }
        set { addOptions.category = newValue }
    }

    var tags: Set<String> {
        get { addOptions.tags }
        set { addOptions.tags = TagListFormatter.normalizedTags(from: newValue) }
    }

    var startImmediately: Bool {
        get { addOptions.startImmediately }
        set { addOptions.startImmediately = newValue }
    }

    init(
        id: UUID = UUID(),
        folderURL: URL,
        folderBookmark: Data? = nil,
        saveDirectory: URL,
        saveDirectoryBookmark: Data? = nil,
        category: String = "",
        tags: Set<String> = [],
        startImmediately: Bool = true,
        isEnabled: Bool = true,
        isRecursive: Bool = false
    ) {
        self.init(
            id: id,
            folderURL: folderURL,
            folderBookmark: folderBookmark,
            isEnabled: isEnabled,
            isRecursive: isRecursive,
            saveDirectoryBookmark: saveDirectoryBookmark,
            addOptions: WatchedTorrentAddOptions(
                saveDirectory: saveDirectory,
                category: category,
                tags: tags,
                startImmediately: startImmediately
            )
        )
    }

    init(
        id: UUID = UUID(),
        folderURL: URL,
        folderBookmark: Data? = nil,
        isEnabled: Bool = true,
        isRecursive: Bool = false,
        saveDirectoryBookmark: Data? = nil,
        addOptions: WatchedTorrentAddOptions
    ) {
        self.id = id
        self.folderURL = folderURL
        self.folderBookmark = folderBookmark
        self.isEnabled = isEnabled
        self.isRecursive = isRecursive
        self.addOptions = addOptions
        self.saveDirectoryBookmark = saveDirectoryBookmark
    }

    func scopedAccess() throws -> WatchedFolderScopedAccess {
        let resolvedFolderURL = try Self.resolvedURL(bookmark: folderBookmark, fallback: folderURL)
        let resolvedSaveDirectory = try Self.resolvedURL(bookmark: saveDirectoryBookmark, fallback: saveDirectory)
        return WatchedFolderScopedAccess(
            folderURL: resolvedFolderURL,
            saveDirectory: resolvedSaveDirectory,
            folderAccessWasStarted: folderBookmark != nil && resolvedFolderURL.startAccessingSecurityScopedResource(),
            saveDirectoryAccessWasStarted: saveDirectoryBookmark != nil && resolvedSaveDirectory.startAccessingSecurityScopedResource()
        )
    }

    private static func resolvedURL(bookmark: Data?, fallback: URL) throws -> URL {
        guard let bookmark else {
            return fallback
        }

        var isStale = false
        // Security-scoped bookmarks are a macOS App Sandbox concept; the option
        // is unavailable on iOS (watched folders are a macOS-only feature).
        #if os(macOS)
        let resolutionOptions: URL.BookmarkResolutionOptions = [.withSecurityScope]
        #else
        let resolutionOptions: URL.BookmarkResolutionOptions = []
        #endif
        return try URL(
            resolvingBookmarkData: bookmark,
            options: resolutionOptions,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }
}

struct WatchedFolderScopedAccess: Sendable {
    var folderURL: URL
    var saveDirectory: URL
    private var folderAccessWasStarted: Bool
    private var saveDirectoryAccessWasStarted: Bool

    init(
        folderURL: URL,
        saveDirectory: URL,
        folderAccessWasStarted: Bool,
        saveDirectoryAccessWasStarted: Bool
    ) {
        self.folderURL = folderURL
        self.saveDirectory = saveDirectory
        self.folderAccessWasStarted = folderAccessWasStarted
        self.saveDirectoryAccessWasStarted = saveDirectoryAccessWasStarted
    }

    func stopAccessing() {
        if folderAccessWasStarted {
            folderURL.stopAccessingSecurityScopedResource()
        }
        if saveDirectoryAccessWasStarted {
            saveDirectory.stopAccessingSecurityScopedResource()
        }
    }
}

struct WatchedTorrentCandidate: Identifiable, Equatable, Sendable {
    var fileURL: URL
    var request: AddTorrentFileEngineRequest

    var id: String { fileURL.standardizedFileURL.path }
}

protocol WatchedTorrentFolderServicing: Sendable {
    func scanCandidates(_ rule: WatchedFolderRule) async throws -> [WatchedTorrentCandidate]
    func reserveCandidateForImport(_ candidate: WatchedTorrentCandidate) async -> Bool
    func markCandidateImportSucceeded(_ candidate: WatchedTorrentCandidate) async
    func markCandidateImportFailed(_ candidate: WatchedTorrentCandidate) async
}

enum WatchedFolderRuleValidationError: Error, Equatable, LocalizedError, Sendable {
    case watchedFolderMustBeFileURL(URL)
    case watchedFolderMissing(URL)
    case watchedFolderIsNotDirectory(URL)
    case saveDirectoryMustBeFileURL(URL)
    case saveDirectoryMissing(URL)
    case saveDirectoryIsNotDirectory(URL)
    case duplicateWatchedFolder(URL)
    case overlappingWatchedFolder(URL, URL)

    var errorDescription: String? {
        switch self {
        case let .watchedFolderMustBeFileURL(url):
            "Watched folder must be a local folder: \(url.absoluteString)."
        case let .watchedFolderMissing(url):
            "Watched folder does not exist: \(url.path)."
        case let .watchedFolderIsNotDirectory(url):
            "Watched folder is not a directory: \(url.path)."
        case let .saveDirectoryMustBeFileURL(url):
            "Save directory must be a local folder: \(url.absoluteString)."
        case let .saveDirectoryMissing(url):
            "Save directory does not exist: \(url.path)."
        case let .saveDirectoryIsNotDirectory(url):
            "Save directory is not a directory: \(url.path)."
        case let .duplicateWatchedFolder(url):
            "Watched folder is already configured: \(url.path)."
        case let .overlappingWatchedFolder(firstURL, secondURL):
            "Watched folders cannot overlap: \(firstURL.path) and \(secondURL.path)."
        }
    }
}

actor WatchedTorrentFolderService {
    private var importedPaths: Set<String> = []
    private var reservedPaths: Set<String> = []
    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    static func validate(_ rule: WatchedFolderRule, fileManager: FileManager = .default) throws {
        let scopedAccess = try rule.scopedAccess()
        defer { scopedAccess.stopAccessing() }

        try validate(rule, scopedAccess: scopedAccess, fileManager: fileManager)
    }

    private static func validate(
        _ rule: WatchedFolderRule,
        scopedAccess: WatchedFolderScopedAccess,
        fileManager: FileManager
    ) throws {
        try validateDirectory(
            scopedAccess.folderURL,
            fileManager: fileManager,
            notFileURL: .watchedFolderMustBeFileURL(scopedAccess.folderURL),
            missing: .watchedFolderMissing(scopedAccess.folderURL),
            notDirectory: .watchedFolderIsNotDirectory(scopedAccess.folderURL)
        )
        try validateDirectory(
            scopedAccess.saveDirectory,
            fileManager: fileManager,
            notFileURL: .saveDirectoryMustBeFileURL(scopedAccess.saveDirectory),
            missing: .saveDirectoryMissing(scopedAccess.saveDirectory),
            notDirectory: .saveDirectoryIsNotDirectory(scopedAccess.saveDirectory)
        )
    }

    static func validate(_ rules: [WatchedFolderRule], fileManager: FileManager = .default) throws {
        var watchedFolders: [(path: String, url: URL)] = []
        for rule in rules where rule.isEnabled {
            let scopedAccess = try rule.scopedAccess()
            defer { scopedAccess.stopAccessing() }

            try validate(rule, scopedAccess: scopedAccess, fileManager: fileManager)
            let path = normalizedPath(for: scopedAccess.folderURL)
            for watchedFolder in watchedFolders {
                if watchedFolder.path == path {
                    throw WatchedFolderRuleValidationError.duplicateWatchedFolder(scopedAccess.folderURL)
                }
                if pathsOverlap(path, watchedFolder.path) {
                    throw WatchedFolderRuleValidationError.overlappingWatchedFolder(watchedFolder.url, scopedAccess.folderURL)
                }
            }

            watchedFolders.append((path, scopedAccess.folderURL))
        }
    }

    private static func pathsOverlap(_ firstPath: String, _ secondPath: String) -> Bool {
        isDescendant(firstPath, of: secondPath) || isDescendant(secondPath, of: firstPath)
    }

    private static func isDescendant(_ childPath: String, of parentPath: String) -> Bool {
        guard childPath != parentPath else {
            return false
        }

        let normalizedParent = parentPath.hasSuffix("/") ? parentPath : parentPath + "/"
        return childPath.hasPrefix(normalizedParent)
    }

    func validate(_ rule: WatchedFolderRule) throws {
        try Self.validate(rule, fileManager: fileManager)
    }

    func validate(_ rules: [WatchedFolderRule]) throws {
        try Self.validate(rules, fileManager: fileManager)
    }

    func scan(_ rule: WatchedFolderRule) throws -> [WatchedTorrentCandidate] {
        guard rule.isEnabled else {
            return []
        }

        let scopedAccess = try rule.scopedAccess()
        defer { scopedAccess.stopAccessing() }

        try Self.validate(rule, scopedAccess: scopedAccess, fileManager: fileManager)

        var candidates: [WatchedTorrentCandidate] = []
        for fileURL in try torrentFileURLs(in: scopedAccess.folderURL, recursive: rule.isRecursive) {
            let path = Self.normalizedPath(for: fileURL)
            guard importedPaths.contains(path) == false, reservedPaths.contains(path) == false else {
                continue
            }

            candidates.append(
                WatchedTorrentCandidate(
                    fileURL: fileURL,
                    request: AddTorrentFileEngineRequest(
                        fileURL: fileURL,
                        saveDirectory: scopedAccess.saveDirectory,
                        category: rule.addOptions.category,
                        tags: rule.addOptions.tags,
                        startImmediately: rule.addOptions.startImmediately
                    )
                )
            )
        }

        return candidates.sorted {
            Self.normalizedPath(for: $0.fileURL).localizedStandardCompare(Self.normalizedPath(for: $1.fileURL)) == .orderedAscending
        }
    }

    func importNewTorrents(
        from rule: WatchedFolderRule,
        using addTorrentFile: @Sendable (AddTorrentFileEngineRequest) async throws -> Void
    ) async throws -> [WatchedTorrentCandidate] {
        let scopedAccess = try rule.scopedAccess()
        defer { scopedAccess.stopAccessing() }

        let candidates = try scan(rule)
        var importedCandidates: [WatchedTorrentCandidate] = []

        for candidate in candidates {
            guard reserveForImport(candidate) else {
                continue
            }

            do {
                try await addTorrentFile(candidate.request)
                markImportSucceeded(candidate)
                importedCandidates.append(candidate)
            } catch {
                markImportFailed(candidate)
                throw error
            }
        }

        return importedCandidates
    }

    @discardableResult
    func reserveForImport(_ candidate: WatchedTorrentCandidate) -> Bool {
        reserveForImport(fileURL: candidate.fileURL)
    }

    @discardableResult
    func reserveForImport(fileURL: URL) -> Bool {
        guard isTorrentFile(fileURL) else {
            return false
        }

        let path = Self.normalizedPath(for: fileURL)
        guard importedPaths.contains(path) == false, reservedPaths.contains(path) == false else {
            return false
        }

        reservedPaths.insert(path)
        return true
    }

    func markImportSucceeded(_ candidate: WatchedTorrentCandidate) {
        markImportSucceeded(fileURL: candidate.fileURL)
    }

    func markImportSucceeded(fileURL: URL) {
        let path = Self.normalizedPath(for: fileURL)
        reservedPaths.remove(path)
        importedPaths.insert(path)
    }

    func markImportFailed(_ candidate: WatchedTorrentCandidate) {
        markImportFailed(fileURL: candidate.fileURL)
    }

    func markImportFailed(fileURL: URL) {
        reservedPaths.remove(Self.normalizedPath(for: fileURL))
    }

    func forgetImportedFile(at fileURL: URL) {
        let path = Self.normalizedPath(for: fileURL)
        importedPaths.remove(path)
        reservedPaths.remove(path)
    }

    private static func validateDirectory(
        _ url: URL,
        fileManager: FileManager,
        notFileURL: WatchedFolderRuleValidationError,
        missing: WatchedFolderRuleValidationError,
        notDirectory: WatchedFolderRuleValidationError
    ) throws {
        guard url.isFileURL else {
            throw notFileURL
        }

        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw missing
        }
        guard isDirectory.boolValue else {
            throw notDirectory
        }
    }

    private func torrentFileURLs(in folderURL: URL, recursive: Bool) throws -> [URL] {
        if recursive {
            guard let enumerator = fileManager.enumerator(
                at: folderURL,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                return []
            }

            var fileURLs: [URL] = []
            for case let fileURL as URL in enumerator {
                if try isRegularTorrentFile(fileURL) {
                    fileURLs.append(fileURL)
                }
            }
            return fileURLs
        }

        let fileURLs = try fileManager.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        )
        return try fileURLs.filter(isRegularTorrentFile)
    }

    private func isRegularTorrentFile(_ fileURL: URL) throws -> Bool {
        guard isTorrentFile(fileURL) else {
            return false
        }

        let resourceValues = try fileURL.resourceValues(forKeys: [.isRegularFileKey])
        return resourceValues.isRegularFile == true
    }

    private func isTorrentFile(_ fileURL: URL) -> Bool {
        fileURL.pathExtension.lowercased() == "torrent"
    }

    private static func normalizedPath(for fileURL: URL) -> String {
        fileURL.standardizedFileURL.path
    }
}

extension WatchedTorrentFolderService: WatchedTorrentFolderServicing {
    func scanCandidates(_ rule: WatchedFolderRule) async throws -> [WatchedTorrentCandidate] {
        try scan(rule)
    }

    func reserveCandidateForImport(_ candidate: WatchedTorrentCandidate) async -> Bool {
        reserveForImport(candidate)
    }

    func markCandidateImportSucceeded(_ candidate: WatchedTorrentCandidate) async {
        markImportSucceeded(candidate)
    }

    func markCandidateImportFailed(_ candidate: WatchedTorrentCandidate) async {
        markImportFailed(candidate)
    }
}
