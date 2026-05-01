import Foundation
import Observation

enum WatchedFolderDirectoryTarget: Sendable {
    case watchedFolder
    case saveDirectory
}

@MainActor
@Observable
final class PreferencesViewModel {
    @ObservationIgnored private let repository: any PreferencesPersisting
    @ObservationIgnored var onPreferencesApplied: (@MainActor (AppPreferences) -> Void)?

    private(set) var current: AppPreferences
    var draft: AppPreferences
    var validationMessage: String?
    private(set) var hasLoaded = false
    private(set) var isApplying = false

    init(repository: any PreferencesPersisting, initialPreferences: AppPreferences) {
        self.repository = repository
        current = initialPreferences
        draft = initialPreferences
    }

    var hasChanges: Bool {
        draft != current
    }

    var defaultTagsText: String {
        get {
            draft.downloads.defaultTags.sorted().joined(separator: ", ")
        }
        set {
            draft.downloads.defaultTags = Self.tags(from: newValue)
        }
    }

    func load() async {
        let loadedPreferences = await repository.load()
        current = loadedPreferences
        draft = loadedPreferences
        validationMessage = nil
        hasLoaded = true
    }

    func apply() async {
        guard isApplying == false else {
            return
        }
        guard validate() else {
            return
        }

        let preferencesToSave = draft
        isApplying = true
        defer {
            isApplying = false
        }
        await repository.save(preferencesToSave)
        current = preferencesToSave
        if draft == preferencesToSave {
            draft = preferencesToSave
        }
        validationMessage = nil
        onPreferencesApplied?(preferencesToSave)
    }

    func cancel() {
        guard isApplying == false else {
            return
        }

        draft = current
        validationMessage = nil
    }

    func resetToDefaults() async {
        guard isApplying == false else {
            return
        }

        isApplying = true
        defer {
            isApplying = false
        }
        let defaults = await repository.reset()
        current = defaults
        draft = defaults
        validationMessage = nil
        onPreferencesApplied?(current)
    }

    func setTransferColumn(_ column: TransferListColumn, isVisible: Bool) {
        if isVisible {
            draft.transferList.visibleColumns.insert(column)
        } else {
            draft.transferList.visibleColumns.remove(column)
        }
    }

    func addWatchedFolderRule() {
        let defaultSavePath = draft.downloads.defaultSavePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let directory = URL(
            fileURLWithPath: defaultSavePath.isEmpty ? NSTemporaryDirectory() : defaultSavePath,
            isDirectory: true
        )
        draft.downloads.watchedFolders.append(
            WatchedFolderRule(
                folderURL: directory,
                saveDirectory: directory,
                category: draft.downloads.defaultCategory,
                tags: draft.downloads.defaultTags,
                startImmediately: draft.downloads.startTransfersAfterAdding
            )
        )
    }

    func removeWatchedFolderRule(id: WatchedFolderRule.ID) {
        draft.downloads.watchedFolders.removeAll { $0.id == id }
    }

    func watchedFolderTagsText(for rule: WatchedFolderRule) -> String {
        rule.tags.sorted().joined(separator: ", ")
    }

    func setWatchedFolderTags(_ text: String, for id: WatchedFolderRule.ID) {
        guard let index = draft.downloads.watchedFolders.firstIndex(where: { $0.id == id }) else {
            return
        }

        draft.downloads.watchedFolders[index].tags = Self.tags(from: text)
    }

    func setWatchedFolderPath(_ path: String, for id: WatchedFolderRule.ID, target: WatchedFolderDirectoryTarget) {
        guard let index = draft.downloads.watchedFolders.firstIndex(where: { $0.id == id }) else {
            return
        }

        let directory = URL(fileURLWithPath: path, isDirectory: true)
        switch target {
        case .watchedFolder:
            draft.downloads.watchedFolders[index].folderURL = directory
            draft.downloads.watchedFolders[index].folderBookmark = nil
        case .saveDirectory:
            draft.downloads.watchedFolders[index].saveDirectory = directory
            draft.downloads.watchedFolders[index].saveDirectoryBookmark = nil
        }
    }

    func setWatchedFolderDirectory(_ url: URL, for id: WatchedFolderRule.ID, target: WatchedFolderDirectoryTarget) {
        guard let index = draft.downloads.watchedFolders.firstIndex(where: { $0.id == id }) else {
            return
        }

        do {
            let bookmark = try Self.securityScopedBookmark(for: url)
            let directory = url.standardizedFileURL
            switch target {
            case .watchedFolder:
                draft.downloads.watchedFolders[index].folderURL = directory
                draft.downloads.watchedFolders[index].folderBookmark = bookmark
            case .saveDirectory:
                draft.downloads.watchedFolders[index].saveDirectory = directory
                draft.downloads.watchedFolders[index].saveDirectoryBookmark = bookmark
            }
            validationMessage = nil
        } catch {
            validationMessage = Self.userFacingValidationMessage(for: error)
        }
    }

    private func validate() -> Bool {
        let savePath = draft.downloads.defaultSavePath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard savePath.isEmpty == false else {
            validationMessage = "Choose a default save path."
            return false
        }

        guard (1...65_535).contains(draft.network.listenPort) else {
            validationMessage = "Listen port must be between 1 and 65535."
            return false
        }

        guard draft.network.maximumConnectionsPerTorrent > 0 else {
            validationMessage = "Maximum connections per torrent must be greater than zero."
            return false
        }

        guard draft.network.useProxy == false || draft.network.proxyHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
            validationMessage = "Proxy host is required when a proxy is selected."
            return false
        }

        guard draft.network.useProxy == false || (1...65_535).contains(draft.network.proxyPort) else {
            validationMessage = "Proxy port must be between 1 and 65535."
            return false
        }

        guard draft.advanced.maximumConnections > 0 else {
            validationMessage = "Maximum connections must be greater than zero."
            return false
        }

        guard draft.speed.downloadLimitKiBPerSecond >= 0,
              draft.speed.uploadLimitKiBPerSecond >= 0,
              draft.speed.alternativeDownloadLimitKiBPerSecond >= 0,
              draft.speed.alternativeUploadLimitKiBPerSecond >= 0 else {
            validationMessage = "Speed limits must be zero or greater."
            return false
        }

        guard (0..<1_440).contains(draft.speed.scheduler.startMinuteOfDay),
              (0..<1_440).contains(draft.speed.scheduler.endMinuteOfDay) else {
            validationMessage = "Scheduler times must be valid minutes in the day."
            return false
        }

        guard draft.speed.scheduler.startMinuteOfDay != draft.speed.scheduler.endMinuteOfDay else {
            validationMessage = "Scheduler start and end times must be different."
            return false
        }

        guard draft.advanced.connectionSpeed >= 0 else {
            validationMessage = "Outgoing connections per second must be zero or greater."
            return false
        }

        guard draft.advanced.requestQueueSize > 0 else {
            validationMessage = "Request queue size must be greater than zero."
            return false
        }

        do {
            try WatchedTorrentFolderService.validate(draft.downloads.watchedFolders)
        } catch {
            validationMessage = Self.userFacingValidationMessage(for: error)
            return false
        }

        validationMessage = nil
        return true
    }

    private static func userFacingValidationMessage(for error: any Error) -> String {
        if let localizedError = error as? any LocalizedError,
           let description = localizedError.errorDescription {
            return description
        }

        return String(describing: error)
    }

    private static func securityScopedBookmark(for url: URL) throws -> Data {
        let didStartAccessing = url.startAccessingSecurityScopedResource()
        defer {
            if didStartAccessing {
                url.stopAccessingSecurityScopedResource()
            }
        }

        return try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private static func tags(from text: String) -> Set<String> {
        Set(
            text
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.isEmpty == false }
        )
    }
}
