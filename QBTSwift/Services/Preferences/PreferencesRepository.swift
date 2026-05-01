import Foundation

@MainActor
protocol PreferencesPersisting: AnyObject {
    func load() async -> AppPreferences
    func save(_ preferences: AppPreferences) async
    func reset() async -> AppPreferences
}

@MainActor
final class PreferencesRepository: PreferencesPersisting {
    private let store: SettingsStore
    private let userDefaults: UserDefaults?
    private let defaultsProvider: @Sendable () -> AppPreferences

    init(
        store: SettingsStore = SettingsStore(),
        userDefaults: UserDefaults? = nil,
        defaultsProvider: @escaping @Sendable () -> AppPreferences = {
            AppPreferences.defaults(downloadsDirectory: AppDirectories.defaultDownloadsDirectoryOrTemporary())
        }
    ) {
        self.store = store
        self.userDefaults = userDefaults
        self.defaultsProvider = defaultsProvider
    }

    func load() async -> AppPreferences {
        let defaults = defaultsProvider()
        let storedUseProxy = await bool(forKey: Keys.useProxy) ?? defaults.network.useProxy
        let storedProxyKind = Self.proxyKind(from: await string(forKey: Keys.proxyKind))
        return AppPreferences(
            downloads: DownloadPreferences(
                defaultSavePath: await string(forKey: Keys.defaultSavePath) ?? defaults.downloads.defaultSavePath,
                startTransfersAfterAdding: await bool(forKey: Keys.startTransfersAfterAdding) ?? defaults.downloads.startTransfersAfterAdding,
                defaultCategory: await string(forKey: Keys.defaultCategory) ?? defaults.downloads.defaultCategory,
                defaultTags: Self.tags(from: await string(forKey: Keys.defaultTags)) ?? defaults.downloads.defaultTags,
                watchedFolders: Self.watchedFolders(from: await string(forKey: Keys.watchedFolders)) ?? defaults.downloads.watchedFolders
            ),
            confirmations: ConfirmationPreferences(
                confirmTorrentRemoval: await bool(forKey: Keys.confirmTorrentRemoval) ?? defaults.confirmations.confirmTorrentRemoval,
                deleteDownloadedFilesByDefault: await bool(forKey: Keys.deleteDownloadedFilesByDefault) ?? defaults.confirmations.deleteDownloadedFilesByDefault
            ),
            transferList: TransferListPreferences(
                visibleColumns: Self.columns(from: await string(forKey: Keys.visibleTransferColumns)) ?? defaults.transferList.visibleColumns,
                showCategoriesAndTagsInSidebar: await bool(forKey: Keys.showCategoriesAndTagsInSidebar) ?? defaults.transferList.showCategoriesAndTagsInSidebar
            ),
            network: NetworkPreferences(
                allowIncomingConnections: await bool(forKey: Keys.allowIncomingConnections) ?? defaults.network.allowIncomingConnections,
                useProxy: storedUseProxy,
                proxyHost: await string(forKey: Keys.proxyHost) ?? defaults.network.proxyHost,
                proxyPort: await int(forKey: Keys.proxyPort) ?? defaults.network.proxyPort,
                listenPort: await int(forKey: Keys.listenPort) ?? defaults.network.listenPort,
                portMappingEnabled: await bool(forKey: Keys.portMappingEnabled) ?? defaults.network.portMappingEnabled,
                maximumConnectionsPerTorrent: await int(forKey: Keys.maximumConnectionsPerTorrent) ?? defaults.network.maximumConnectionsPerTorrent,
                proxyKind: storedProxyKind,
                useProxyForBitTorrent: await bool(forKey: Keys.useProxyForBitTorrent) ?? (storedUseProxy ? true : defaults.network.useProxyForBitTorrent),
                useProxyForRSS: await bool(forKey: Keys.useProxyForRSS) ?? (storedUseProxy ? true : defaults.network.useProxyForRSS),
                useProxyForGeneralRequests: await bool(forKey: Keys.useProxyForGeneralRequests) ?? (storedUseProxy ? true : defaults.network.useProxyForGeneralRequests),
                proxyPeerConnections: await bool(forKey: Keys.proxyPeerConnections) ?? (storedUseProxy ? true : defaults.network.proxyPeerConnections)
            ),
            speed: SpeedPreferences(
                downloadLimitKiBPerSecond: await int(forKey: Keys.speedDownloadLimit) ?? defaults.speed.downloadLimitKiBPerSecond,
                uploadLimitKiBPerSecond: await int(forKey: Keys.speedUploadLimit) ?? defaults.speed.uploadLimitKiBPerSecond,
                alternativeDownloadLimitKiBPerSecond: await int(forKey: Keys.speedAlternativeDownloadLimit) ?? defaults.speed.alternativeDownloadLimitKiBPerSecond,
                alternativeUploadLimitKiBPerSecond: await int(forKey: Keys.speedAlternativeUploadLimit) ?? defaults.speed.alternativeUploadLimitKiBPerSecond,
                isAlternativeLimitEnabled: await bool(forKey: Keys.speedAlternativeEnabled) ?? defaults.speed.isAlternativeLimitEnabled,
                scheduler: SpeedSchedulerPreferences(
                    isEnabled: await bool(forKey: Keys.speedSchedulerEnabled) ?? defaults.speed.scheduler.isEnabled,
                    startMinuteOfDay: await int(forKey: Keys.speedSchedulerStartMinute) ?? defaults.speed.scheduler.startMinuteOfDay,
                    endMinuteOfDay: await int(forKey: Keys.speedSchedulerEndMinute) ?? defaults.speed.scheduler.endMinuteOfDay,
                    days: Self.speedScheduleDays(from: await string(forKey: Keys.speedSchedulerDays)) ?? defaults.speed.scheduler.days
                ),
                limitUTPRate: await bool(forKey: Keys.speedLimitUTPRate) ?? defaults.speed.limitUTPRate,
                includeProtocolOverhead: await bool(forKey: Keys.speedIncludeProtocolOverhead) ?? defaults.speed.includeProtocolOverhead,
                limitLocalPeerRates: await bool(forKey: Keys.speedLimitLocalPeerRates) ?? defaults.speed.limitLocalPeerRates
            ),
            advanced: AdvancedPreferences(
                maximumConnections: await int(forKey: Keys.maximumConnections) ?? defaults.advanced.maximumConnections,
                enableDHT: await bool(forKey: Keys.enableDHT) ?? defaults.advanced.enableDHT,
                enablePeX: await bool(forKey: Keys.enablePeX) ?? defaults.advanced.enablePeX,
                enableLSD: await bool(forKey: Keys.enableLSD) ?? defaults.advanced.enableLSD,
                connectionSpeed: await int(forKey: Keys.connectionSpeed) ?? defaults.advanced.connectionSpeed,
                requestQueueSize: await int(forKey: Keys.requestQueueSize) ?? defaults.advanced.requestQueueSize,
                dhtBootstrapNodes: await string(forKey: Keys.dhtBootstrapNodes) ?? defaults.advanced.dhtBootstrapNodes
            ),
            macOSIntegration: MacOSIntegrationPreferences(
                notificationsEnabled: await bool(forKey: Keys.notificationsEnabled) ?? defaults.macOSIntegration.notificationsEnabled,
                dockBadgeEnabled: await bool(forKey: Keys.dockBadgeEnabled) ?? defaults.macOSIntegration.dockBadgeEnabled,
                menuBarSpeedItemEnabled: await bool(forKey: Keys.menuBarSpeedItemEnabled) ?? defaults.macOSIntegration.menuBarSpeedItemEnabled,
                inhibitSleepWhileActive: await bool(forKey: Keys.inhibitSleepWhileActive) ?? defaults.macOSIntegration.inhibitSleepWhileActive
            )
        )
    }

    func save(_ preferences: AppPreferences) async {
        await store.set(preferences.downloads.defaultSavePath, forKey: Keys.defaultSavePath)
        await store.set(preferences.downloads.startTransfersAfterAdding, forKey: Keys.startTransfersAfterAdding)
        await store.set(preferences.downloads.defaultCategory, forKey: Keys.defaultCategory)
        await store.set(Self.tagsString(from: preferences.downloads.defaultTags), forKey: Keys.defaultTags)
        await store.set(Self.watchedFoldersString(from: preferences.downloads.watchedFolders), forKey: Keys.watchedFolders)
        await store.set(preferences.confirmations.confirmTorrentRemoval, forKey: Keys.confirmTorrentRemoval)
        await store.set(preferences.confirmations.deleteDownloadedFilesByDefault, forKey: Keys.deleteDownloadedFilesByDefault)
        await store.set(Self.columnsString(from: preferences.transferList.visibleColumns), forKey: Keys.visibleTransferColumns)
        await store.set(preferences.transferList.showCategoriesAndTagsInSidebar, forKey: Keys.showCategoriesAndTagsInSidebar)
        await store.set(preferences.network.allowIncomingConnections, forKey: Keys.allowIncomingConnections)
        await store.set(preferences.network.useProxy, forKey: Keys.useProxy)
        await store.set(preferences.network.proxyHost, forKey: Keys.proxyHost)
        await store.set(preferences.network.proxyPort, forKey: Keys.proxyPort)
        await store.set(preferences.network.listenPort, forKey: Keys.listenPort)
        await store.set(preferences.network.portMappingEnabled, forKey: Keys.portMappingEnabled)
        await store.set(preferences.network.maximumConnectionsPerTorrent, forKey: Keys.maximumConnectionsPerTorrent)
        await store.set(preferences.network.proxyKind.rawValue, forKey: Keys.proxyKind)
        await store.set(preferences.network.useProxyForBitTorrent, forKey: Keys.useProxyForBitTorrent)
        await store.set(preferences.network.useProxyForRSS, forKey: Keys.useProxyForRSS)
        await store.set(preferences.network.useProxyForGeneralRequests, forKey: Keys.useProxyForGeneralRequests)
        await store.set(preferences.network.proxyPeerConnections, forKey: Keys.proxyPeerConnections)
        await store.set(preferences.speed.downloadLimitKiBPerSecond, forKey: Keys.speedDownloadLimit)
        await store.set(preferences.speed.uploadLimitKiBPerSecond, forKey: Keys.speedUploadLimit)
        await store.set(preferences.speed.alternativeDownloadLimitKiBPerSecond, forKey: Keys.speedAlternativeDownloadLimit)
        await store.set(preferences.speed.alternativeUploadLimitKiBPerSecond, forKey: Keys.speedAlternativeUploadLimit)
        await store.set(preferences.speed.isAlternativeLimitEnabled, forKey: Keys.speedAlternativeEnabled)
        await store.set(preferences.speed.scheduler.isEnabled, forKey: Keys.speedSchedulerEnabled)
        await store.set(preferences.speed.scheduler.startMinuteOfDay, forKey: Keys.speedSchedulerStartMinute)
        await store.set(preferences.speed.scheduler.endMinuteOfDay, forKey: Keys.speedSchedulerEndMinute)
        await store.set(preferences.speed.scheduler.days.rawValue, forKey: Keys.speedSchedulerDays)
        await store.set(preferences.speed.limitUTPRate, forKey: Keys.speedLimitUTPRate)
        await store.set(preferences.speed.includeProtocolOverhead, forKey: Keys.speedIncludeProtocolOverhead)
        await store.set(preferences.speed.limitLocalPeerRates, forKey: Keys.speedLimitLocalPeerRates)
        await store.set(preferences.advanced.maximumConnections, forKey: Keys.maximumConnections)
        await store.set(preferences.advanced.enableDHT, forKey: Keys.enableDHT)
        await store.set(preferences.advanced.enablePeX, forKey: Keys.enablePeX)
        await store.set(preferences.advanced.enableLSD, forKey: Keys.enableLSD)
        await store.set(preferences.advanced.connectionSpeed, forKey: Keys.connectionSpeed)
        await store.set(preferences.advanced.requestQueueSize, forKey: Keys.requestQueueSize)
        await store.set(preferences.advanced.dhtBootstrapNodes, forKey: Keys.dhtBootstrapNodes)
        await store.set(preferences.macOSIntegration.notificationsEnabled, forKey: Keys.notificationsEnabled)
        await store.set(preferences.macOSIntegration.dockBadgeEnabled, forKey: Keys.dockBadgeEnabled)
        await store.set(preferences.macOSIntegration.menuBarSpeedItemEnabled, forKey: Keys.menuBarSpeedItemEnabled)
        await store.set(preferences.macOSIntegration.inhibitSleepWhileActive, forKey: Keys.inhibitSleepWhileActive)
        await store.save()
        persistToUserDefaults(preferences)
    }

    func reset() async -> AppPreferences {
        let defaults = defaultsProvider()
        await save(defaults)
        return defaults
    }

    private static func tags(from value: String?) -> Set<String>? {
        guard let value else {
            return nil
        }

        return Set(value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.isEmpty == false })
    }

    private static func tagsString(from tags: Set<String>) -> String {
        tags.sorted().joined(separator: ", ")
    }

    private static func columns(from value: String?) -> Set<TransferListColumn>? {
        guard let value else {
            return nil
        }

        let columns = value
            .split(separator: ",")
            .compactMap { TransferListColumn(rawValue: $0.trimmingCharacters(in: .whitespacesAndNewlines)) }

        return columns.isEmpty ? nil : Set(columns)
    }

    private static func columnsString(from columns: Set<TransferListColumn>) -> String {
        TransferListColumn.allCases
            .filter { columns.contains($0) }
            .map(\.rawValue)
            .joined(separator: ",")
    }

    private static func watchedFolders(from value: String?) -> [WatchedFolderRule]? {
        guard let value, let data = value.data(using: .utf8) else {
            return nil
        }

        return try? JSONDecoder().decode([WatchedFolderRule].self, from: data)
    }

    private static func watchedFoldersString(from rules: [WatchedFolderRule]) -> String {
        guard let data = try? JSONEncoder().encode(rules),
              let string = String(data: data, encoding: .utf8) else {
            return "[]"
        }

        return string
    }

    private static func proxyKind(from value: String?) -> TorrentProxyKind? {
        guard let value else {
            return nil
        }

        return TorrentProxyKind(rawValue: value)
    }

    private static func speedScheduleDays(from value: String?) -> SpeedScheduleDays? {
        guard let value else {
            return nil
        }

        return SpeedScheduleDays(rawValue: value)
    }

    private func string(forKey key: String) async -> String? {
        if let userDefaults, userDefaults.object(forKey: key) != nil {
            return userDefaults.string(forKey: key)
        }

        return await store.string(forKey: key)
    }

    private func bool(forKey key: String) async -> Bool? {
        if let userDefaults, userDefaults.object(forKey: key) != nil {
            return userDefaults.bool(forKey: key)
        }

        return await store.bool(forKey: key)
    }

    private func int(forKey key: String) async -> Int? {
        if let userDefaults, userDefaults.object(forKey: key) != nil {
            return userDefaults.integer(forKey: key)
        }

        return await store.int(forKey: key)
    }

    private func persistToUserDefaults(_ preferences: AppPreferences) {
        guard let userDefaults else {
            return
        }

        userDefaults.set(preferences.downloads.defaultSavePath, forKey: Keys.defaultSavePath)
        userDefaults.set(preferences.downloads.startTransfersAfterAdding, forKey: Keys.startTransfersAfterAdding)
        userDefaults.set(preferences.downloads.defaultCategory, forKey: Keys.defaultCategory)
        userDefaults.set(Self.tagsString(from: preferences.downloads.defaultTags), forKey: Keys.defaultTags)
        userDefaults.set(Self.watchedFoldersString(from: preferences.downloads.watchedFolders), forKey: Keys.watchedFolders)
        userDefaults.set(preferences.confirmations.confirmTorrentRemoval, forKey: Keys.confirmTorrentRemoval)
        userDefaults.set(preferences.confirmations.deleteDownloadedFilesByDefault, forKey: Keys.deleteDownloadedFilesByDefault)
        userDefaults.set(Self.columnsString(from: preferences.transferList.visibleColumns), forKey: Keys.visibleTransferColumns)
        userDefaults.set(preferences.transferList.showCategoriesAndTagsInSidebar, forKey: Keys.showCategoriesAndTagsInSidebar)
        userDefaults.set(preferences.network.allowIncomingConnections, forKey: Keys.allowIncomingConnections)
        userDefaults.set(preferences.network.useProxy, forKey: Keys.useProxy)
        userDefaults.set(preferences.network.proxyHost, forKey: Keys.proxyHost)
        userDefaults.set(preferences.network.proxyPort, forKey: Keys.proxyPort)
        userDefaults.set(preferences.network.listenPort, forKey: Keys.listenPort)
        userDefaults.set(preferences.network.portMappingEnabled, forKey: Keys.portMappingEnabled)
        userDefaults.set(preferences.network.maximumConnectionsPerTorrent, forKey: Keys.maximumConnectionsPerTorrent)
        userDefaults.set(preferences.network.proxyKind.rawValue, forKey: Keys.proxyKind)
        userDefaults.set(preferences.network.useProxyForBitTorrent, forKey: Keys.useProxyForBitTorrent)
        userDefaults.set(preferences.network.useProxyForRSS, forKey: Keys.useProxyForRSS)
        userDefaults.set(preferences.network.useProxyForGeneralRequests, forKey: Keys.useProxyForGeneralRequests)
        userDefaults.set(preferences.network.proxyPeerConnections, forKey: Keys.proxyPeerConnections)
        userDefaults.set(preferences.speed.downloadLimitKiBPerSecond, forKey: Keys.speedDownloadLimit)
        userDefaults.set(preferences.speed.uploadLimitKiBPerSecond, forKey: Keys.speedUploadLimit)
        userDefaults.set(preferences.speed.alternativeDownloadLimitKiBPerSecond, forKey: Keys.speedAlternativeDownloadLimit)
        userDefaults.set(preferences.speed.alternativeUploadLimitKiBPerSecond, forKey: Keys.speedAlternativeUploadLimit)
        userDefaults.set(preferences.speed.isAlternativeLimitEnabled, forKey: Keys.speedAlternativeEnabled)
        userDefaults.set(preferences.speed.scheduler.isEnabled, forKey: Keys.speedSchedulerEnabled)
        userDefaults.set(preferences.speed.scheduler.startMinuteOfDay, forKey: Keys.speedSchedulerStartMinute)
        userDefaults.set(preferences.speed.scheduler.endMinuteOfDay, forKey: Keys.speedSchedulerEndMinute)
        userDefaults.set(preferences.speed.scheduler.days.rawValue, forKey: Keys.speedSchedulerDays)
        userDefaults.set(preferences.speed.limitUTPRate, forKey: Keys.speedLimitUTPRate)
        userDefaults.set(preferences.speed.includeProtocolOverhead, forKey: Keys.speedIncludeProtocolOverhead)
        userDefaults.set(preferences.speed.limitLocalPeerRates, forKey: Keys.speedLimitLocalPeerRates)
        userDefaults.set(preferences.advanced.maximumConnections, forKey: Keys.maximumConnections)
        userDefaults.set(preferences.advanced.enableDHT, forKey: Keys.enableDHT)
        userDefaults.set(preferences.advanced.enablePeX, forKey: Keys.enablePeX)
        userDefaults.set(preferences.advanced.enableLSD, forKey: Keys.enableLSD)
        userDefaults.set(preferences.advanced.connectionSpeed, forKey: Keys.connectionSpeed)
        userDefaults.set(preferences.advanced.requestQueueSize, forKey: Keys.requestQueueSize)
        userDefaults.set(preferences.advanced.dhtBootstrapNodes, forKey: Keys.dhtBootstrapNodes)
        userDefaults.set(preferences.macOSIntegration.notificationsEnabled, forKey: Keys.notificationsEnabled)
        userDefaults.set(preferences.macOSIntegration.dockBadgeEnabled, forKey: Keys.dockBadgeEnabled)
        userDefaults.set(preferences.macOSIntegration.menuBarSpeedItemEnabled, forKey: Keys.menuBarSpeedItemEnabled)
        userDefaults.set(preferences.macOSIntegration.inhibitSleepWhileActive, forKey: Keys.inhibitSleepWhileActive)
    }

    private enum Keys {
        static let defaultSavePath = "downloads.defaultSavePath"
        static let startTransfersAfterAdding = "downloads.startTransfersAfterAdding"
        static let defaultCategory = "downloads.defaultCategory"
        static let defaultTags = "downloads.defaultTags"
        static let watchedFolders = "downloads.watchedFolders"
        static let confirmTorrentRemoval = "confirmations.confirmTorrentRemoval"
        static let deleteDownloadedFilesByDefault = "confirmations.deleteDownloadedFilesByDefault"
        static let visibleTransferColumns = "transferList.visibleColumns"
        static let showCategoriesAndTagsInSidebar = "transferList.showCategoriesAndTagsInSidebar"
        static let allowIncomingConnections = "network.allowIncomingConnections"
        static let useProxy = "network.useProxy"
        static let proxyHost = "network.proxyHost"
        static let proxyPort = "network.proxyPort"
        static let listenPort = "network.listenPort"
        static let portMappingEnabled = "network.portMappingEnabled"
        static let maximumConnectionsPerTorrent = "network.maximumConnectionsPerTorrent"
        static let proxyKind = "network.proxyKind"
        static let useProxyForBitTorrent = "network.proxy.useForBitTorrent"
        static let useProxyForRSS = "network.proxy.useForRSS"
        static let useProxyForGeneralRequests = "network.proxy.useForGeneralRequests"
        static let proxyPeerConnections = "network.proxy.peerConnections"
        static let speedDownloadLimit = "speed.downloadLimitKiBPerSecond"
        static let speedUploadLimit = "speed.uploadLimitKiBPerSecond"
        static let speedAlternativeDownloadLimit = "speed.alternativeDownloadLimitKiBPerSecond"
        static let speedAlternativeUploadLimit = "speed.alternativeUploadLimitKiBPerSecond"
        static let speedAlternativeEnabled = "speed.alternativeEnabled"
        static let speedSchedulerEnabled = "speed.scheduler.enabled"
        static let speedSchedulerStartMinute = "speed.scheduler.startMinuteOfDay"
        static let speedSchedulerEndMinute = "speed.scheduler.endMinuteOfDay"
        static let speedSchedulerDays = "speed.scheduler.days"
        static let speedLimitUTPRate = "speed.limitUTPRate"
        static let speedIncludeProtocolOverhead = "speed.includeProtocolOverhead"
        static let speedLimitLocalPeerRates = "speed.limitLocalPeerRates"
        static let maximumConnections = "advanced.maximumConnections"
        static let enableDHT = "advanced.enableDHT"
        static let enablePeX = "advanced.enablePeX"
        static let enableLSD = "advanced.enableLSD"
        static let connectionSpeed = "advanced.connectionSpeed"
        static let requestQueueSize = "advanced.requestQueueSize"
        static let dhtBootstrapNodes = "advanced.dhtBootstrapNodes"
        static let notificationsEnabled = "macOS.notificationsEnabled"
        static let dockBadgeEnabled = "macOS.dockBadgeEnabled"
        static let menuBarSpeedItemEnabled = "macOS.menuBarSpeedItemEnabled"
        static let inhibitSleepWhileActive = "macOS.inhibitSleepWhileActive"
    }
}

private extension AppDirectories {
    static func defaultDownloadsDirectoryOrTemporary() -> URL {
        (try? defaultDownloadsDirectory()) ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }
}
